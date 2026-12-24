import Foundation
import StoreKit

/// Registers this install's profile with the apti server, reports purchases, and shows the flows
/// and paywalls made in the apti console: which one a placement shows, its products, purchases,
/// access levels and events. The screens themselves are drawn by the `AptiUI` module.
///
/// With `Configuration.with(purchaseMode: .sdk)` it is all an app needs to sell: it buys, restores,
/// finishes transactions and says what the user has. By default the app buys, with its own code or
/// another purchase SDK: this one then never buys, never finishes a transaction, never listens to
/// `Transaction.updates` and never calls `AppStore.sync()`.
///
/// The calls without `async` return at once; their work runs in the background, survives
/// relaunches and is retried.
public enum Apti {
    /// Sent as `X-Apti-Sdk-Version`: the server gives a flow only to a build that can draw it.
    public static let sdkVersion = "0.3.0"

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

    /// The app's user signed in. Pass the same id every time; calling it again at each launch costs
    /// nothing. A user who has a profile already, from another device, gets that one:
    /// `Apti.profileId` changes, and what this device bought before the sign-in moves to them.
    ///
    /// For an app with its own accounts. Without them there is nothing to call.
    public static func identify(_ customerUserId: String) async throws(FlowError) {
        try await Activation.shared.identify(customerUserId)
    }

    /// The app's user signed out. The device goes on with a new profile without access: what the
    /// user bought stays theirs and comes back with the next `identify`, or to whoever restores it.
    ///
    /// Signs out a user `identify` signed in; with nobody signed in it changes nothing. `noAnswer`
    /// when StoreKit did not say what the device bought: the user stays signed in, try again.
    public static func logout() async throws(FlowError) {
        try await Activation.shared.logout()
    }

    /// Changes the fields only the app knows: `customerUserId` and custom attributes. The user id
    /// here is only a note on the profile; `identify` is what signs a user in.
    public static func updateProfile(_ parameters: ProfileParameters) {
        Activation.shared.enqueue { await $0.updateProfile(parameters) }
    }

    /// Ids other SDKs gave this install, under the keys of Adapty's `setIntegrationIdentifier`. They
    /// go in the profile's custom attributes; with Firebase's app instance id the server sends the
    /// install's purchases to Firebase and Google Analytics. Pass them at every launch, once each
    /// SDK is configured. They are kept between launches, sent with every launch's registration
    /// and again when one changes, and go over to the next profile after `identify` and `logout`.
    /// A `nil` id removes its key.
    public static func setIntegrationIdentifier(_ identifiers: IntegrationIdentifier...) {
        Activation.shared.enqueue { await $0.setIntegrationIdentifiers(identifiers) }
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
        if let services = Activation.shared.services, case .verified(let transaction) = signed {
            Task { await services.access.grant(OwnedProduct(transaction)) }
        }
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
