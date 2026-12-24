import Foundation
import Testing
@testable import Apti

/// A placement waits for the profile's registration, so the registration waits for nothing it can
/// go without.
@Suite struct RegistrationWaitTests {
    /// The first launch the SDK saw, `ProfileIdentity.firstSeen` of `makeEngine`.
    static let firstSeen = "2023-11-14T22:13:20Z"
    /// `FixedInstallFacts`' purchase date.
    static let purchased = "2026-01-01T00:00:00Z"

    @Test("A late AppTransaction does not hold the first registration: the build type gives the environment, the first launch the install date")
    func lateAppTransaction() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(
            transport: transport, install: FixedInstallFacts(environment: .sandbox, delay: 5),
            installFactsWait: 0.2, fallbackEnvironment: .production
        )
        let started = ContinuousClock.now
        await engine.start()

        let request = try await firstRequest(transport, within: 2)
        #expect(started.duration(to: .now) < .seconds(1.5))
        #expect(request.environment == .production)
        #expect(json(request)["installed_at"] as? String == Self.firstSeen)
    }

    @Test("An AppTransaction in time gives the first registration its install date")
    func appTransactionInTime() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport, install: FixedInstallFacts(delay: 0.1), installFactsWait: 2)
        await engine.start()

        let request = try await firstRequest(transport, within: 3)
        #expect(json(request)["installed_at"] as? String == Self.purchased)
    }

    @Test("Once the server took the profile, its registrations wait for no AppTransaction")
    func registeredProfile() async throws {
        let store = MemoryStateStore()
        let first = makeEngine(store: store)
        await first.start()
        await first.waitUntilIdle()

        let transport = FakeTransport()
        let next = makeEngine(store: store, transport: transport, install: FixedInstallFacts(delay: 5), installFactsWait: 5)
        let started = ContinuousClock.now
        await next.start()

        let request = try await firstRequest(transport, within: 3)
        #expect(started.duration(to: .now) < .seconds(1.5))
        #expect(request.path == "profiles/\(testProfileId)")
    }

    @Test("A profile under another key is a new one to the server: its first registration waits again")
    func anotherKey() async throws {
        let store = MemoryStateStore()
        let first = makeEngine(store: store)
        await first.start()
        await first.waitUntilIdle()

        let transport = FakeTransport()
        let next = makeEngine(
            configuration: Apti.Configuration(apiKey: "pub_t_1"), store: store, transport: transport,
            install: FixedInstallFacts(delay: 0.2), installFactsWait: 3
        )
        await next.start()

        let request = try await firstRequest(transport, within: 4)
        #expect(json(request)["installed_at"] as? String == Self.purchased)
    }

    @Test("A slow AdServices token does not hold the registration")
    func slowToken() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport, adServices: FakeAdServices(delay: 5), tokenWait: 0.2)
        let started = ContinuousClock.now
        await engine.start()

        let request = try await firstRequest(transport, within: 2)
        #expect(started.duration(to: .now) < .seconds(1.5))
        #expect(json(request)["asa_token"] == nil)
    }

    @Test("The install's facts, the device's and the token are read side by side")
    func sideBySide() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(
            transport: transport, adServices: FakeAdServices(delay: 0.4), install: FixedInstallFacts(delay: 0.4),
            device: FixedDeviceFacts(delay: 0.4), installFactsWait: 3, tokenWait: 3
        )
        let started = ContinuousClock.now
        await engine.start()

        let request = try await firstRequest(transport, within: 3)
        // One after another the install's and the device's take 0.8 s; the token's lookup starts with the launch.
        #expect(started.duration(to: .now) < .seconds(0.65))
        #expect(json(request)["asa_token"] as? String == "asa-1")
        #expect(json(request)["installed_at"] as? String == Self.purchased)
        #expect(json(request)["store_country"] as? String == "USA")
    }

    @Test("The environment of a request is known at once, before AppTransaction answers")
    func environmentAtOnce() async {
        let engine = makeEngine(install: FixedInstallFacts(environment: .sandbox, delay: 5), fallbackEnvironment: .production)
        let started = ContinuousClock.now
        #expect(await engine.requestEnvironment() == .production)
        #expect(started.duration(to: .now) < .seconds(1))
    }
}

/// The transport's first request, once it is sent.
func firstRequest(_ transport: FakeTransport, within seconds: TimeInterval) async throws -> TransportRequest {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if let request = await transport.requests.first { return request }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw MissingRequest()
}
