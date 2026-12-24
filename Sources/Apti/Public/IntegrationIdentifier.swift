import Foundation

extension Apti {
    /// An id another SDK gave this install, so the server can send that service the install's
    /// purchases. The keys are Adapty's `AdaptyIntegrationIdentifier` keys.
    ///
    /// Each one goes in the profile's custom attributes under its key, and counts toward their
    /// 30 keys. It belongs to the install, not to a user: after `identify` or `logout` it goes on
    /// with the device's next profile.
    public struct IntegrationIdentifier: Hashable, Sendable {
        public let key: Key
        /// Trimmed. `nil`: the service gave no id, so the key is removed and not sent.
        public let value: String?

        /// `nil` or an empty value: the service gave no id, for example Firebase's
        /// `Analytics.appInstanceID()` without consent to analytics.
        public init(key: Key, value: String?) {
            self.key = key
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.value = trimmed?.isEmpty == false ? trimmed : nil
        }

        public static func adjustDeviceId(_ value: String?) -> Self {
            .init(key: .adjustDeviceId, value: value)
        }

        public static func airbridgeDeviceId(_ value: String?) -> Self {
            .init(key: .airbridgeDeviceId, value: value)
        }

        public static func amplitudeUserId(_ value: String?) -> Self {
            .init(key: .amplitudeUserId, value: value)
        }

        public static func amplitudeDeviceId(_ value: String?) -> Self {
            .init(key: .amplitudeDeviceId, value: value)
        }

        public static func appmetricaDeviceId(_ value: String?) -> Self {
            .init(key: .appmetricaDeviceId, value: value)
        }

        public static func appmetricaProfileId(_ value: String?) -> Self {
            .init(key: .appmetricaProfileId, value: value)
        }

        /// `AppsFlyerLib.shared().getAppsFlyerUID()`.
        public static func appsflyerId(_ value: String?) -> Self {
            .init(key: .appsflyerId, value: value)
        }

        public static func branchId(_ value: String?) -> Self {
            .init(key: .branchId, value: value)
        }

        public static func facebookAnonymousId(_ value: String?) -> Self {
            .init(key: .facebookAnonymousId, value: value)
        }

        /// `Analytics.appInstanceID()`, after `FirebaseApp.configure()`: 32 hexadecimal characters.
        /// The server sends purchases to Firebase and Google Analytics only with it.
        public static func firebaseAppInstanceId(_ value: String?) -> Self {
            .init(key: .firebaseAppInstanceId, value: value)
        }

        public static func mixpanelUserId(_ value: String?) -> Self {
            .init(key: .mixpanelUserId, value: value)
        }

        public static func oneSignalSubscriptionId(_ value: String?) -> Self {
            .init(key: .oneSignalSubscriptionId, value: value)
        }

        public static func oneSignalPlayerId(_ value: String?) -> Self {
            .init(key: .oneSignalPlayerId, value: value)
        }

        public static func posthogDistinctUserId(_ value: String?) -> Self {
            .init(key: .posthogDistinctUserId, value: value)
        }

        public static func pushwooshHWID(_ value: String?) -> Self {
            .init(key: .pushwooshHWID, value: value)
        }

        public static func tenjinAnalyticsInstallationId(_ value: String?) -> Self {
            .init(key: .tenjinAnalyticsInstallationId, value: value)
        }
    }
}

extension Apti.IntegrationIdentifier {
    /// The custom attribute key the id goes under. Another service's key: `"my_sdk_id"`.
    public struct Key: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
        public let rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        public init(stringLiteral value: String) {
            self.init(rawValue: value)
        }

        public var description: String {
            rawValue
        }

        public static let adjustDeviceId = Key(rawValue: "adjust_device_id")
        public static let airbridgeDeviceId = Key(rawValue: "airbridge_device_id")
        public static let amplitudeUserId = Key(rawValue: "amplitude_user_id")
        public static let amplitudeDeviceId = Key(rawValue: "amplitude_device_id")
        public static let appmetricaDeviceId = Key(rawValue: "appmetrica_device_id")
        public static let appmetricaProfileId = Key(rawValue: "appmetrica_profile_id")
        public static let appsflyerId = Key(rawValue: "appsflyer_id")
        public static let branchId = Key(rawValue: "branch_id")
        public static let facebookAnonymousId = Key(rawValue: "facebook_anonymous_id")
        public static let firebaseAppInstanceId = Key(rawValue: "firebase_app_instance_id")
        public static let mixpanelUserId = Key(rawValue: "mixpanel_user_id")
        public static let oneSignalSubscriptionId = Key(rawValue: "one_signal_subscription_id")
        public static let oneSignalPlayerId = Key(rawValue: "one_signal_player_id")
        public static let posthogDistinctUserId = Key(rawValue: "posthog_distinct_user_id")
        public static let pushwooshHWID = Key(rawValue: "pushwoosh_hwid")
        public static let tenjinAnalyticsInstallationId = Key(rawValue: "tenjin_analytics_installation_id")
    }
}
