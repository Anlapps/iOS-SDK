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
        /// The device goes over to this profile: calls wait in the buffer until its engine is there.
        case moving(ProfileIdentity)
    }

    struct Shared: Sendable {
        var phase: Phase = .inactive
        var buffer: [Work] = []
        var log = Log(level: .warning)
        var services: FlowServices?
        /// The flows file built into the app; named before or after `activate`.
        var fallbackURL: URL?
        /// The last sign-in or sign-out; the next one waits for it.
        var profileChange: Task<Apti.FlowError?, Never>?
    }

    let shared = OSAllocatedUnfairLock(initialState: Shared())
    let makeEngine: @Sendable (Apti.Configuration, ProfileIdentity) -> Engine
    let resolver: @Sendable (Apti.Configuration) -> IdentityResolution
    let observesLifecycle: Bool
    /// What flows and paywalls run on; `nil` in tests of the activation itself.
    let makeServices: @Sendable (Apti.Configuration, ProfileIdentity, Engine, Activation) -> FlowServices?
    /// Keeps the id of the profile the device goes over to; `false` when the Keychain did not take it.
    let saveProfileId: @Sendable (String) -> Bool
    /// The log at the configuration's level.
    let makeLog: @Sendable (Apti.LogLevel) -> Log
    let board = ProfileBoard()

    init(
        makeEngine: @escaping @Sendable (Apti.Configuration, ProfileIdentity) -> Engine,
        resolver: @escaping @Sendable (Apti.Configuration) -> IdentityResolution,
        observesLifecycle: Bool = true,
        makeServices: @escaping @Sendable (Apti.Configuration, ProfileIdentity, Engine, Activation) -> FlowServices? = { _, _, _, _ in nil },
        saveProfileId: @escaping @Sendable (String) -> Bool = { _ in true },
        makeLog: @escaping @Sendable (Apti.LogLevel) -> Log = { Log(level: $0) }
    ) {
        self.makeEngine = makeEngine
        self.resolver = resolver
        self.observesLifecycle = observesLifecycle
        self.makeServices = makeServices
        self.saveProfileId = saveProfileId
        self.makeLog = makeLog
    }

    var services: FlowServices? {
        shared.withLock { $0.services }
    }

    var fallbackURL: URL? {
        shared.withLock { $0.fallbackURL }
    }

    func setFallback(_ url: URL) {
        shared.withLock { $0.fallbackURL = url }
    }

    var profileId: String? {
        shared.withLock { shared in
            switch shared.phase {
            case .active(let identity, _, _), .moving(let identity): return identity.profileId
            case .inactive, .waitingForIdentity, .resolving: return nil
            }
        }
    }

    var appAccountToken: UUID? {
        profileId.flatMap(UUID.init(uuidString:))
    }

    func activate(_ configuration: Apti.Configuration) {
        let accepted = shared.withLock { shared -> Bool in
            guard case .inactive = shared.phase else { return false }
            shared.phase = .waitingForIdentity(configuration)
            shared.log = makeLog(configuration.logLevel)
            return true
        }
        guard accepted else {
            currentLog().warning("Apti.activate was called more than once; the later calls are ignored")
            return
        }
        currentLog().info(LogLine.activated(configuration.purchaseMode))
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
        if let services {
            Task { await services.applicationWillEnterForeground() }
        }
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
        },
        makeServices: { configuration, identity, engine, activation in
            systemServices(configuration, identity, engine, activation)
        },
        saveProfileId: { id in
            SystemKeychain(service: KeychainContract.service(bundleIdentifier: Bundle.main.bundleIdentifier))
                .write(id, account: KeychainContract.profileIdAccount) == errSecSuccess
        }
    )
}

extension Activation {
    /// Publishes the engine, hands it the buffered calls and starts the queue.
    /// The buffer goes into the stream under the lock, so a call from another
    /// thread cannot overtake it.
    func begin(_ configuration: Apti.Configuration, _ identity: ProfileIdentity) {
        let engine = makeEngine(configuration, identity)
        let services = makeServices(configuration, identity, engine, self)
        let (stream, continuation) = AsyncStream.makeStream(of: Work.self)
        shared.withLock { shared in
            shared.phase = .active(identity, continuation, engine)
            shared.services = services
            shared.buffer.forEach { continuation.yield($0) }
            shared.buffer = []
        }
        Task {
            // The handlers first: the launch's own registration must reach them.
            await services?.connect()
            await engine.start()
            if let services { Task { await services.start() } }
            for await work in stream {
                await work(engine)
            }
        }
    }
}

private extension Activation {
    static let maxBuffered = 50
    static let registrationDebounce: TimeInterval = 2
    /// StoreKit may take its time to tell a sandbox install from a production one.
    static let environmentWait: TimeInterval = 2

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
            case .inactive, .active, .moving:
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

    static func systemServices(
        _ configuration: Apti.Configuration, _ identity: ProfileIdentity, _ engine: Engine, _ activation: Activation
    ) -> FlowServices {
        let log = Log(level: configuration.logLevel)
        let files = FlowFiles(directory: FlowFiles.defaultDirectory())
        let appVersion = BundleInfo.appVersion(Bundle.main.infoDictionary)
        let transport = HTTPTransport(configuration: configuration, appVersion: appVersion)
        let environment: @Sendable () async -> WireEnvironment = {
            await firstResult(within: environmentWait) { await engine.currentInstallFacts().environment }
                ?? InstallEnvironmentFallback.current()
        }
        let context = LoaderEnvironment(
            profileId: identity.profileId, apiKey: configuration.apiKey, environment: environment,
            awaitRegistration: { await engine.awaitRegistration() },
            registerAgain: { await engine.registerAgain() },
            fallbackURL: { [weak activation] in activation?.fallbackURL },
            showsUnreleasedFlows: configuration.showsUnreleasedFlows
        )
        // A queue of its own per process: events of the earlier profile are still in it.
        let events = activation.services?.events ?? EventQueue(
            transport: transport, journal: EventJournal(directory: files.directory),
            origin: { [weak activation] in
                QueuedEvent.Origin(
                    profileId: activation?.profileId ?? identity.profileId, environment: await environment(),
                    sender: TransportRequest.Sender(sdkVersion: Apti.sdkVersion, appVersion: appVersion)
                )
            },
            registerAgain: { [weak activation] profileId in await activation?.registerAgain(profileId) ?? false },
            now: { Date() }, log: log
        )
        let loader = PlacementLoader(
            transport: transport, cdn: HTTPCDN(base: configuration.cdnURL), files: files, context: context,
            now: { Date() }, log: log
        )
        let owned = StoreKitOwnedProducts()
        return FlowServices(
            engine: engine, mode: configuration.purchaseMode, loader: loader, events: events,
            access: AccessKeeper(
                transport: transport, files: files, context: context,
                owned: OwnEntitlements(source: owned, othersChains: { await engine.othersChains }),
                productAccess: { configuration.productAccess(published: await loader.appleAccess()) },
                announce: { [weak activation] in activation?.announce($0) }, now: { Date() }, log: log
            ),
            board: activation.board, products: activation.services?.products ?? StoreKitProducts(), store: AppStorePurchases(), owned: owned,
            appAccountToken: UUID(uuidString: identity.profileId),
            now: { Date() }, makeUUID: { UUID() }, log: log
        )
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
