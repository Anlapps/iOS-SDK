import Foundation
import StoreKit

/// A product the user has by StoreKit's word: a verified transaction, not revoked.
struct OwnedProduct: Codable, Sendable, Equatable {
    let productId: String
    let transactionId: String
    let originalId: String
    let expiresAt: Date?
    let isSubscription: Bool
    /// A free trial runs now.
    let isTrial: Bool
    /// Made with StoreKit testing in Xcode: the server never hears of it, StoreKit alone decides.
    let isLocal: Bool

    init(
        productId: String, transactionId: String, originalId: String, expiresAt: Date?, isSubscription: Bool,
        isTrial: Bool = false, isLocal: Bool = false
    ) {
        self.productId = productId
        self.transactionId = transactionId
        self.originalId = originalId
        self.expiresAt = expiresAt
        self.isSubscription = isSubscription
        self.isTrial = isTrial
        self.isLocal = isLocal
    }

    init(_ transaction: Transaction) {
        self.init(
            productId: transaction.productID,
            transactionId: String(transaction.id),
            originalId: String(transaction.originalID),
            expiresAt: transaction.expirationDate,
            isSubscription: transaction.productType == .autoRenewable,
            isTrial: Self.isFreeTrial(transaction),
            isLocal: StoreKitItem.environment(of: transaction) == nil
        )
    }
}

protocol OwnedProductsSource: Sendable {
    /// StoreKit's current entitlements.
    func current() async -> [OwnedProduct]
    /// Whether StoreKit took the purchase back.
    func isRevoked(_ purchase: OwnedProduct) async -> Bool
}

struct StoreKitOwnedProducts: OwnedProductsSource {
    func current() async -> [OwnedProduct] {
        // StoreKit answers from the device; when it does not at all, the server decides alone.
        await firstResult(within: Self.patience) {
            var owned: [OwnedProduct] = []
            for await result in Transaction.currentEntitlements {
                guard case .verified(let transaction) = result, transaction.revocationDate == nil else { continue }
                owned.append(OwnedProduct(transaction))
            }
            return owned
        } ?? []
    }

    func isRevoked(_ purchase: OwnedProduct) async -> Bool {
        guard case .verified(let latest) = await Transaction.latest(for: purchase.productId) else { return false }
        return String(latest.id) == purchase.transactionId && latest.revocationDate != nil
    }
}

/// The entitlements without those of a user who signed out of the app on this device: they stay
/// with that user until this one restores them.
struct OwnEntitlements: OwnedProductsSource {
    let source: OwnedProductsSource
    /// The first transactions of the chains that are someone else's.
    let othersChains: @Sendable () async -> Set<String>

    func current() async -> [OwnedProduct] {
        let others = await othersChains()
        return await source.current().filter { !others.contains($0.originalId) }
    }

    func isRevoked(_ purchase: OwnedProduct) async -> Bool {
        await source.isRevoked(purchase)
    }
}

private extension StoreKitOwnedProducts {
    static let patience: TimeInterval = 5
}

private extension OwnedProduct {
    static func isFreeTrial(_ transaction: Transaction) -> Bool {
        if #available(iOS 17.2, macOS 14.2, *) { return transaction.offer?.paymentMode == .freeTrial }
        return transaction.offerPaymentModeStringRepresentation == "FREE_TRIAL"
    }
}
