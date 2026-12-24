import Foundation
import os
import Testing
@testable import Apti

@Suite struct EngineReportsTests {
    func item(_ id: String, _ environment: WireEnvironment = .production) -> ReportItem {
        ReportItem(jws: "jws-\(id)", transactionId: id, environment: environment)
    }

    func transactions(_ transport: FakeTransport) async -> [TransportRequest] {
        await transport.requests.filter { $0.path == "transactions" }
    }

    func accepted(_ ids: [String]) -> TransportResult {
        let list = ids.map { "\"\($0)\"" }.joined(separator: ",")
        return http(200, body: #"{"profile":{},"accepted":[\#(list)],"rejected":[]}"#)
    }

    @Test func purchaseReported() async throws {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([accepted(["2000000123"])])
        await engine.reportPurchase(item("2000000123"))
        await engine.waitUntilIdle()

        let sent = await transactions(transport)
        #expect(sent.count == 1)
        let request = try #require(sent.first)
        #expect(request.idempotencyKey == "tx-\(testProfileId)-2000000123")
        #expect(request.environment == .production)
        #expect(json(request)["request_source"] as? String == "purchase")
        #expect((json(request)["transactions"] as? [[String: String]]) == [["jws": "jws-2000000123"]])
        #expect(store.load().reports.isEmpty)
        #expect(store.load().reportedTransactionIds == ["2000000123"])
    }

    @Test func registrationFirst() async {
        let store = MemoryStateStore()
        let failing = FakeTransport(script: Array(repeating: .network, count: 10))
        let first = makeEngine(store: store, transport: failing)
        await first.start()
        await first.waitUntilIdle()
        await first.reportPurchase(item("1"))
        await first.waitUntilIdle()
        #expect(store.load().reports.count == 1)

        let transport = FakeTransport()
        let second = makeEngine(store: store, transport: transport)
        await second.start()
        await second.waitUntilIdle()
        #expect(await transport.paths() == ["profiles/\(testProfileId)", "transactions"])
    }

    @Test func notFoundRegistersAndRetriesSameKey() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([http(404, code: "profile_not_found"), http(200), accepted(["1"])])
        await engine.reportPurchase(item("1"))
        await engine.waitUntilIdle()

        #expect(await transport.paths() == ["profiles/\(testProfileId)", "transactions", "profiles/\(testProfileId)", "transactions"])
        let keys = await transactions(transport).map(\.idempotencyKey)
        #expect(keys == ["tx-\(testProfileId)-1", "tx-\(testProfileId)-1"])
    }

    @Test func conflictWithoutRetryAfterIsDropped() async {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([http(409, code: "idempotency_conflict")])
        await engine.reportPurchase(item("1"))
        await engine.waitUntilIdle()
        #expect(await transactions(transport).count == 1)
        #expect(store.load().reports.isEmpty)
    }

    @Test func conflictWithRetryAfterIsRetried() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([http(409, code: "idempotency_conflict", retryAfter: "1"), accepted(["1"])])
        await engine.reportPurchase(item("1"))
        await engine.waitUntilIdle()
        let keys = await transactions(transport).map(\.idempotencyKey)
        #expect(keys == ["tx-\(testProfileId)-1", "tx-\(testProfileId)-1"])
    }

    @Test func tooLargeSplits() async throws {
        let transport = FakeTransport()
        let history = FakeHistory()
        let engine = makeEngine(transport: transport, history: history)
        await engine.start()
        await engine.waitUntilIdle()
        history.setItems([item("1"), item("2")])
        await transport.setScript([http(413, code: "invalid_body"), accepted(["1"]), accepted(["2"])])
        await engine.reportRestore()
        await engine.waitUntilIdle()

        let sent = await transactions(transport)
        #expect(sent.map { (json($0)["transactions"] as? [Any])?.count } == [2, 1, 1])
        let original = try #require(sent.first?.idempotencyKey)
        #expect(sent.dropFirst().map(\.idempotencyKey) == ["\(original)-a", "\(original)-b"])
    }

    @Test func outboxSurvivesRestart() async throws {
        let store = MemoryStateStore()
        let failing = FakeTransport()
        let first = makeEngine(store: store, transport: failing)
        await first.start()
        await first.waitUntilIdle()
        await failing.setScript(Array(repeating: .network, count: 5))
        await first.reportPurchase(item("7"))
        await first.waitUntilIdle()
        #expect(store.load().reports.count == 1)

        let transport = FakeTransport()
        let second = makeEngine(store: store, transport: transport)
        await second.start()
        await second.waitUntilIdle()
        let sent = await transactions(transport)
        #expect(sent.map(\.idempotencyKey) == ["tx-\(testProfileId)-7"])
        #expect(store.load().reports.isEmpty)
    }

    @Test func snapshotOnStartAndSkipsReported() async {
        let store = MemoryStateStore()
        let history = FakeHistory([item("1"), item("2")])
        let transport = FakeTransport(script: [http(200), accepted(["1", "2"])])
        let first = makeEngine(store: store, transport: transport, history: history)
        await first.start()
        await first.waitUntilIdle()
        let snapshot = await transactions(transport)
        #expect(snapshot.count == 1)
        #expect(json(snapshot[0])["request_source"] as? String == "observer")
        #expect(snapshot[0].idempotencyKey?.hasPrefix("snap-") == true)

        let again = FakeTransport()
        let second = makeEngine(store: store, transport: again, history: history)
        await second.start()
        await second.waitUntilIdle()
        #expect(await transactions(again).isEmpty)
    }

    @Test func rejectedIdsCountAsReported() async {
        let store = MemoryStateStore()
        let history = FakeHistory([item("1")])
        let transport = FakeTransport(script: [
            http(200), http(200, body: #"{"accepted":[],"rejected":[{"transaction_id":"1","code":"invalid_signature"}]}"#)
        ])
        let engine = makeEngine(store: store, transport: transport, history: history)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(store.load().reportedTransactionIds == ["1"])
    }

    @Test func reportRefusedWholeRefusesNoPurchase() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        let refused = OSAllocatedUnfairLock<[[String]]>(initialState: [])
        await engine.setAnswerHandlers(profile: { _, _ in }, transactions: { _, ids in refused.withLock { $0.append(ids) } })
        await transport.setScript([
            http(409, code: "idempotency_conflict"),
            http(200, body: #"{"accepted":[],"rejected":[{"transaction_id":"2","code":"invalid_signature"}]}"#)
        ])
        await engine.reportPurchase(item("1"))
        await engine.waitUntilIdle()
        await engine.reportPurchase(item("2"))
        await engine.waitUntilIdle()
        // A report dropped whole says nothing of its purchase; only an id the server names is refused.
        #expect(refused.withLock { $0 } == [[], ["2"]])
    }

    @Test func snapshotSkipsQueued() async {
        let store = MemoryStateStore()
        let failing = FakeTransport()
        let first = makeEngine(store: store, transport: failing)
        await first.start()
        await first.waitUntilIdle()
        await failing.setScript(Array(repeating: .network, count: 5))
        await first.reportPurchase(item("1"))
        await first.waitUntilIdle()

        let transport = FakeTransport()
        let second = makeEngine(store: store, transport: transport, history: FakeHistory([item("1")]))
        await second.start()
        await second.waitUntilIdle()
        let sent = await transactions(transport)
        #expect(sent.count == 1)
        #expect(json(sent[0])["request_source"] as? String == "purchase")
    }

    @Test func restoreNewKeyEachTime() async {
        let transport = FakeTransport()
        let history = FakeHistory()
        let engine = makeEngine(transport: transport, history: history)
        await engine.start()
        await engine.waitUntilIdle()
        history.setItems([item("1")])
        await engine.reportRestore()
        await engine.waitUntilIdle()
        await engine.reportRestore()
        await engine.waitUntilIdle()

        let sent = await transactions(transport)
        #expect(sent.count == 2)
        #expect(sent.allSatisfy { json($0)["request_source"] as? String == "restore" })
        #expect(sent[0].idempotencyKey != sent[1].idempotencyKey)
    }

    @Test func emptyRestoreSendsNothing() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await engine.reportRestore()
        await engine.waitUntilIdle()
        #expect(await transactions(transport).isEmpty)
    }

    @Test func oldReportsEvicted() async {
        var state = PersistedState.empty
        state.reports = [OutboxReport(
            id: UUID(), profileId: testProfileId, source: .purchase, environment: .production,
            items: [item("1")], idempotencyKey: "tx-old", createdAt: testNow.addingTimeInterval(-31 * 86_400)
        )]
        let store = MemoryStateStore(state)
        let transport = FakeTransport()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await transactions(transport).isEmpty)
        #expect(store.load().reports.isEmpty)
    }

    @Test func environmentsSeparated() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport, history: FakeHistory([item("1", .sandbox), item("2", .production)]))
        await engine.start()
        await engine.waitUntilIdle()
        let sent = await transactions(transport)
        #expect(sent.map(\.environment) == [.production, .sandbox])
        #expect(sent.map { ((json($0)["transactions"] as? [[String: String]])?.first?["jws"]) } == ["jws-2", "jws-1"])
    }

    @Test func gaveUpKeepsReportAndStopsPass() async {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        // One pass for both: it gives up on report 1 after five tries and never reaches report 2.
        await transport.setScript(Array(repeating: http(503, code: "internal"), count: 10))
        await engine.reportPurchase(item("1"))
        await engine.reportPurchase(item("2"))
        await engine.waitUntilIdle()
        let sent = await transactions(transport)
        #expect(sent.count == 5)
        #expect(sent.allSatisfy { $0.idempotencyKey == "tx-\(testProfileId)-1" })
        #expect(store.load().reports.count == 2)
    }
}
