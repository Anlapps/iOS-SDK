import Foundation
import os
#if canImport(UIKit)
import UIKit
#endif

/// Holds the one engine of the process and feeds it the app's calls in order.
/// Calls made before `activate` wait in a buffer (at most 50) and run after the
/// engine has started. If the Keychain cannot be read yet, activation waits for
/// `retryIdentity()` — called when protected data becomes available.
///
/// The lock guards a few fields and nothing else: the Keychain is read and the
/// engine is made outside it, so `profileId` never waits on them.
final class Activation: Sendable {
    typealias Work = @Sendable (Engine) async -> Void

    enum Phase: Sendable {
        case inactive
        case waitingForIdentity(Apti.Configuration)
        /// One caller reads the Keychain. A call that comes meanwhile sets
        /// `readAgain`, so a failed read is retried instead of the call being lost.
        case resolving(Apti.Configuration, readAgain: Bool)
        case active(ProfileIdentity, AsyncStream<Work>.Continuation, Engine)
    }

    struct Shared: Sendable {
        var phase: Phase = .inactive
        var buffer: [Work] = []
        var log = Log(level: .warning)
    }

    let shared = OSAllocatedUnfairLock(initialState: Shared())
    let makeEngine: @Sendable (Apti.Configuration, ProfileIdentity) -> Engine
    let resolver: @Sendable (Apti.Configuration) -> IdentityResolution
    let observesLifecycle: Bool

    init(
        makeEngine: @escaping @Sendable (Apti.Configuration, ProfileIdentity) -> Engine,
        resolver: @escaping @Sendable (Apti.Configuration) -> IdentityResolution,
        observesLifecycle: Bool = true
    ) {
        self.makeEngine = makeEngine
        self.resolver = resolver
        self.observesLifecycle = observesLifecycle
    }

    var profileId: String? {
        shared.withLock { shared in
            guard case .active(let identity, _, _) = shared.phase else { return nil }
            return identity.profileId
        }
    }

    var appAccountToken: UUID? {
        profileId.flatMap(UUID.init(uuidString:))
    }

    func activate(_ configuration: Apti.Configuration) {
        let accepted = shared.withLock { shared -> Bool in
            guard case .inactive = shared.phase else { return false }
            shared.phase = .waitingForIdentity(configuration)
            shared.log = Log(level: configuration.logLevel)
            return true
        }
        guard accepted else {
            currentLog().warning("Apti.activate was called more than once; the later calls are ignored")
            return
        }
        if observesLifecycle {
            observeLifecycle()
        }
        retryIdentity()
    }

    /// Reads the Keychain again if activation is still waiting for it.
    func retryIdentity() {
        guard let configuration = claimResolution() else { return }
        repeat {
            if case .resolved(let identity) = resolver(configuration) {
                begin(configuration, identity)
                return
            }
        } while isReadAgainRequested(configuration)
        currentLog().warning("The Keychain is not readable yet; the SDK waits for protected data")
    }

    /// The app came back: a locked Keychain may be readable now, and the queue is retried.
    func applicationWillEnterForeground() {
        retryIdentity()
        guard profileId != nil else { return }
        enqueue { await $0.applicationWillEnterForeground() }
    }

    /// The app became active: a locked Keychain may be readable now, and the queue
    /// is retried — this is also when a "use wireless data?" alert closes.
    func applicationDidBecomeActive() {
        retryIdentity()
        guard profileId != nil else { return }
        enqueue { await $0.applicationDidBecomeActive() }
    }

    /// Runs `work` on the engine after everything enqueued before it.
    func enqueue(_ work: @escaping Work) {
        let accepted = shared.withLock { shared -> Bool in
            if case .active(_, let continuation, _) = shared.phase {
                continuation.yield(work)
                return true
            }
            guard shared.buffer.count < Self.maxBuffered else { return false }
            shared.buffer.append(work)
            return true
        }
        if !accepted {
            currentLog().warning("More than 50 calls before Apti.activate; this one was dropped")
        }
    }

    func currentLog() -> Log {
        shared.withLock { $0.log }
    }

    /// Returns once the engine has run everything enqueued so far and is idle.
    func waitUntilIdle() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            enqueue { engine in
                await engine.waitUntilIdle()
                done.resume()
            }
        }
    }
}

extension Activation {
    static let shared = Activation(
        makeEngine: { configuration, identity in
            Engine(configuration: configuration, identity: identity, dependencies: systemDependencies(configuration))
        },
        resolver: { configuration in
            IdentityResolver(
                keychain: SystemKeychain(service: KeychainContract.service(bundleIdentifier: Bundle.main.bundleIdentifier)),
                now: { Date() },
                makeId: { UUID().uuidString }
            ).resolve(existingProfileId: configuration.existingProfileId)
        }
    )
}

private extension Activation {
    static let maxBuffered = 50
    static let registrationDebounce: TimeInterval = 2

    /// Takes the Keychain read for this caller, or asks the caller already
    /// reading it to read once more.
    func claimResolution() -> Apti.Configuration? {
        shared.withLock { shared in
            switch shared.phase {
            case .waitingForIdentity(let configuration):
                shared.phase = .resolving(configuration, readAgain: false)
                return configuration
            case .resolving(let configuration, _):
                shared.phase = .resolving(configuration, readAgain: true)
                return nil
            case .inactive, .active:
                return nil
            }
        }
    }

    /// After a failed read: `true` when a call asked for another read meanwhile;
    /// otherwise activation goes back to waiting.
    func isReadAgainRequested(_ configuration: Apti.Configuration) -> Bool {
        shared.withLock { shared in
            guard case .resolving(_, readAgain: true) = shared.phase else {
                shared.phase = .waitingForIdentity(configuration)
                return false
            }
            shared.phase = .resolving(configuration, readAgain: false)
            return true
        }
    }

    /// Publishes the engine, hands it the buffered calls and starts the queue.
    /// The buffer goes into the stream under the lock, so a call from another
    /// thread cannot overtake it.
    func begin(_ configuration: Apti.Configuration, _ identity: ProfileIdentity) {
        let engine = makeEngine(configuration, identity)
        let (stream, continuation) = AsyncStream.makeStream(of: Work.self)
        shared.withLock { shared in
            shared.phase = .active(identity, continuation, engine)
            shared.buffer.forEach { continuation.yield($0) }
            shared.buffer = []
        }
        Task {
            await engine.start()
            for await work in stream {
                await work(engine)
            }
        }
    }

    static func systemDependencies(_ configuration: Apti.Configuration) -> EngineDependencies {
        EngineDependencies(
            transport: HTTPTransport(
                configuration: configuration,
                appVersion: BundleInfo.appVersion(Bundle.main.infoDictionary)
            ),
            store: FileStateStore(directory: FileStateStore.defaultDirectory()),
            history: StoreKitPurchaseHistory(),
            device: SystemDeviceFacts(),
            install: SystemInstallFacts(),
            adServices: SystemAdServicesToken(),
            appleAds: AppleAdsAttributionAPI(),
            sleep: { seconds in
                try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
            },
            now: { Date() },
            makeUUID: { UUID() },
            random: { Double.random(in: 0...1) },
            registrationDebounce: registrationDebounce,
            retryInterval: RetryPolicy.retryInterval,
            log: Log(level: configuration.logLevel)
        )
    }

    /// The shared activation lives as long as the process, so the observers keep it
    /// strongly. Any of the three may be the moment a locked Keychain opens.
    func observeLifecycle() {
        #if canImport(UIKit)
        let activation = self
        Task { @MainActor in
            let center = NotificationCenter.default
            _ = center.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: nil
            ) { _ in
                activation.retryIdentity()
            }
            _ = center.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
            ) { _ in
                activation.applicationWillEnterForeground()
            }
            _ = center.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
            ) { _ in
                activation.applicationDidBecomeActive()
            }
        }
        #endif
    }
}
