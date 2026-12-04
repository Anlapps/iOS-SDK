import Foundation
import Testing
@testable import Apti

@Suite struct StateStoreTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("apti-tests-\(UUID().uuidString)", isDirectory: true)
    }

    func report(createdAt: Date, id: String = "1") -> OutboxReport {
        OutboxReport(
            id: UUID(), profileId: "p", source: .purchase, environment: .sandbox,
            items: [ReportItem(jws: "a.b.c", transactionId: id, environment: .sandbox)],
            idempotencyKey: "tx-p-\(id)", createdAt: createdAt
        )
    }

    @Test func roundTrip() {
        let store = FileStateStore(directory: temporaryDirectory())
        var state = PersistedState.empty
        state.reports = [report(createdAt: now)]
        state.pending.customerUserId = .set("u")
        state.pending.customAttributes = ["k": 1]
        state.pending.customAttributesPending = true
        state.asaTokenDelivered = true
        state.reportedTransactionIds = ["7"]
        store.save(state)
        #expect(store.load() == state)
    }

    @Test func missingIsEmpty() {
        #expect(FileStateStore(directory: temporaryDirectory()).load() == .empty)
    }

    @Test func corruptIsEmpty() throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: directory.appendingPathComponent("state.json"))
        #expect(FileStateStore(directory: directory).load() == .empty)
    }

    @Test func newerFormatIsEmpty() {
        let store = FileStateStore(directory: temporaryDirectory())
        var state = PersistedState.empty
        state.formatVersion = 2
        state.asaTokenDelivered = true
        store.save(state)
        #expect(store.load() == .empty)
    }

    @Test func evictRules() {
        var state = PersistedState.empty
        let old = report(createdAt: now.addingTimeInterval(-31 * 86_400), id: "old")
        let recent = report(createdAt: now.addingTimeInterval(-29 * 86_400), id: "recent")
        state.reports = [old, recent]
        state.evict(now: now)
        #expect(state.reports.map(\.idempotencyKey) == ["tx-p-recent"])

        var crowded = PersistedState.empty
        crowded.reports = (0..<105).map { report(createdAt: now.addingTimeInterval(Double($0)), id: String($0)) }
        crowded.evict(now: now.addingTimeInterval(200))
        #expect(crowded.reports.count == 100)
        #expect(crowded.reports.first?.idempotencyKey == "tx-p-5")
        #expect(crowded.reports.last?.idempotencyKey == "tx-p-104")
    }

    @Test func markReportedDedupesAndCaps() {
        var state = PersistedState.empty
        state.markReported(["1", "2"])
        state.markReported(["2", "3"])
        #expect(state.reportedTransactionIds == ["1", "2", "3"])

        var many = PersistedState.empty
        many.markReported((0..<5005).map(String.init))
        #expect(many.reportedTransactionIds.count == 5000)
        #expect(many.reportedTransactionIds.first == "5")
    }
}

@Suite struct StateOwnerFormatTests {
    /// A state.json written before `owner` existed still loads.
    @Test func fileWithoutOwnerDecodes() throws {
        let old = #"{"formatVersion":1,"pending":{"customAttributes":{},"customAttributesPending":false},"asaTokenDelivered":true,"reports":[],"reportedTransactionIds":["1"]}"#
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(old.utf8))
        #expect(state.owner == nil)
        #expect(state.asaTokenDelivered)
        #expect(state.reportedTransactionIds == ["1"])
    }
}
