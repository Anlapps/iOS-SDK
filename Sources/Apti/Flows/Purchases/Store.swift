import Foundation
import StoreKit

/// StoreKit as the SDK buys through it.
protocol PurchasingStore: Sendable {
    func purchase(_ product: Apti.Product, appAccountToken: UUID?) async -> Apti.PurchaseOutcome
    /// Asks the App Store for the user's purchases; the system may ask them to sign in.
    func sync() async throws
    /// Tells the App Store the purchase is delivered.
    func finish(_ transaction: Transaction) async
    /// Transactions that end outside a purchase call: approved later, made on another device,
    /// renewed, refunded, or left unfinished by an earlier launch.
    func updates() -> AsyncStream<VerificationResult<Transaction>>
    /// Purchases begun on the app's App Store page.
    func promotions() -> AsyncStream<Promotion>
}

/// A purchase the user began on the App Store.
struct Promotion: Sendable {
    let product: StoreKit.Product
    let offer: StoreKit.Product.SubscriptionOffer?
}

struct AppStorePurchases: PurchasingStore {
    @MainActor
    func purchase(_ product: Apti.Product, appAccountToken: UUID?) async -> Apti.PurchaseOutcome {
        guard let storeKitProduct = product.storeKitProduct else { return .failed(Apti.FlowError.unavailableProduct) }
        do {
            var options: Set<StoreKit.Product.PurchaseOption> = appAccountToken.map { [.appAccountToken($0)] } ?? []
            if #available(iOS 18.0, macOS 15.0, *), let offer = product.promotedOffer, offer.type == .winBack {
                options.insert(.winBackOffer(offer))
            }
            switch try await storeKitProduct.purchase(options: options) {
            case .success(let signed):
                if case .unverified(_, let error) = signed { return .failed(error) }
                return .purchased(signed)
            case .userCancelled:
                return .cancelled
            case .pending:
                return .pending
            @unknown default:
                return .failed(StoreKitError.unknown)
            }
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            return .failed(error)
        }
    }

    func sync() async throws {
        try await AppStore.sync()
    }

    func finish(_ transaction: Transaction) async {
        await transaction.finish()
    }

    func updates() -> AsyncStream<VerificationResult<Transaction>> {
        Self.stream { continuation in
            for await signed in Transaction.updates { continuation.yield(signed) }
        }
    }

    func promotions() -> AsyncStream<Promotion> {
        Self.stream { continuation in
            guard #available(iOS 16.4, macOS 14.4, *) else { return }
            for await intent in PurchaseIntent.intents {
                var offer: StoreKit.Product.SubscriptionOffer?
                if #available(iOS 18.0, macOS 15.0, *) { offer = intent.offer }
                continuation.yield(Promotion(product: intent.product, offer: offer))
            }
        }
    }
}

private extension AppStorePurchases {
    /// `source` as a stream that ends with its reader.
    static func stream<Element: Sendable>(
        _ source: @escaping @Sendable (AsyncStream<Element>.Continuation) async -> Void
    ) -> AsyncStream<Element> {
        AsyncStream { continuation in
            let task = Task {
                await source(continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
