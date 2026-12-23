import Foundation
import StoreKit

extension Apti {
    /// How a purchase went.
    public enum PurchaseOutcome: Sendable {
        /// Bought. With the signed transaction the SDK reports the purchase to the apti server by
        /// itself and ties it to the paywall; without it the app calls `Apti.reportPurchase`.
        case purchased(VerificationResult<Transaction>?)
        case cancelled
        /// Waiting for approval (Ask to Buy) or for the bank.
        case pending
        case failed(any Error)
    }

    /// How a restore went.
    public enum RestoreOutcome: Sendable {
        /// The user has access now.
        case restored
        /// There is nothing to restore.
        case nothingToRestore
        /// The user closed the App Store's sign-in.
        case cancelled
        case failed(any Error)
    }

    /// Who buys.
    public enum PurchaseMode: Sendable {
        /// The app's own code, for example another purchase SDK: a flow hands its purchases to a
        /// `PurchaseHandler`. The SDK never touches StoreKit's transactions. The default.
        case app
        /// The SDK, with StoreKit 2: it buys, restores, listens to `Transaction.updates` and finishes
        /// transactions. Never together with another SDK that does the same.
        case sdk
    }

    /// Buys and restores for flows and paywalls in the app's own way. Used instead of the SDK's own
    /// purchases wherever it is given.
    public protocol PurchaseHandler: Sendable {
        func purchase(_ product: Product) async -> PurchaseOutcome
        func restore() async -> RestoreOutcome
    }
}
