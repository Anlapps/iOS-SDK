import Foundation

/// One level as `GET /v1/access-levels` writes it.
struct WireAccessLevel: Codable, Sendable, Equatable {
    let key: String
    let active: Bool
    let expiresAt: String?
    let willRenew: Bool?
    let productId: String?
    let store: String?

    enum CodingKeys: String, CodingKey {
        case key, active, store
        case expiresAt = "expires_at"
        case willRenew = "will_renew"
        case productId = "product_id"
    }

    /// Active, and by the device's clock not over yet. A level that was past its end already when
    /// the server called it active (a grace period without a known end, a device clock that runs
    /// ahead) stands by the server's word for a day.
    func stands(at now: Date, answeredAt: Date) -> Bool {
        guard active, let end = expiresAt.flatMap(WireDate.parse) else { return active }
        if end > now { return true }
        return end <= answeredAt && now.timeIntervalSince(answeredAt) < Self.trust
    }

    static let trust: TimeInterval = 86_400
}

struct AccessLevelsAnswer: Codable, Sendable, Equatable {
    let accessLevels: [WireAccessLevel]

    enum CodingKeys: String, CodingKey {
        case accessLevels = "access_levels"
    }
}

/// The profile as the server shows it: what was bought, and whether the server has seen a purchase.
struct ProfileView: Codable, Sendable, Equatable {
    struct Subscription: Codable, Sendable, Equatable {
        let originalTransactionId: String
        let productId: String
        let state: String?
        let willRenew: Bool?
        let startedAt: String?
        let currentPeriodEnd: String?
        let environment: String?

        enum CodingKeys: String, CodingKey {
            case state, environment
            case originalTransactionId = "original_transaction_id"
            case productId = "product_id"
            case willRenew = "will_renew"
            case startedAt = "started_at"
            case currentPeriodEnd = "current_period_end"
        }
    }

    struct OneTime: Codable, Sendable, Equatable {
        let transactionId: String
        let productId: String?
        let purchasedAt: String?
        let refunded: Bool?

        enum CodingKeys: String, CodingKey {
            case refunded
            case transactionId = "transaction_id"
            case productId = "product_id"
            case purchasedAt = "purchased_at"
        }
    }

    let customerUserId: String?
    let subscriptions: [Subscription]?
    let nonSubscriptions: [OneTime]?

    enum CodingKeys: String, CodingKey {
        case subscriptions
        case customerUserId = "customer_user_id"
        case nonSubscriptions = "non_subscriptions"
    }

    /// A chain on the bought product running at least as long as the transaction, or a one-time
    /// purchase by its id. The chain alone is not enough: an old one may still show its old state.
    func lists(_ purchase: OwnedProduct) -> Bool {
        guard purchase.isSubscription else {
            return nonSubscriptions?.contains { $0.transactionId == purchase.transactionId } ?? false
        }
        return subscriptions?.contains { chain in
            guard chain.originalTransactionId == purchase.originalId, chain.productId == purchase.productId else { return false }
            guard let expiresAt = purchase.expiresAt, let end = chain.currentPeriodEnd.flatMap(WireDate.parse) else { return true }
            // The server keeps milliseconds.
            return end.timeIntervalSince(expiresAt) > -1
        } ?? false
    }

    /// The running subscription on a product: tells a trial and a grace period from a paid period.
    func running(_ productId: String?) -> Subscription? {
        let live: Set<String> = ["trial", "active", "grace"]
        return subscriptions?.first { $0.productId == productId && $0.state.map(live.contains) == true }
    }
}

/// The view as the answers of `POST /v1/profiles` and `POST /v1/transactions` carry it.
struct ProfileEnvelope: Decodable, Sendable {
    let profile: ProfileView?
}

extension Apti.Subscription {
    init(_ wire: ProfileView.Subscription) {
        self.init(
            id: wire.originalTransactionId, productId: wire.productId,
            state: wire.state.flatMap(State.init(rawValue:)) ?? .unknown, willRenew: wire.willRenew ?? false,
            startedAt: wire.startedAt.flatMap(WireDate.parse), expiresAt: wire.currentPeriodEnd.flatMap(WireDate.parse),
            isSandbox: wire.environment == "Sandbox"
        )
    }
}

extension Apti.OneTimePurchase {
    init(_ wire: ProfileView.OneTime) {
        self.init(
            id: wire.transactionId, productId: wire.productId ?? "",
            purchasedAt: wire.purchasedAt.flatMap(WireDate.parse), isRefunded: wire.refunded ?? false
        )
    }
}

/// The server's dates, with or without a fraction of a second.
enum WireDate {
    static func parse(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}
