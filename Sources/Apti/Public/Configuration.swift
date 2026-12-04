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
        var existingProfileId: (@Sendable () -> ExistingProfileId)?
        var installDate: Date?
        var collectsAppleSearchAdsToken: Bool
        var logLevel: LogLevel

        /// - Parameter apiKey: the app's publishable key, `pub_<app>_<32 hex>`.
        public init(apiKey: String) {
            self.apiKey = apiKey
            self.serverURL = Self.defaultServerURL
            self.existingProfileId = nil
            self.installDate = nil
            self.collectsAppleSearchAdsToken = true
            self.logLevel = .warning
        }

        /// The `/v1` base of the server. Defaults to `https://apti.work/v1`.
        public func with(serverURL: URL) -> Configuration {
            var copy = self
            copy.serverURL = serverURL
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
    }
}

private extension Apti.Configuration {
    static let defaultServerURL: URL = {
        guard let url = URL(string: "https://apti.work/v1") else {
            preconditionFailure("The default server URL is a constant and always parses")
        }
        return url
    }()
}
