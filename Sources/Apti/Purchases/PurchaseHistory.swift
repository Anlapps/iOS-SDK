import Foundation
import StoreKit

/// What StoreKit knows this Apple ID bought: the newest transaction of each chain.
protocol PurchaseHistorySource: Sendable {
    func latestPerChain() async -> [ReportItem]
}

/// `Transaction.all`, read without side effects: verified only, the newest per
/// `originalID`, Xcode transactions left out. Unlike `currentEntitlements` it
/// includes expired chains and chains in billing retry, so the server sees the
/// person's whole history.
struct StoreKitPurchaseHistory: PurchaseHistorySource {
    func latestPerChain() async -> [ReportItem] {
        var newest: [UInt64: (purchaseDate: Date, item: ReportItem)] = [:]
        for await result in Transaction.all {
            guard case .verified(let transaction) = result,
                  let item = StoreKitItem.reportItem(from: result)
            else { continue }
            if let current = newest[transaction.originalID], current.purchaseDate >= transaction.purchaseDate {
                continue
            }
            newest[transaction.originalID] = (transaction.purchaseDate, item)
        }
        return newest.values.map(\.item)
    }
}
