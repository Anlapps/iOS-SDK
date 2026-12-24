import Foundation
import os
import StoreKit

/// Everything flows and paywalls run on, next to the engine: the loader, the events, the access
/// levels and the purchases. One per process, made with the engine.
package final class FlowServices: Sendable {
    let engine: Engine
    let mode: Apti.PurchaseMode
    let loader: PlacementLoader
    let events: EventQueue
    let access: AccessKeeper
    /// Where the app's delegate hears of the profile and of purchases it did not make.
    let board: ProfileBoard
    let products: ProductSource
    let store: PurchasingStore
    let owned: OwnedProductsSource
    let appAccountToken: UUID?
    let now: @Sendable () -> Date
    let makeUUID: @Sendable () -> UUID
    let log: Log
    /// The last show of each placement's own paywall, so a purchase on it can be tied to it.
    let shownPaywalls = OSAllocatedUnfairLock<[String: Presentation]>(initialState: [:])
    let running = OSAllocatedUnfairLock(initialState: Running())

    init(
        engine: Engine, mode: Apti.PurchaseMode, loader: PlacementLoader, events: EventQueue, access: AccessKeeper,
        board: ProfileBoard, products: ProductSource, store: PurchasingStore, owned: OwnedProductsSource, appAccountToken: UUID?,
        now: @escaping @Sendable () -> Date, makeUUID: @escaping @Sendable () -> UUID, log: Log
    ) {
        self.engine = engine
        self.mode = mode
        self.loader = loader
        self.events = events
        self.access = access
        self.board = board
        self.products = products
        self.store = store
        self.owned = owned
        self.appAccountToken = appAccountToken
        self.now = now
        self.makeUUID = makeUUID
        self.log = log
    }

    /// Before the engine starts: what it learns reaches the stored decisions and the access levels.
    func connect() async {
        await engine.setAnswerHandlers(
            profile: { [loader, access] answer, change in
                await loader.endFreshness(after: change)
                if let answer { await access.take(view: answer) }
            },
            transactions: { [access] answer, refused in await access.take(answer: answer, refused: refused) }
        )
    }

    /// The launch: what was left on disk is sent, and the published state is read again.
    func start() async {
        await loader.start()
        await events.flush()
        if mode == .sdk { listenToTheStore() }
        await catchUp()
    }

    func applicationWillEnterForeground() async {
        await events.flush()
        await catchUp()
    }

    /// The device goes over to another profile, which `successor` serves. What is still under way
    /// here, such as a purchase on a flow that stays on screen, ends there.
    func stop(successor: FlowServices) async {
        let tasks = running.withLock { running in
            running.successor = successor
            defer { running.tasks = [] }
            return running.tasks
        }
        tasks.forEach { $0.cancel() }
        await loader.stop()
        await access.stop()
    }

    /// The services of the profile the device has now.
    var current: FlowServices {
        running.withLock { $0.successor }?.current ?? self
    }

    func placement(_ key: String, timeout: TimeInterval?) async throws(Apti.FlowError) -> Apti.Placement {
        guard Self.isValidKey(key) else {
            log.warning(LogLine.invalidPlacement(key))
            throw .invalidPlacement
        }
        guard let loaded = await load(key, timeout: timeout) else { throw .unavailable }
        return loaded
    }

    /// The products StoreKit returned, by id: a wait of its own, as long as the placement's.
    package func products(_ ids: [String], timeout: TimeInterval?) async -> [String: Apti.Product] {
        guard !ids.isEmpty else { return [:] }
        var wait = timeout
        if wait == nil { wait = await loader.fetchTimeout() }
        let source = products
        let found = await firstResult(within: wait ?? FlowManifest.defaultFetchTimeout) { await source.products(ids) } ?? [:]
        noteMissing(ids, found)
        return found
    }

    /// The products StoreKit had not returned, asked for again while a flow is shown. Those still
    /// missing were already warned of.
    package func productsAgain(_ ids: [String]) async -> [String: Apti.Product] {
        guard !ids.isEmpty else { return [:] }
        let wait = await loader.fetchTimeout()
        let source = products
        let found = await firstResult(within: wait) { await source.products(ids) } ?? [:]
        if !found.isEmpty { log.debug(LogLine.productsCame(found.count, of: ids.count)) }
        return found
    }

    func preload(_ keys: [String]) async {
        if !keys.isEmpty { log.debug("Preloading " + keys.joined(separator: ", ")) }
        for key in keys where !Self.isValidKey(key) {
            log.warning(LogLine.invalidPlacement(key))
        }
        await withTaskGroup(of: Void.self) { group in
            for key in keys where Self.isValidKey(key) {
                group.addTask {
                    guard let placement = await self.load(key, timeout: nil) else { return }
                    let ids = placement.productIds
                    self.noteMissing(ids, await self.products.products(ids))
                }
            }
        }
    }

    /// Where a file of a flow is, downloaded if need be.
    package func file(_ hash: String, of flow: Apti.Flow) async -> URL? {
        await loader.file(hash, of: flow.bundle)
    }

    /// The app shows its own paywall for a placement.
    func paywallShown(_ context: PlacementContext) {
        let presentation = Presentation(id: makeUUID(), context: context)
        shownPaywalls.withLock { $0[context.placement] = presentation }
        track("paywall_shown", presentation, properties: ["decision_wait_ms": .int(context.waitMilliseconds)])
    }

    func track(
        _ name: String, _ presentation: Presentation?, screen: String? = nil,
        properties: [String: Apti.AttributeValue], at date: Date? = nil
    ) {
        track(name, presentation?.context, presentationId: presentation?.id, screen: screen, properties: properties, at: date)
    }

    /// An event about a placement's decision; `presentationId` names the show it happened in, when known.
    func track(
        _ name: String, _ context: PlacementContext?, presentationId: UUID?, screen: String? = nil,
        properties: [String: Apti.AttributeValue], at date: Date? = nil
    ) {
        var all = context?.properties ?? [:]
        all["presentation_id"] = presentationId.map { .string($0.uuidString.lowercased()) }
        all.merge(properties) { _, own in own }
        let event = SDKEvent(
            id: makeUUID(), occurredAt: date ?? now(), name: name, placement: context?.placement,
            flowVersion: context?.flowVersion, screen: screen, properties: all
        )
        log.debug(LogLine.eventQueued(event))
        events.send(event)
    }
}

extension Apti.PurchaseOutcome {
    /// The event that tells how the purchase went.
    func event(product: String) -> (name: String, properties: [String: Apti.AttributeValue]) {
        var properties: [String: Apti.AttributeValue] = ["product_id": .string(product)]
        switch self {
        case .purchased(let signed):
            var transactionId: UInt64?
            if case .verified(let transaction)? = signed { transactionId = transaction.id }
            return Self.completed(product: product, transactionId: transactionId)
        case .cancelled:
            properties["reason"] = .string("cancelled")
        case .pending:
            properties["reason"] = .string("pending")
        case .failed:
            properties["reason"] = .string("failed")
        }
        return ("purchase_failed", properties)
    }

    /// A purchase that went through. The transaction id is a string: the server ties a number to
    /// no paywall and no A/B test.
    static func completed(product: String, transactionId: UInt64?) -> (name: String, properties: [String: Apti.AttributeValue]) {
        var properties: [String: Apti.AttributeValue] = ["product_id": .string(product)]
        properties["transaction_id"] = transactionId.map { .string(String($0)) }
        return ("purchase_completed", properties)
    }
}

extension FlowServices {
    struct Running {
        /// Listening to the App Store.
        var tasks: [Task<Void, Never>] = []
        var catchingUp: Task<Bool, Never>?
        var successor: FlowServices?
    }
}

/// One show of a flow or of the app's own paywall.
struct Presentation: Sendable {
    let id: UUID
    let context: PlacementContext
}

// MARK: - The profile

extension FlowServices {
    /// The profile by the server's word, asked for now unless it has just answered. Without its
    /// answer in time, by what the device knows; an error when it knows nothing or cannot be sure.
    func profile() async throws(Apti.FlowError) -> Apti.Profile {
        var isKnown = await access.hasFreshLevels
        if isKnown { isKnown = await access.isCertain() }
        if !isKnown {
            let wait = await loader.fetchTimeout()
            _ = await firstResult(within: wait) { await self.catchUp() }
        }
        guard await access.isCertain() else { throw .noAnswer }
        return await access.profile()
    }

    /// The levels as they stand; the first time in a launch, once the server had a moment to answer.
    func levels() async throws(Apti.FlowError) -> [Apti.AccessLevel] {
        if await access.isAnswered, await access.isCertain() { return await access.levels() }
        return try await profile().accessLevels.values.sorted { $0.id < $1.id }
    }

    /// Brings the server and the device to one picture: what the user bought and the server has
    /// not seen reaches it first, then its word is asked for. `false` when it did not answer.
    @discardableResult
    func catchUp() async -> Bool {
        let task = running.withLock { running in
            if let task = running.catchingUp { return task }
            let task = Task { () -> Bool in
                let isAnswered = await self.askAfterReports()
                self.running.withLock { $0.catchingUp = nil }
                return isAnswered
            }
            running.catchingUp = task
            return task
        }
        return await task.value
    }

    /// The user signed in or out, and the profile stayed: what they see may have changed.
    func userChanged() async {
        await loader.endFreshness()
        await access.forgetFreshAnswers()
        await catchUp()
    }
}

// MARK: - Purchases

extension FlowServices {
    /// Buys with the app's handler or, when the SDK buys, with StoreKit; then unlocks and reports.
    /// Sends no events: whoever shows the paywall knows what they are about.
    func purchase(_ product: Apti.Product, handler: (any Apti.PurchaseHandler)?) async -> Apti.PurchaseOutcome {
        let outcome = await buy(product, handler: handler)
        log.info(LogLine.purchase(of: product.id, outcome))
        return outcome
    }

    /// Whether the user gets access from what they bought before.
    func restore(handler: (any Apti.PurchaseHandler)?) async -> Apti.RestoreOutcome {
        let outcome = await takeBack(handler: handler)
        log.info(LogLine.restore(outcome))
        return outcome
    }

    /// A purchase on the app's own paywall, with its events. They name the paywall's last logged
    /// show; without one, as after a sign-in, the placement's decision, so an A/B test still ties
    /// the purchase to its variant.
    func purchase(
        _ product: Apti.Product, shownIn placement: Apti.Placement?, handler: (any Apti.PurchaseHandler)?
    ) async -> Apti.PurchaseOutcome {
        let shown = placement.flatMap { placement in shownPaywalls.withLock { $0[placement.key] } }
        let context = shown?.context ?? placement?.context
        track("purchase_started", context, presentationId: shown?.id, properties: ["product_id": .string(product.id)])
        let outcome = await purchase(product, handler: handler)
        let ending = outcome.event(product: product.id)
        track(ending.name, context, presentationId: shown?.id, properties: ending.properties)
        return outcome
    }
}

extension FlowServices {
    /// How long a purchase or a restore waits for the server's word when the device cannot tell
    /// what the products give.
    static let serverWait: TimeInterval = 5

    static func isValidKey(_ key: String) -> Bool {
        (1...64).contains(key.utf8.count) && key.utf8.allSatisfy {
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                || $0 == UInt8(ascii: "_")
        }
    }
}

private extension FlowServices {
    /// The placement with its line in the log; `nil` when nothing can be shown.
    func load(_ key: String, timeout: TimeInterval?) async -> Apti.Placement? {
        guard let loaded = await loader.load(key, timeout: timeout) else {
            log.warning(LogLine.placementUnavailable(key))
            return nil
        }
        let placement = Apti.Placement(loaded)
        log.info(LogLine.placement(placement, loaded))
        return placement
    }

    /// Products a placement or the app asked for that the App Store did not return.
    func noteMissing(_ ids: [String], _ found: [String: Apti.Product]) {
        let missing = ids.filter { found[$0] == nil }
        guard !missing.isEmpty else { return }
        log.warning(LogLine.missingProducts(missing, of: ids.count))
    }

    /// The purchase itself, with the app's handler or StoreKit; then unlocks and reports.
    func buy(_ product: Apti.Product, handler: (any Apti.PurchaseHandler)?) async -> Apti.PurchaseOutcome {
        let outcome: Apti.PurchaseOutcome
        if let handler {
            outcome = await handler.purchase(product)
        } else if mode == .sdk {
            outcome = await store.purchase(product, appAccountToken: current.appAccountToken)
        } else {
            log.error("A purchase needs a PurchaseHandler: the configuration says the app buys")
            return .failed(Apti.FlowError.noPurchaseHandler)
        }
        if case .purchased(let signed?) = outcome, case .verified(let transaction) = signed {
            await current.accept(signed, transaction, isOwn: handler == nil)
        }
        return outcome
    }

    /// The restore itself, with the app's handler or StoreKit.
    func takeBack(handler: (any Apti.PurchaseHandler)?) async -> Apti.RestoreOutcome {
        if let handler {
            let outcome = await handler.restore()
            if case .restored = outcome { await current.engine.reportRestore() }
            return outcome
        }
        guard mode == .sdk else {
            log.error("A restore needs a PurchaseHandler: the configuration says the app buys")
            return .failed(Apti.FlowError.noPurchaseHandler)
        }
        do {
            try await store.sync()
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            // Offline: what the device knows is enough for a user who has their purchases on it.
            guard await !owned.current().isEmpty else { return .failed(error) }
            log.info("The App Store did not answer a restore; the purchases on the device are taken")
        }
        return await current.takeRestored()
    }

    func askAfterReports() async -> Bool {
        // The first word about a new profile is "nothing": the launch's snapshot goes before it.
        guard await engine.awaitRegistration() else {
            await access.adoptUnseen()
            await access.refresh()
            return false
        }
        if !(await access.unexplained().isEmpty) {
            await loader.settleManifest()
            await access.adoptUnseen()
        }
        let waiting = await access.unexplained().map(\.transactionId)
        if !waiting.isEmpty {
            guard await engine.awaitReports(of: Set(waiting)) else {
                await access.refresh()
                return false
            }
            await access.settle()
        }
        guard await access.refresh() else { return false }
        await access.trustServer()
        return true
    }

    /// The server's levels, asked for once it has answered about these transactions.
    func serverWord(on ids: Set<String>) async -> Bool {
        let (engine, access) = (engine, access)
        return await firstResult(within: Self.serverWait) {
            guard await engine.awaitReports(of: ids) else { return false }
            await access.settle()
            return await access.refresh()
        } ?? false
    }

    /// A purchase just made: opens its access, reports it and, when the SDK made it, finishes it.
    func accept(_ signed: VerificationResult<Transaction>, _ transaction: Transaction, isOwn: Bool) async {
        let isGranted = await access.grant(OwnedProduct(transaction))
        let item = StoreKitItem.reportItem(from: signed)
        var isKept = true
        if let item { isKept = await engine.reportPurchase(item) }
        // Finished only once the report is on disk: an unfinished one comes again at the next launch.
        guard isOwn, isKept else { return }
        await store.finish(transaction)
        // The device does not know what the product gives: the paywall ends with the server's word.
        guard !isGranted, item != nil, transaction.productType != .consumable else { return }
        _ = await serverWord(on: [String(transaction.id)])
    }

    func takeRestored() async -> Apti.RestoreOutcome {
        let purchases = await owned.current()
        guard !purchases.isEmpty else { return .nothingToRestore }
        var isGranted = false
        for purchase in purchases where await access.grant(purchase) {
            isGranted = true
        }
        let reported = await engine.reportRestore()
        if isGranted { return .restored }

        // The device does not know what these products give: the server says.
        guard await serverWord(on: reported) else { return .failed(Apti.FlowError.noAnswer) }
        return await access.levels().contains(where: \.isActive) ? .restored : .nothingToRestore
    }

    /// Purchases that end outside a purchase call, and those begun on the App Store. Only when the
    /// SDK is the one who buys.
    func listenToTheStore() {
        let (updates, promotions) = (store.updates(), store.promotions())
        let tasks = [
            Task { [weak self] in
                for await signed in updates { await self?.take(signed) }
            },
            Task { [weak self] in
                for await promotion in promotions { await self?.take(promotion) }
            }
        ]
        running.withLock { $0.tasks += tasks }
    }

    func take(_ signed: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = signed else {
            log.warning("StoreKit gave a transaction it could not verify; it opens nothing")
            return
        }
        // A renewal of what an earlier user of this device bought is theirs: Apple tells the server.
        if await engine.othersChains.contains(String(transaction.originalID)) {
            await store.finish(transaction)
            return
        }
        let purchase = OwnedProduct(transaction)
        if transaction.revocationDate != nil {
            await access.revoke(purchase)
        } else if !transaction.isUpgraded {
            await access.grant(purchase)
        }
        var isKept = true
        if let item = StoreKitItem.reportItem(from: signed) { isKept = await engine.reportUnfinished(item) }
        guard isKept else { return }
        let board = board
        await MainActor.run { board.delegate?.didReceiveTransaction(signed) }
        await store.finish(transaction)
    }

    func take(_ promotion: Promotion) async {
        let product = await products.promoted(promotion.product, offer: promotion.offer)
        let board = board
        let isTaken = await MainActor.run {
            guard let delegate = board.delegate else { return false }
            delegate.didReceivePromotedPurchase(product)
            return true
        }
        if !isTaken { _ = await purchase(product, shownIn: nil, handler: nil) }
    }
}
