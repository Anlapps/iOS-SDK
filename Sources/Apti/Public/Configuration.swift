import Foundation

extension Apti {
    /// How much the SDK writes to the system log. Secrets are never logged at any level.
    public enum LogLevel: Int, Sendable, Comparable {
        case debug
        case info
        case warning
        case error
        case none

        public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    /// What `Apti.activate(with:)` needs. Built like `AdaptyConfiguration`:
    /// every `with` returns a changed copy.
    public struct Configuration: Sendable {
        let apiKey: String
        var serverURL: URL
        var cdnURL: URL
        var purchaseMode: PurchaseMode
        var productAccess: [String: String]
        var existingProfileId: (@Sendable () -> ExistingProfileId)?
        var installDate: Date?
        var collectsAppleSearchAdsToken: Bool
        var logLevel: LogLevel
        var showsUnreleasedFlows: Bool

        /// - Parameter apiKey: the app's publishable key, `pub_<app>_<32 hex>`.
        public init(apiKey: String) {
            self.apiKey = apiKey
            self.serverURL = Self.defaultServerURL
            self.cdnURL = Self.defaultCDNURL
            self.purchaseMode = .app
            self.productAccess = [:]
            self.existingProfileId = nil
            self.installDate = nil
            self.collectsAppleSearchAdsToken = true
            self.logLevel = .warning
            self.showsUnreleasedFlows = false
        }

        /// The `/v1` base of the server. Defaults to `https://apti.work/v1`.
        public func with(serverURL: URL) -> Configuration {
            var copy = self
            copy.serverURL = serverURL
            return copy
        }

        /// Where the published flows are. Only for a server of one's own.
        public func with(cdnURL: URL) -> Configuration {
            var copy = self
            copy.cdnURL = cdnURL
            return copy
        }

        /// Who buys: the app's own code (the default) or the SDK.
        public func with(purchaseMode: PurchaseMode) -> Configuration {
            var copy = self
            copy.purchaseMode = purchaseMode
            return copy
        }

        /// The access levels the app's products give, product id to level id, as they are set in the
        /// apti console. With it a purchase opens its access at once and without a network even
        /// before anything is published; what the console publishes comes first, and once the server
        /// has seen a purchase, its word is the last.
        public func with(productAccess: [String: String]) -> Configuration {
            var copy = self
            copy.productAccess = productAccess
            return copy
        }

        /// How to read the profile id an earlier integration already stores, so
        /// existing users keep their profile. Asked only while the SDK has no id of
        /// its own, and again on every try while it answers `.unreadable`.
        public func with(existingProfileId provider: @escaping @Sendable () -> ExistingProfileId) -> Configuration {
            var copy = self
            copy.existingProfileId = provider
            return copy
        }

        /// Overrides the install date sent when the profile is created.
        public func with(installDate: Date?) -> Configuration {
            var copy = self
            copy.installDate = installDate
            return copy
        }

        /// Whether the SDK reads the Apple Search Ads token, sends it, and asks Apple's
        /// attribution API for the install's Apple Ads record. On by default.
        public func with(appleSearchAdsTokenCollection enabled: Bool) -> Configuration {
            var copy = self
            copy.collectsAppleSearchAdsToken = enabled
            return copy
        }

        /// The lowest level written to the system log. `.warning` by default.
        public func with(logLevel: LogLevel) -> Configuration {
            var copy = self
            copy.logLevel = logLevel
            return copy
        }

        /// Whether the sandbox also shows flows published for an SDK that is not released yet: the
        /// server gives them to nobody. For an app built with that very SDK, to try them before the
        /// release. Never in production, whatever is set here. Off by default.
        public func with(unreleasedFlows shown: Bool) -> Configuration {
            var copy = self
            copy.showsUnreleasedFlows = shown
            return copy
        }
    }
}

extension Apti.Configuration {
    /// What the products give: by the console, and where it says nothing, by the app. `nil`: nobody said.
    func productAccess(published: [String: String]?) -> [String: String]? {
        productAccess.isEmpty ? published : productAccess.merging(published ?? [:]) { _, console in console }
    }
}

private extension Apti.Configuration {
    static let defaultServerURL = constant("https://apti.work/v1")
    static let defaultCDNURL = constant("https://cdn.apti.work")

    static func constant(_ address: String) -> URL {
        guard let url = URL(string: address) else {
            preconditionFailure("The default addresses are constants and always parse")
        }
        return url
    }
}
