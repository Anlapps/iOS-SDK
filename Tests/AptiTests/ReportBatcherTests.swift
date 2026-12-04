import Foundation
import Testing
@testable import Apti

@Suite struct ReportBatcherTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func item(_ id: String, _ environment: WireEnvironment = .production, jwsLength: Int = 10) -> ReportItem {
        ReportItem(jws: String(repeating: "j", count: jwsLength), transactionId: id, environment: environment)
    }

    func reports(_ items: [ReportItem], _ source: RequestSource, _ style: ReportKeyStyle) -> [OutboxReport] {
        ReportBatcher.reports(for: items, source: source, profileId: "p", keyStyle: style, now: now, makeUUID: { UUID() })
    }

    @Test func purchaseKey() throws {
        let result = reports([item("2000000123")], .purchase, .purchase)
        let report = try #require(result.first)
        #expect(result.count == 1)
        #expect(report.idempotencyKey == "tx-p-2000000123")
        #expect(report.source == .purchase)
        #expect(report.profileId == "p")
        #expect(report.createdAt == now)
        #expect(report.environment == .production)
    }

    @Test func splitsByCountAndSorts() {
        let items = (1...450).map { item(String($0)) }.shuffled()
        let result = reports(items, .observer, .snapshot)
        #expect(result.map(\.items.count) == [200, 200, 50])
        let ids = result.flatMap { $0.items.map(\.transactionId) }
        #expect(ids == (1...450).map(String.init))
    }

    @Test func splitsByEnvironment() {
        let result = reports([item("3", .sandbox), item("1", .production), item("2", .sandbox)], .observer, .snapshot)
        #expect(result.map(\.environment) == [.production, .sandbox])
        #expect(result[1].items.map(\.transactionId) == ["2", "3"])
    }

    @Test func splitsByBodySize() {
        let items = (1...5).map { item(String($0), jwsLength: 300_000) }
        #expect(reports(items, .observer, .snapshot).map(\.items.count) == [3, 2])
    }

    @Test func snapshotKeyIgnoresInputOrder() throws {
        let first = try #require(reports([item("1"), item("2"), item("3")], .observer, .snapshot).first)
        let second = try #require(reports([item("3"), item("1"), item("2")], .observer, .snapshot).first)
        #expect(first.idempotencyKey == second.idempotencyKey)
        #expect(first.idempotencyKey.hasPrefix("snap-"))
        #expect(first.idempotencyKey.count == 69)

        let restoreSource = try #require(reports([item("1"), item("2"), item("3")], .restore, .snapshot).first)
        #expect(restoreSource.idempotencyKey != first.idempotencyKey)
    }

    @Test func restoreKeyPerBatch() throws {
        let restoreId = try #require(UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"))
        let items = (1...201).map { item(String($0)) }
        let result = reports(items, .restore, .restore(restoreId))
        #expect(result.map(\.idempotencyKey) == [
            "restore-p-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa-0",
            "restore-p-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa-1"
        ])
        #expect(result.allSatisfy { $0.source == .restore })
    }

    @Test func emptyInputNoReports() {
        #expect(reports([], .observer, .snapshot).isEmpty)
    }
}
