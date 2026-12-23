import Foundation

extension Apti {
    /// What a placement shows this user: a flow the SDK draws, a paywall the app draws, or nothing
    /// of ours, when the app shows its own screen.
    public struct Placement: Sendable {
        public enum Content: Sendable {
            /// Shown with `AptiUI`.
            case flow(Flow)
            /// Drawn by the app from the products and the remote config; `Apti.logShowPaywall` tells it is shown.
            case customPaywall(CustomPaywall)
            /// The app's own screen. This is an answer, not an error.
            case none(NoneReason)
        }

        /// The key the app asked for.
        public let key: String
        public let content: Content
        /// The placement's remote config as JSON, whatever the placement shows; `nil` when it has none.
        public let remoteConfigData: Data?
        package let context: PlacementContext

        /// The remote config as a dictionary; empty when the placement has none.
        public var remoteConfig: [String: Any] {
            remoteConfigData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }

        /// The remote config as the app's own type.
        public func remoteConfig<Value: Decodable>(as type: Value.Type) throws -> Value {
            try JSONDecoder().decode(type, from: remoteConfigData ?? Data("{}".utf8))
        }

        /// The audience's rule the server decided by, as the console names it.
        public var ruleId: String? { context.name("rule_id") }

        /// The variant of the rule this user got, as the console names it: for an A/B test in the
        /// app's own analytics.
        public var variantId: String? { context.name("variant_id") }

        /// The store products the placement names, each once.
        public var productIds: [String] {
            switch content {
            case .flow(let flow): return flow.productIds
            case .customPaywall(let paywall): return paywall.productIds
            case .none: return []
            }
        }
    }

    /// Screens made in the apti console: an onboarding, a quiz or a paywall.
    public struct Flow: Sendable {
        package let bundle: FlowBundle
        /// The files of the flow's own fonts, by hash.
        package let fonts: [String: URL]

        package init(bundle: FlowBundle, fonts: [String: URL] = [:]) {
            self.bundle = bundle
            self.fonts = fonts
        }

        /// The store products the flow names, each once.
        public var productIds: [String] { bundle.flow.productIds }
        /// The languages the flow has texts in.
        public var locales: [String] { bundle.flow.locales }
    }

    /// The app's own paywall: the products to sell on it, in this order. How it looks is up to
    /// the app and `Placement.remoteConfig`.
    public struct CustomPaywall: Sendable {
        public let productIds: [String]
    }

    /// Why a placement shows nothing of ours.
    public enum NoneReason: String, Sendable {
        /// Nothing is published for the placement, or flows are switched off.
        case missing
        /// The placement is switched off.
        case disabled
        /// No rule is for this user.
        case noAudience = "no_audience"
        /// What is published needs a newer SDK.
        case unsupported
    }

    /// Why a placement could not be loaded or shown.
    public enum FlowError: Error, Sendable, Equatable {
        /// `Apti.activate` was not called, or the Keychain is still locked after a reboot.
        case notActivated
        /// The key is not `a-z`, `0-9` and `_`, 1 to 64 characters.
        case invalidPlacement
        /// No answer in time and nothing on the device: the app shows its own screen.
        case unavailable
        /// The placement has no flow to draw.
        case noFlow
        /// The App Store did not return the product.
        case unavailableProduct
        /// The app buys (`PurchaseMode.app`), and no `PurchaseHandler` was given for this purchase.
        case noPurchaseHandler
        /// The server did not answer, and the device does not know either. At a sign-in or sign-out,
        /// also StoreKit not saying what the device bought: nothing changed.
        case noAnswer
        /// The app's user id is not 1 to 256 characters.
        case invalidUserId
        /// The Keychain did not take the new profile's id; the user stays as they were.
        case notSaved
    }
}

extension Apti.FlowError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notActivated: return "The apti SDK is not activated."
        case .invalidPlacement: return "The placement key is not valid."
        case .unavailable: return "The placement could not be loaded, and the device has nothing stored for it."
        case .noFlow: return "The placement has no flow to show."
        case .unavailableProduct: return "The App Store did not return this product."
        case .noPurchaseHandler: return "The app makes the purchases, and gave the SDK no way to."
        case .noAnswer: return "The server did not answer. Check the connection and try again."
        case .invalidUserId: return "The user id is not 1 to 256 characters."
        case .notSaved: return "The profile could not be saved on the device."
        }
    }
}

/// What every event about a placement carries.
package struct PlacementContext: Sendable {
    let placement: String
    let flowVersion: String?
    /// The server's `event_properties` and `decision_source`.
    let properties: [String: Apti.AttributeValue]
    let waitMilliseconds: Int

    func name(_ key: String) -> String? {
        if case .string(let name)? = properties[key] { name } else { nil }
    }
}

extension Apti.Placement {
    init(_ loaded: LoadedPlacement) {
        var version: String?
        switch loaded.content {
        case .flow(let bundle, let flowVersion, let fonts):
            content = .flow(Apti.Flow(bundle: bundle, fonts: fonts))
            version = flowVersion
        case .customPaywall(let products, _):
            content = .customPaywall(Apti.CustomPaywall(productIds: products))
        case .nothing(let reason):
            content = .none(Apti.NoneReason(rawValue: reason) ?? .unsupported)
        }
        key = loaded.key
        remoteConfigData = loaded.remoteConfig.flatMap { $0 == .null ? nil : try? JSONEncoder().encode($0) }
        var properties = loaded.eventProperties
        properties["decision_source"] = .string(loaded.source.rawValue)
        context = PlacementContext(
            placement: loaded.key, flowVersion: version, properties: properties,
            waitMilliseconds: loaded.waitMilliseconds
        )
    }
}
