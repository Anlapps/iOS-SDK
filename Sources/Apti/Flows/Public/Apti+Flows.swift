import Foundation

extension Apti {
    /// What a placement shows this user now. The server decides; when it does not answer in time,
    /// the last decision, the published state on the device or the fallback file is used.
    ///
    /// `.none` is an answer: the app shows its own screen. The call throws when nothing is known,
    /// and the app shows its own screen then too.
    /// - Parameters:
    ///   - key: the placement's key in the apti console.
    ///   - loadTimeout: how long to wait; `nil` takes the app's setting in the console (3 seconds at first).
    public static func getPlacement(_ key: String, loadTimeout: TimeInterval? = nil) async throws(FlowError) -> Placement {
        guard let services = Activation.shared.services else { throw .notActivated }
        return try await services.placement(key, timeout: loadTimeout)
    }

    /// Loads placements in the background, with their files and products, so they open at once later.
    public static func preloadPlacements(_ keys: [String]) {
        guard let services = Activation.shared.services else {
            Activation.shared.currentLog().warning("preloadPlacements: call Apti.activate first")
            return
        }
        Task { await services.preload(keys) }
    }

    /// The products of a placement the App Store returned, in the placement's order.
    public static func getProducts(for placement: Placement, loadTimeout: TimeInterval? = nil) async throws(FlowError) -> [Product] {
        guard let services = Activation.shared.services else { throw .notActivated }
        let products = await services.products(placement.productIds, timeout: loadTimeout)
        return placement.productIds.compactMap { products[$0] }
    }

    /// Products by their App Store ids, in the same order; those the App Store does not know are
    /// left out. For a paywall that does not come from a placement.
    public static func getProducts(ids: [String], loadTimeout: TimeInterval? = nil) async throws(FlowError) -> [Product] {
        guard let services = Activation.shared.services else { throw .notActivated }
        let products = await services.products(ids, timeout: loadTimeout)
        return ids.compactMap { products[$0] }
    }

    /// The file with the published flows built into the app, for a first launch without a network.
    /// Take it from the apti console for every release. May be called before `activate`.
    public static func setFallback(fileURL: URL) {
        Activation.shared.setFallback(fileURL)
    }

    /// The app shows its own paywall for a `.customPaywall` placement: call each time it appears.
    /// Flows drawn by `AptiUI` send their events themselves.
    public static func logShowPaywall(_ placement: Placement) {
        guard case .customPaywall = placement.content else {
            Activation.shared.currentLog().warning("logShowPaywall: the placement has no custom paywall; nothing was sent")
            return
        }
        Activation.shared.services?.paywallShown(placement.context)
    }

    /// Buys a product and sends the purchase's events. On success the purchase is reported and its
    /// access is open by the time the call returns, unless neither the device nor the server could
    /// tell what the product gives; it opens later then, and the delegate hears of it.
    /// - Parameters:
    ///   - placement: where the user saw the product: ties the purchase to the last `logShowPaywall` of
    ///     it, or to its decision when none was logged, as A/B tests need. Without it the purchase
    ///     counts for no paywall and no test.
    ///   - handler: the app's own way to buy; needed unless the configuration says the SDK buys.
    public static func makePurchase(
        _ product: Product, in placement: Placement? = nil, handler: (any PurchaseHandler)? = nil
    ) async -> PurchaseOutcome {
        guard let services = Activation.shared.services else { return .failed(FlowError.notActivated) }
        return await services.purchase(product, shownIn: placement, handler: handler)
    }

    /// Restores purchases through the App Store, which may ask the user to sign in: call it from a
    /// button only. For `PurchaseMode.sdk`; an app that buys itself restores itself and calls
    /// `reportRestore`.
    public static func restorePurchases() async -> RestoreOutcome {
        guard let services = Activation.shared.services else { return .failed(FlowError.notActivated) }
        return await services.restore(handler: nil)
    }

    /// The user's profile, asked from the server now. Without its answer, by what the device knows.
    /// Throws `.noAnswer` when that is not enough to tell what the user has: keep showing what the
    /// app showed before.
    public static func getProfile() async throws(FlowError) -> Profile {
        guard let services = Activation.shared.services else { throw .notActivated }
        return try await services.profile()
    }

    /// Told when the profile changes and when a purchase comes from outside the app. Held weakly.
    public static var delegate: (any AptiDelegate)? {
        get { Activation.shared.board.delegate }
        set { Activation.shared.board.delegate = newValue }
    }

    /// The user's access levels as they stand: by the server's word, and right after a purchase or
    /// without a network by what the device knows. Asks the server only when it has not answered
    /// since the launch. Throws as `getProfile` does.
    public static func getAccessLevels() async throws(FlowError) -> [AccessLevel] {
        guard let services = Activation.shared.services else { throw .notActivated }
        return try await services.levels()
    }

    /// Whether the access level is active.
    public static func hasAccess(to level: String) async throws(FlowError) -> Bool {
        try await getAccessLevels().contains { $0.id == level && $0.isActive }
    }

    /// What `AptiUI` shows flows with.
    package static var flowServices: FlowServices? {
        Activation.shared.services
    }
}
