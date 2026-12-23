import Foundation
import os
import StoreKit

/// Told what happens to the user's profile and purchases outside the app's own calls. Set it as
/// `Apti.delegate`; every call comes on the main actor.
@MainActor
public protocol AptiDelegate: AnyObject, Sendable {
    /// The profile is known, or it changed: a purchase, a renewal, an end, a refund, a sign-in. The
    /// one place to open and close paid features from. A new delegate gets the known profile at once.
    func didLoadLatestProfile(_ profile: Apti.Profile)

    /// The user tapped a promoted purchase on the app's App Store page. Buys it at once unless you
    /// do something else, such as finishing the onboarding first and buying after it.
    /// Only for `PurchaseMode.sdk`.
    func didReceivePromotedPurchase(_ product: Apti.Product)

    /// A transaction that did not come from `makePurchase`: a renewal, a purchase approved later
    /// or made on another device, a refund. The SDK has reported it and opened its access; the app
    /// gives what only the app can give, such as coins. Only for `PurchaseMode.sdk`.
    func didReceiveTransaction(_ signed: VerificationResult<Transaction>)
}

extension AptiDelegate {
    public func didReceivePromotedPurchase(_ product: Apti.Product) {
        Task { await Apti.makePurchase(product) }
    }

    public func didReceiveTransaction(_ signed: VerificationResult<Transaction>) {}
}

/// Where the profile's news meet the app's delegate: in order, on the main actor, each once.
final class ProfileBoard: Sendable {
    struct State: Sendable {
        weak var delegate: (any AptiDelegate)?
        var latest: Apti.Profile?
        /// What the present delegate was told.
        var told: Apti.Profile?
    }

    let state = OSAllocatedUnfairLock(initialState: State())

    var delegate: (any AptiDelegate)? {
        get { state.withLock { $0.delegate } }
        set {
            state.withLock { state in
                state.delegate = newValue
                state.told = nil
            }
            tell()
        }
    }

    func post(_ profile: Apti.Profile) {
        state.withLock { $0.latest = profile }
        tell()
    }

    /// The profile is another one now: the old one's news are over.
    func clear() {
        state.withLock { $0.latest = nil }
    }
}

private extension ProfileBoard {
    /// Reads the latest profile when its turn on the main actor comes, so an older one never
    /// comes after a newer one.
    func tell() {
        Task { @MainActor in
            let news = self.state.withLock { state -> (any AptiDelegate, Apti.Profile)? in
                guard let delegate = state.delegate, let latest = state.latest, latest != state.told else { return nil }
                state.told = latest
                return (delegate, latest)
            }
            if let (delegate, profile) = news { delegate.didLoadLatestProfile(profile) }
        }
    }
}
