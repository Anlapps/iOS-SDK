import Foundation
import Testing
@testable import Apti

/// Item 1: only our server's final verdict removes data.
@Suite struct EngineVerdictTests {
    func item(_ id: String) -> ReportItem {
        ReportItem(jws: "jws-\(id)", transactionId: id, environment: .production)
    }

    func transactions(_ transport: FakeTransport) async -> [TransportRequest] {
        await transport.requests.filter { $0.path == "transactions" }
    }

    /// A wrong publisher domain answers an HTML 404: the purchase stays queued,
    /// is not hammered in the same pass, and goes at the next trigger.
    @Test func unexpectedAnswerKeepsReport() async {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([http(404, body: "<html>Not Found</html>")])
        await engine.reportPurchase(item("1"))
        await engine.waitUntilIdle()
        #expect(await transactions(transport).count == 1)
        #expect(store.load().reports.count == 1)

        await engine.applicationWillEnterForeground()
        await engine.waitUntilIdle()
        #expect(await transactions(transport).count == 2)
        #expect(store.load().reports.isEmpty)
    }

    /// A CDN's 403 page: nothing more is sent this launch, and nothing is lost.
    @Test func forbiddenStopsAndKeepsReport() async {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([http(403, body: "<html>Attention Required</html>")])
        await engine.reportPurchase(item("1"))
        await engine.waitUntilIdle()
        await engine.reportPurchase(item("2"))
        await engine.waitUntilIdle()
        #expect(await transactions(transport).count == 1)
        #expect(store.load().reports.count == 2)
    }

    /// The registration met an answer that is not our server's: its pending fields
    /// stay pending, and nothing behind it is sent this pass.
    @Test func unexpectedRegistrationAnswerKeepsPendingFields() async {
        var state = PersistedState.empty
        state.pending.attribution = ["network": .string("meta")]
        state.pending.attributionHash = "h1"
        state.reports = [OutboxReport(
            id: UUID(), profileId: testProfileId, source: .purchase, environment: .production,
            items: [item("1")], idempotencyKey: "tx-1", createdAt: testNow
        )]
        let store = MemoryStateStore(state)
        let transport = FakeTransport(script: [http(400, body: "<html>Bad Request</html>")])
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await transport.paths() == ["profiles/\(testProfileId)"])
        #expect(store.load().pending.attribution != nil)
        #expect(store.load().deliveredAttributionHash == nil)
        #expect(store.load().reports.count == 1)

        await engine.applicationWillEnterForeground()
        await engine.waitUntilIdle()
        #expect(await transport.paths() == ["profiles/\(testProfileId)", "profiles/\(testProfileId)", "transactions"])
        #expect(store.load().deliveredAttributionHash == "h1")
    }

    /// Our server's own final refusal still removes the report.
    @Test func knownRefusalDropsReport() async {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([http(400, code: "bundle_mismatch")])
        await engine.reportPurchase(item("1"))
        await engine.waitUntilIdle()
        #expect(store.load().reports.isEmpty)
    }
}

/// Items 2 and 3: the network comes back later; the server asks to wait.
@Suite struct EngineRetryTests {
    func item(_ id: String) -> ReportItem {
        ReportItem(jws: "jws-\(id)", transactionId: id, environment: .production)
    }

    func transactions(_ transport: FakeTransport) async -> [TransportRequest] {
        await transport.requests.filter { $0.path == "transactions" }
    }

    /// The China "allow wireless data" alert: the launch's five tries fail, the
    /// user allows, the app becomes active, and what waits is sent.
    @Test func becomingActiveSendsWhatWaits() async {
        let transport = FakeTransport(script: Array(repeating: .network, count: 5))
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == 5)

        await engine.applicationDidBecomeActive()
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == 6)
    }

    /// Becoming active with nothing waiting sends nothing.
    @Test func becomingActiveWithNothingWaitingIsQuiet() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await engine.applicationDidBecomeActive()
        await engine.waitUntilIdle()
        #expect(await transport.paths() == ["profiles/\(testProfileId)"])
    }

    /// After five failed tries, another pass runs 20 s later, while the process lives.
    @Test func timedRetryAfterTemporaryFailure() async {
        let clock = TestClock()
        let transport = FakeTransport(script: Array(repeating: .network, count: 5))
        let engine = makeEngine(transport: transport, clock: clock, retryInterval: 20)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == 6)
        #expect(clock.sleeps.contains(20))
    }

    /// An answer that will not fix itself sets no timer.
    @Test(arguments: [http(404, body: "<html>"), http(401, code: "invalid_api_key"), http(404, code: "profile_not_found")])
    func noTimedRetryAfterLastingFailure(answer: TransportResult) async {
        let clock = TestClock()
        let transport = FakeTransport(script: [answer])
        let engine = makeEngine(transport: transport, clock: clock, retryInterval: 20)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == 1)
        #expect(clock.sleeps.isEmpty)
    }

    /// Retry-After over 30 s stops the pass, and no trigger sends before it ends.
    @Test func longRetryAfterBlocksTriggers() async {
        let clock = TestClock()
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport, clock: clock)
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([http(429, code: "rate_limited", retryAfter: "600")])
        await engine.reportPurchase(item("1"))
        await engine.waitUntilIdle()
        #expect(await transactions(transport).count == 1)
        #expect(clock.sleeps.isEmpty)

        await engine.applicationDidBecomeActive()
        await engine.reportPurchase(item("2"))
        await engine.waitUntilIdle()
        #expect(await transactions(transport).count == 1)
        #expect(store.load().reports.count == 2)

        clock.advance(600)
        await engine.applicationDidBecomeActive()
        await engine.waitUntilIdle()
        #expect(await transactions(transport).count == 3)
        #expect(store.load().reports.isEmpty)
    }

    /// With the timer on, the next pass waits for the server's time, not 20 s.
    @Test func longRetryAfterTimesTheRetry() async {
        let clock = TestClock()
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport, clock: clock, retryInterval: 20)
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([http(503, code: "internal", retryAfter: "600")])
        await engine.reportPurchase(item("1"))
        await engine.waitUntilIdle()
        #expect(await transactions(transport).count == 2)
        #expect(clock.sleeps == [600])
    }

    /// Pauses inside a pass are a random share of Adapty's bound.
    @Test func backoffUsesJitter() async {
        let clock = TestClock()
        let transport = FakeTransport(script: [.network, .network])
        let engine = makeEngine(transport: transport, clock: clock, random: 0.5)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(clock.sleeps == [1, 2])
        #expect(await transport.requests.count == 3)
    }
}

/// Item 4: the markers in state.json belong to one profile and one API key.
@Suite struct EngineOwnerTests {
    let otherProfileId = "11111111-2222-4333-8444-555555555555"

    func item(_ id: String) -> ReportItem {
        ReportItem(jws: "jws-\(id)", transactionId: id, environment: .production)
    }

    /// Everything the server already had, as markers.
    func deliveredState(owner: StateOwner?) -> PersistedState {
        var state = PersistedState.empty
        state.owner = owner
        state.deliveredAttributionHash = "h-old"
        state.asaTokenDelivered = true
        state.reportedTransactionIds = ["1"]
        state.pending.customAttributes = ["plan": "pro"]
        state.pending.customAttributesPending = false
        return state
    }

    @Test func ownerHoldsAHashNotTheKey() {
        let owner = StateOwner(profileId: testProfileId, apiKey: "pub_t_0")
        #expect(owner.profileId == testProfileId)
        #expect(owner.apiKeyHash.count == 64)
        #expect(!owner.apiKeyHash.contains("pub_t_0"))
        #expect(owner == StateOwner(profileId: testProfileId, apiKey: "pub_t_0"))
        #expect(owner != StateOwner(profileId: testProfileId, apiKey: "pub_t_1"))
    }

    /// A backup restored without the Keychain: a new profile, the old file.
    /// The new profile gets the ASA token, the custom fields and the purchases again.
    @Test(arguments: [
        StateOwner(profileId: "11111111-2222-4333-8444-555555555555", apiKey: "pub_t_0"),
        StateOwner(profileId: testProfileId, apiKey: "pub_old")
    ])
    func newOwnerResetsMarkers(previous: StateOwner) async throws {
        let store = MemoryStateStore(deliveredState(owner: previous))
        let transport = FakeTransport()
        let engine = makeEngine(store: store, transport: transport, history: FakeHistory([item("1")]))
        await engine.start()
        await engine.waitUntilIdle()

        let profile = try await firstBody(transport)
        #expect(profile["asa_token"] as? String == "asa-1")
        #expect((profile["custom_attributes"] as? [String: String]) == ["plan": "pro"])
        let sent = await transport.requests.filter { $0.path == "transactions" }
        #expect(sent.count == 1)
        #expect(store.load().owner == StateOwner(profileId: testProfileId, apiKey: "pub_t_0"))
        #expect(store.load().deliveredAttributionHash == nil)
    }

    /// The same owner keeps its markers: nothing is sent twice.
    @Test func sameOwnerKeepsMarkers() async throws {
        let owner = StateOwner(profileId: testProfileId, apiKey: "pub_t_0")
        let store = MemoryStateStore(deliveredState(owner: owner))
        let transport = FakeTransport()
        let engine = makeEngine(store: store, transport: transport, history: FakeHistory([item("1")]))
        await engine.start()
        await engine.waitUntilIdle()

        let profile = try await firstBody(transport)
        #expect(profile["asa_token"] == nil)
        #expect(profile["custom_attributes"] == nil)
        #expect(await transport.paths() == ["profiles/\(testProfileId)"])
        #expect(store.load().deliveredAttributionHash == "h-old")
    }

    /// A file written before owners existed is taken over as is.
    @Test func fileWithoutOwnerIsAdopted() async throws {
        let store = MemoryStateStore(deliveredState(owner: nil))
        let transport = FakeTransport()
        let engine = makeEngine(store: store, transport: transport, history: FakeHistory([item("1")]))
        await engine.start()
        await engine.waitUntilIdle()

        let profile = try await firstBody(transport)
        #expect(profile["asa_token"] == nil)
        #expect(await transport.paths() == ["profiles/\(testProfileId)"])
        #expect(store.load().owner == StateOwner(profileId: testProfileId, apiKey: "pub_t_0"))
    }

    /// A new owner never loses a queued purchase: it goes under its own profile id.
    @Test func ownerChangeKeepsOutbox() async {
        var state = deliveredState(owner: StateOwner(profileId: otherProfileId, apiKey: "pub_t_0"))
        state.reports = [OutboxReport(
            id: UUID(), profileId: otherProfileId, source: .purchase, environment: .production,
            items: [item("9")], idempotencyKey: "tx-\(otherProfileId)-9", createdAt: testNow
        )]
        let store = MemoryStateStore(state)
        let transport = FakeTransport()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()

        let sent = await transport.requests.filter { $0.path == "transactions" }
        #expect(sent.map(\.idempotencyKey) == ["tx-\(otherProfileId)-9"])
        #expect(sent.map(\.profileId) == [otherProfileId])
        #expect(store.load().reports.isEmpty)
    }

    /// The same AppsFlyer data on the next launch reaches the new profile.
    @Test func attributionIsResentAfterOwnerChange() async throws {
        let attribution = Apti.Attribution(network: "meta")
        var state = deliveredState(owner: StateOwner(profileId: otherProfileId, apiKey: "pub_t_0"))
        state.deliveredAttributionHash = attribution.contentHash()
        let store = MemoryStateStore(state)
        let transport = FakeTransport()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await engine.updateAttribution(attribution)
        await engine.waitUntilIdle()

        let profile = try await lastBody(transport)
        #expect(profile["attribution"] != nil)
    }
}

/// Fixes from the final review.
@Suite struct EngineReviewFixTests {
    let otherProfileId = "11111111-2222-4333-8444-555555555555"

    func item(_ id: String) -> ReportItem {
        ReportItem(jws: "jws-\(id)", transactionId: id, environment: .production)
    }

    func report(_ id: String, profileId: String = testProfileId, items: [ReportItem]? = nil) -> OutboxReport {
        OutboxReport(
            id: UUID(), profileId: profileId, source: .purchase, environment: .production,
            items: items ?? [item(id)], idempotencyKey: "tx-\(profileId)-\(id)", createdAt: testNow
        )
    }

    func transactions(_ transport: FakeTransport) async -> [TransportRequest] {
        await transport.requests.filter { $0.path == "transactions" }
    }

    /// I-1: a publisher domain that redirects to its landing page answers 200 HTML.
    @Test func htmlSuccessIsNotADelivery() async {
        var state = PersistedState.empty
        state.pending.attribution = ["network": .string("meta")]
        state.pending.attributionHash = "h1"
        state.reports = [report("1")]
        let store = MemoryStateStore(state)
        let landing = http(200, body: "<html>Welcome</html>")
        let transport = FakeTransport(script: [landing])
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(store.load().pending.attribution != nil)
        #expect(store.load().deliveredAttributionHash == nil)
        #expect(store.load().asaTokenDelivered == false)

        await transport.setScript([http(200), landing])
        await engine.applicationDidBecomeActive()
        await engine.waitUntilIdle()
        #expect(store.load().reports.count == 1)
    }

    /// I-2: a proxy's 413 page neither splits nor drops.
    @Test func foreignTooLargeKeepsReport() async {
        let store = MemoryStateStore()
        let transport = FakeTransport()
        let history = FakeHistory()
        let engine = makeEngine(store: store, transport: transport, history: history)
        await engine.start()
        await engine.waitUntilIdle()
        history.setItems([item("1"), item("2")])
        await transport.setScript([http(413, body: "<html>Payload Too Large</html>")])
        await engine.reportRestore()
        await engine.waitUntilIdle()
        #expect(await transactions(transport).count == 1)
        #expect(store.load().reports.map(\.items.count) == [2])
    }

    /// I-3: a report of an earlier profile the server does not know cannot be fixed
    /// by registering this one; it is dropped (the launch snapshot carries its
    /// purchases for this profile) and the queue goes on.
    @Test func foreignProfileNotFoundIsDroppedAndQueueGoesOn() async {
        var state = PersistedState.empty
        state.owner = StateOwner(profileId: otherProfileId, apiKey: "pub_t_0")
        state.reports = [report("9", profileId: otherProfileId), report("1")]
        let store = MemoryStateStore(state)
        let transport = FakeTransport(script: [http(200), http(404, code: "profile_not_found")])
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await transport.paths() == ["profiles/\(testProfileId)", "transactions", "transactions"])
        #expect(store.load().reports.isEmpty)
    }

    /// I-3: a report that met an unexpected answer goes to the back, so one stuck
    /// report does not hold the others.
    @Test func unexpectedAnswerMovesReportBack() async {
        var state = PersistedState.empty
        state.reports = [report("1"), report("2")]
        let store = MemoryStateStore(state)
        let transport = FakeTransport(script: [http(200), http(404, body: "<html>")])
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await engine.applicationDidBecomeActive()
        await engine.waitUntilIdle()
        let keys = await transactions(transport).map(\.idempotencyKey)
        #expect(keys == ["tx-\(testProfileId)-1", "tx-\(testProfileId)-2", "tx-\(testProfileId)-1"])
    }

    /// I-4: a timed pass sends each request once, as Adapty's 20 s loop does.
    @Test func timedPassTriesOnce() async {
        let clock = TestClock()
        let transport = FakeTransport(script: Array(repeating: .network, count: 6))
        let engine = makeEngine(transport: transport, clock: clock, retryInterval: 20)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == 7)
        #expect(clock.sleeps == [2, 4, 8, 16, 20, 20])
    }
}
