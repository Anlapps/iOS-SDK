import Foundation
import StoreKit

/// Analytics next to Adapty: registers this install's profile with the apti
/// server, keeps its fields current and reports the purchases Adapty makes.
///
/// It never buys, never finishes a transaction, never listens to
/// `Transaction.updates` and never calls `AppStore.sync()`. Every call returns
/// at once; the work runs in the background, survives relaunches and is retried.
public enum Apti {
    /// Sent as `X-Apti-Sdk-Version`. 0.x: this build renders no flows.
    public static let sdkVersion = "0.2.0"

    /// Call first at launch, before `Adapty.activate`. Reads or makes the
    /// profile id, then registers the profile and reports the purchase snapshot
    /// in the background. Later calls are ignored.
    public static func activate(with configuration: Configuration) {
        Activation.shared.activate(configuration)
    }

    /// This install's profile id, for Adapty's `customerUserId`. `nil` before
    /// `activate`, or while the Keychain is locked after a reboot — then activate
    /// Adapty without it.
    public static var profileId: String? {
        Activation.shared.profileId
    }

    /// The profile id as Adapty's `appAccountToken`, so Apple's notifications name the profile.
    public static var appAccountToken: UUID? {
        Activation.shared.appAccountToken
    }

    /// Changes the fields only the app knows: `customerUserId` and custom attributes.
    public static func updateProfile(_ parameters: ProfileParameters) {
        Activation.shared.enqueue { await $0.updateProfile(parameters) }
    }

    /// Sends what an attribution SDK reported. Unchanged content is not sent again.
    public static func updateAttribution(_ attribution: Attribution) {
        Activation.shared.enqueue { await $0.updateAttribution(attribution) }
    }

    /// From AppsFlyer's `onConversionDataSuccess`; safe to call on every launch.
    public static func updateAttribution(appsFlyerConversionData data: [AnyHashable: Any]) {
        updateAttribution(Attribution(appsFlyerConversionData: data))
    }

    /// After a successful Adapty purchase: `AdaptyPurchaseResult.signedTransaction`.
    /// Unverified and Xcode transactions are not reported.
    public static func reportPurchase(_ signed: VerificationResult<Transaction>) {
        guard let item = StoreKitItem.reportItem(from: signed) else {
            Activation.shared.currentLog().warning("reportPurchase: an unverified or Xcode transaction is not reported")
            return
        }
        Activation.shared.enqueue { await $0.reportPurchase(item) }
    }

    /// After a successful Adapty purchase when only `jwsTransaction` is at hand.
    public static func reportPurchase(jws: String) {
        guard let item = JWSPayload.reportItem(fromJWS: jws) else {
            Activation.shared.currentLog().warning("reportPurchase: the JWS is unreadable or from Xcode; not reported")
            return
        }
        Activation.shared.enqueue { await $0.reportPurchase(item) }
    }

    /// After a successful `Adapty.restorePurchases()`: reports every chain StoreKit knows.
    public static func reportRestore() {
        Activation.shared.enqueue { await $0.reportRestore() }
    }
}
