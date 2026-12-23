import Foundation

extension Apti {
    /// The user as apti knows them: what they may use, and what they bought.
    public struct Profile: Sendable, Equatable {
        /// The same as `Apti.profileId`.
        public let profileId: String
        /// The app's own id of the user, once they signed in.
        public let customerUserId: String?
        /// Every access level of the app by its key, the closed ones too.
        public let accessLevels: [String: AccessLevel]
        /// The newest first.
        public let subscriptions: [Subscription]
        /// Purchases that do not renew, the newest first.
        public let oneTimePurchases: [OneTimePurchase]

        /// Public for the app's own tests and previews.
        public init(
            profileId: String, customerUserId: String? = nil, accessLevels: [AccessLevel] = [],
            subscriptions: [Subscription] = [], oneTimePurchases: [OneTimePurchase] = []
        ) {
            self.profileId = profileId
            self.customerUserId = customerUserId
            self.accessLevels = Dictionary(accessLevels.map { ($0.id, $0) }) { first, _ in first }
            self.subscriptions = subscriptions
            self.oneTimePurchases = oneTimePurchases
        }

        /// Whether the access level is open now.
        public func hasAccess(to level: String) -> Bool {
            accessLevels[level]?.isActive ?? false
        }
    }

    /// Whether this user has one of the app's access levels.
    public struct AccessLevel: Sendable, Equatable, Identifiable {
        /// The level's key, as the apti console names it.
        public let id: String
        public let isActive: Bool
        /// `nil`: for life, or the store gave no end date.
        public let expiresAt: Date?
        public let willRenew: Bool
        /// A free trial gives it now.
        public let isTrial: Bool
        /// The payment failed, and the App Store keeps the access open while it tries again.
        public let isInGracePeriod: Bool
        /// The store product that gives it.
        public let productId: String?
        /// `apple` for the App Store.
        public let store: String?

        /// Bought once and for all.
        public var isLifetime: Bool { isActive && expiresAt == nil && !willRenew }

        /// Public for the app's own tests and previews.
        public init(
            id: String, isActive: Bool, expiresAt: Date? = nil, willRenew: Bool = false, isTrial: Bool = false,
            isInGracePeriod: Bool = false, productId: String? = nil, store: String? = nil
        ) {
            self.id = id
            self.isActive = isActive
            self.expiresAt = expiresAt
            self.willRenew = willRenew
            self.isTrial = isTrial
            self.isInGracePeriod = isInGracePeriod
            self.productId = productId
            self.store = store
        }
    }

    /// One subscription with all its renewals.
    public struct Subscription: Sendable, Equatable, Identifiable {
        public enum State: String, Sendable {
            case trial
            case active
            /// The payment failed; the access stays open while the App Store tries again.
            case gracePeriod = "grace"
            /// The payment failed; the access is closed while the App Store tries again.
            case billingRetry = "billing_retry"
            case expired
            case refunded
            case revoked
            /// A state this version of the SDK does not know.
            case unknown
        }

        /// The App Store's id of its first transaction.
        public let id: String
        public let productId: String
        public let state: State
        public let willRenew: Bool
        public let startedAt: Date?
        /// The end of the paid period.
        public let expiresAt: Date?
        public let isSandbox: Bool

        /// Public for the app's own tests and previews.
        public init(
            id: String, productId: String, state: State, willRenew: Bool = false,
            startedAt: Date? = nil, expiresAt: Date? = nil, isSandbox: Bool = false
        ) {
            self.id = id
            self.productId = productId
            self.state = state
            self.willRenew = willRenew
            self.startedAt = startedAt
            self.expiresAt = expiresAt
            self.isSandbox = isSandbox
        }
    }

    /// A purchase that does not renew: for life, consumable or for a fixed time.
    public struct OneTimePurchase: Sendable, Equatable, Identifiable {
        /// The App Store's transaction id.
        public let id: String
        public let productId: String
        public let purchasedAt: Date?
        public let isRefunded: Bool

        /// Public for the app's own tests and previews.
        public init(id: String, productId: String, purchasedAt: Date? = nil, isRefunded: Bool = false) {
            self.id = id
            self.productId = productId
            self.purchasedAt = purchasedAt
            self.isRefunded = isRefunded
        }
    }
}
