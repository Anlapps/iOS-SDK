import Foundation
import os
import Testing
@testable import Apti

/// Counts engines made and answers identity lookups from a script.
final class ActivationProbe: Sendable {
    let made = OSAllocatedUnfairLock(initialState: 0)
    let script: OSAllocatedUnfairLock<[IdentityResolution]>
    let transport = FakeTransport()

    init(resolutions: [IdentityResolution]) {
        script = OSAllocatedUnfairLock(initialState: resolutions)
    }

    var enginesMade: Int {
        made.withLock { $0 }
    }

    func makeActivation(log: Log? = nil) -> Activation {
        Activation(
            makeEngine: { [self] configuration, _ in
                made.withLock { $0 += 1 }
                return makeEngine(configuration: configuration, transport: transport)
            },
            resolver: { [self] _ in
                script.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
            },
            observesLifecycle: false,
            makeLog: { level in log ?? Log(level: level) }
        )
    }
}

@Suite struct ActivationTests {
    let identity = ProfileIdentity(profileId: testProfileId, firstSeen: Date(timeIntervalSince1970: 1_700_000_000))

    @Test func bufferedCallsRunAfterActivate() async throws {
        let probe = ActivationProbe(resolutions: [.resolved(identity)])
        let activation = probe.makeActivation()
        activation.enqueue { await $0.updateProfile(Apti.ProfileParameters().with(customerUserId: "u")) }
        #expect(await probe.transport.requests.isEmpty)

        activation.activate(Apti.Configuration(apiKey: "k"))
        await activation.waitUntilIdle()
        let ids = await probe.transport.requests.compactMap { json($0)["customer_user_id"] as? String }
        #expect(ids == ["u"])
    }

    @Test func callsAfterActivateRunInOrder() async {
        let probe = ActivationProbe(resolutions: [.resolved(identity)])
        let activation = probe.makeActivation()
        let order = OrderLog()
        activation.enqueue { _ in await order.append(0) }
        activation.activate(Apti.Configuration(apiKey: "k"))
        for index in 1...20 {
            activation.enqueue { _ in await order.append(index) }
        }
        await activation.waitUntilIdle()
        #expect(await order.values == Array(0...20))
    }

    @Test func secondActivateIgnored() async {
        let probe = ActivationProbe(resolutions: [.resolved(identity)])
        let activation = probe.makeActivation()
        activation.activate(Apti.Configuration(apiKey: "k"))
        activation.activate(Apti.Configuration(apiKey: "k"))
        await activation.waitUntilIdle()
        #expect(probe.enginesMade == 1)
    }

    @Test func unavailableThenRetry() async {
        let probe = ActivationProbe(resolutions: [.unavailable, .resolved(identity)])
        let activation = probe.makeActivation()
        activation.activate(Apti.Configuration(apiKey: "k"))
        #expect(activation.profileId == nil)
        #expect(probe.enginesMade == 0)

        activation.retryIdentity()
        #expect(activation.profileId == testProfileId)
        activation.retryIdentity()
        await activation.waitUntilIdle()
        #expect(probe.enginesMade == 1)
    }

    @Test func appAccountTokenMatchesProfileId() {
        let probe = ActivationProbe(resolutions: [.resolved(identity)])
        let activation = probe.makeActivation()
        #expect(activation.appAccountToken == nil)
        activation.activate(Apti.Configuration(apiKey: "k"))
        #expect(activation.appAccountToken == UUID(uuidString: testProfileId))
    }
}

/// Records the order work ran in.
actor OrderLog {
    var values: [Int] = []

    func append(_ value: Int) {
        values.append(value)
    }
}

/// Holds a request until the test opens it.
actor Gate {
    var continuation: CheckedContinuation<Void, Never>?
    var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

@Suite struct ActivationDurabilityTests {
    @Test func purchasePersistedWhileLaunchNetworkIsBusy() async throws {
        let identity = ProfileIdentity(profileId: testProfileId, firstSeen: Date(timeIntervalSince1970: 1_700_000_000))
        let store = MemoryStateStore()
        let transport = FakeTransport()
        let gate = Gate()
        await transport.setOnFirstSend { _ in await gate.wait() }
        let activation = Activation(
            makeEngine: { configuration, _ in makeEngine(configuration: configuration, store: store, transport: transport) },
            resolver: { _ in .resolved(identity) },
            observesLifecycle: false
        )
        activation.activate(Apti.Configuration(apiKey: "k"))
        while await transport.requests.isEmpty {
            try await Task.sleep(nanoseconds: 1_000_000)
        }

        activation.enqueue { await $0.reportPurchase(ReportItem(jws: "j", transactionId: "1", environment: .production)) }
        var persisted = false
        for _ in 0..<200 where !persisted {
            persisted = !store.load().reports.isEmpty
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await gate.open()
        await activation.waitUntilIdle()
        #expect(persisted)
    }
}

@Suite struct ActivationIdentityRetryTests {
    let identity = ProfileIdentity(profileId: testProfileId, firstSeen: Date(timeIntervalSince1970: 1_700_000_000))

    @Test func foregroundRetriesIdentity() async {
        let probe = ActivationProbe(resolutions: [.unavailable, .resolved(identity)])
        let activation = probe.makeActivation()
        activation.activate(Apti.Configuration(apiKey: "k"))
        #expect(activation.profileId == nil)
        activation.applicationWillEnterForeground()
        #expect(activation.profileId == testProfileId)
        await activation.waitUntilIdle()
    }

    @Test func becomingActiveRetriesIdentity() async {
        let probe = ActivationProbe(resolutions: [.unavailable, .resolved(identity)])
        let activation = probe.makeActivation()
        activation.activate(Apti.Configuration(apiKey: "k"))
        activation.applicationDidBecomeActive()
        #expect(activation.profileId == testProfileId)
        await activation.waitUntilIdle()
    }

    /// The earlier integration's id is unreadable while the device is locked:
    /// no new id is made, and the same id is adopted once it can be read.
    @Test func lockedLegacyIdIsAdoptedAfterUnlock() {
        let keychain = FakeKeychain()
        let unlocked = CallCounter()
        let legacyId = "0f8b7a1c-2e44-4c6e-9b32-6f5d2a1e77c0"
        let activation = Activation(
            makeEngine: { configuration, _ in makeEngine(configuration: configuration) },
            resolver: { configuration in
                IdentityResolver(keychain: keychain, now: { testNow }, makeId: { UUID().uuidString })
                    .resolve(existingProfileId: configuration.existingProfileId)
            },
            observesLifecycle: false
        )
        activation.activate(Apti.Configuration(apiKey: "k").with(existingProfileId: {
            unlocked.count == 0 ? .unreadable : .id(legacyId)
        }))
        #expect(activation.profileId == nil)
        #expect(keychain.writes.isEmpty)

        unlocked.hit()
        activation.retryIdentity()
        #expect(activation.profileId == legacyId)
    }
}

@Suite struct ActivationBecomeActiveTests {
    let identity = ProfileIdentity(profileId: testProfileId, firstSeen: Date(timeIntervalSince1970: 1_700_000_000))

    /// The launch's tries failed (no network yet); becoming active sends what waits.
    @Test func becomingActiveFlushesTheQueue() async {
        let probe = ActivationProbe(resolutions: [.resolved(identity)])
        await probe.transport.setScript(Array(repeating: .network, count: 5))
        let activation = probe.makeActivation()
        activation.activate(Apti.Configuration(apiKey: "k"))
        await activation.waitUntilIdle()
        #expect(await probe.transport.requests.count == 5)

        activation.applicationDidBecomeActive()
        await activation.waitUntilIdle()
        #expect(await probe.transport.requests.count == 6)
    }
}

/// Nothing slow runs under the activation's lock, and the calls buffered before
/// activation keep their place ahead of calls from other threads.
@Suite struct ActivationLockTests {
    let identity = ProfileIdentity(profileId: testProfileId, firstSeen: Date(timeIntervalSince1970: 1_700_000_000))

    /// Another thread asking for the profile id while the Keychain is read is answered at once.
    @Test func keychainReadDoesNotHoldOtherThreads() {
        let slot = ActivationSlot()
        let held = OSAllocatedUnfairLock(initialState: false)
        let identity = self.identity
        let activation = Activation(
            makeEngine: { configuration, _ in makeEngine(configuration: configuration) },
            resolver: { _ in
                let wasHeld = otherThreadIsHeld { _ = slot.activation?.profileId }
                held.withLock { $0 = wasHeld }
                return .resolved(identity)
            },
            observesLifecycle: false
        )
        slot.set(activation)
        activation.activate(Apti.Configuration(apiKey: "k"))
        #expect(held.withLock { $0 } == false)
        #expect(activation.profileId == testProfileId)
    }

    /// A retry that comes while a read fails (protected data opening meanwhile)
    /// is not lost: the Keychain is read once more.
    @Test func retryDuringAFailedReadIsNotLost() {
        let slot = ActivationSlot()
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let held = OSAllocatedUnfairLock(initialState: false)
        let identity = self.identity
        let activation = Activation(
            makeEngine: { configuration, _ in makeEngine(configuration: configuration) },
            resolver: { _ in
                let read = reads.withLock { count -> Int in
                    count += 1
                    return count
                }
                guard read == 1 else { return .resolved(identity) }
                let wasHeld = otherThreadIsHeld { slot.activation?.retryIdentity() }
                held.withLock { $0 = wasHeld }
                return .unavailable
            },
            observesLifecycle: false
        )
        slot.set(activation)
        activation.activate(Apti.Configuration(apiKey: "k"))
        #expect(held.withLock { $0 } == false)
        #expect(activation.profileId == testProfileId)
        #expect(reads.withLock { $0 } == 2)
    }

    /// A call from another thread right after activation does not overtake the
    /// calls buffered before it.
    @Test func bufferedCallsStayAheadOfOtherThreads() async {
        var misordered = 0
        for _ in 0..<200 {
            let probe = ActivationProbe(resolutions: [.unavailable, .resolved(identity)])
            let activation = probe.makeActivation()
            activation.activate(Apti.Configuration(apiKey: "k"))
            let order = OrderLog()
            for index in 0..<50 {
                activation.enqueue { _ in await order.append(index) }
            }
            activateWhileAnotherThreadCalls(activation) {
                activation.enqueue { _ in await order.append(50) }
            }
            await activation.waitUntilIdle()
            if await order.values != Array(0...50) {
                misordered += 1
            }
        }
        #expect(misordered == 0)
    }

    /// Making the engine reads nothing from disk: the state is read inside the
    /// engine, off the thread that activates.
    @Test func makingAnEngineReadsNoState() async {
        let store = MemoryStateStore()
        let engine = makeEngine(store: store)
        #expect(store.loadCount == 0)
        await engine.start()
        #expect(store.loadCount == 1)
        await engine.waitUntilIdle()
    }
}

/// Lets a resolver reach the activation it belongs to.
final class ActivationSlot: Sendable {
    let stored = OSAllocatedUnfairLock<Activation?>(initialState: nil)

    var activation: Activation? {
        stored.withLock { $0 }
    }

    func set(_ activation: Activation) {
        stored.withLock { $0 = activation }
    }
}

/// Runs `work` on another thread; `true` when it did not finish within a second.
func otherThreadIsHeld(_ work: @escaping @Sendable () -> Void) -> Bool {
    let finished = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        work()
        finished.signal()
    }
    return finished.wait(timeout: .now() + 1) == .timedOut
}

/// Activates on this thread while another thread waits for the profile id and
/// makes `call` the moment it appears.
func activateWhileAnotherThreadCalls(_ activation: Activation, _ call: @escaping @Sendable () -> Void) {
    let ready = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        ready.signal()
        while activation.profileId == nil {}
        call()
        done.signal()
    }
    ready.wait()
    activation.retryIdentity()
    done.wait()
}
