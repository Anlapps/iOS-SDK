import Foundation
import os
import StoreKit
@testable import Apti

/// Sells what the test says.
final class FakeStore: PurchasingStore, Sendable {
    let outcome: @Sendable () async -> Apti.PurchaseOutcome
    let syncError: (any Error)?
    let tokens = OSAllocatedUnfairLock<[UUID?]>(initialState: [])
    let finished = OSAllocatedUnfairLock<[UInt64]>(initialState: [])
    let listeners = OSAllocatedUnfairLock(initialState: 0)

    init(syncError: (any Error)? = nil, _ outcome: @escaping @Sendable () async -> Apti.PurchaseOutcome = { .cancelled }) {
        self.outcome = outcome
        self.syncError = syncError
    }

    func purchase(_ product: Apti.Product, appAccountToken: UUID?) async -> Apti.PurchaseOutcome {
        tokens.withLock { $0.append(appAccountToken) }
        return await outcome()
    }

    func sync() async throws {
        if let syncError { throw syncError }
    }

    func finish(_ transaction: Transaction) async {
        finished.withLock { $0.append(transaction.id) }
    }

    func updates() -> AsyncStream<VerificationResult<Transaction>> {
        listeners.withLock { $0 += 1 }
        return AsyncStream { _ in }
    }

    func promotions() -> AsyncStream<Promotion> { AsyncStream { $0.finish() } }
}

final class FakeOwned: OwnedProductsSource, Sendable {
    let owned: OSAllocatedUnfairLock<[OwnedProduct]>
    let revoked: OSAllocatedUnfairLock<Set<String>>

    init(_ owned: [OwnedProduct] = []) {
        self.owned = OSAllocatedUnfairLock(initialState: owned)
        revoked = OSAllocatedUnfairLock(initialState: [])
    }

    func current() async -> [OwnedProduct] { owned.withLock { $0 } }
    func isRevoked(_ purchase: OwnedProduct) async -> Bool {
        revoked.withLock { $0.contains(purchase.transactionId) }
    }
}

struct FakeProducts: ProductSource {
    var returned: [String: ProductFacts] = [:]

    func products(_ ids: [String]) async -> [String: Apti.Product] {
        Dictionary(uniqueKeysWithValues: ids.compactMap { id in returned[id].map { (id, Apti.Product(id: id, facts: $0)) } })
    }

    func promoted(_ product: StoreKit.Product, offer: StoreKit.Product.SubscriptionOffer?) async -> Apti.Product {
        Apti.Product(id: product.id, displayName: product.displayName, price: product.price, displayPrice: product.displayPrice, currencyCode: "USD")
    }
}

/// Buys as the test says, and holds the purchase until told when `isHeld`.
actor FakeHandler: Apti.PurchaseHandler {
    var outcomes: [Apti.PurchaseOutcome]
    var restoreOutcome: Apti.RestoreOutcome
    var bought: [String] = []
    var isHeld: Bool
    var held: [CheckedContinuation<Void, Never>] = []

    init(_ outcomes: [Apti.PurchaseOutcome] = [], restore: Apti.RestoreOutcome = .nothingToRestore, isHeld: Bool = false) {
        self.outcomes = outcomes
        restoreOutcome = restore
        self.isHeld = isHeld
    }

    func purchase(_ product: Apti.Product) async -> Apti.PurchaseOutcome {
        bought.append(product.id)
        if isHeld { await withCheckedContinuation { held.append($0) } }
        return outcomes.isEmpty ? .cancelled : outcomes.removeFirst()
    }

    func restore() async -> Apti.RestoreOutcome { restoreOutcome }

    func release() {
        isHeld = false
        held.forEach { $0.resume() }
        held = []
    }
}

struct TestError: LocalizedError {
    var errorDescription: String? { "The card was declined." }
}

@MainActor
final class SessionRecorder: FlowSessionDelegate {
    var notices: [FlowNotice] = []
    var opened: [URL] = []
    var endings: [FlowEnding] = []
    var sent: [(name: String, screen: String?, properties: [String: Apti.AttributeValue])] = []
    var changes = 0

    var names: [String] { sent.map(\.name) }

    func properties(of name: String) -> [String: Apti.AttributeValue]? {
        sent.last { $0.name == name }?.properties
    }

    func sessionDidChange(_ session: FlowSession) { changes += 1 }
    func session(_ session: FlowSession, show notice: FlowNotice) { notices.append(notice) }
    func session(_ session: FlowSession, open url: URL) { opened.append(url) }
    func session(_ session: FlowSession, didEnd ending: FlowEnding) { endings.append(ending) }
    func session(_ session: FlowSession, didStartPurchase product: Apti.Product) {}
    func session(_ session: FlowSession, didFinishPurchase product: Apti.Product, outcome: Apti.PurchaseOutcome) {}
    func session(_ session: FlowSession, didFinishRestore outcome: Apti.RestoreOutcome) {}
    func session(_ session: FlowSession, didSend name: String, screen: String?, properties: [String: Apti.AttributeValue]) {
        sent.append((name, screen, properties))
    }
}

/// The services with everything outside replaced.
struct ServicesBench {
    let folder = TemporaryFolder()
    let transport: RoutedTransport
    let clock: TestClock
    let services: FlowServices
    let engine: Engine
    let engineTransport = FakeTransport()
    let board = ProfileBoard()

    init(
        mode: Apti.PurchaseMode = .app, transport: RoutedTransport = RoutedTransport(), store: FakeStore = FakeStore(),
        owned: FakeOwned = FakeOwned(), products: FakeProducts = FakeProducts(), productAccess: [String: String]? = nil,
        history: FakeHistory = FakeHistory(), clock: TestClock = TestClock(), log: Log = Log(level: .none)
    ) {
        self.transport = transport
        self.clock = clock
        let engine = makeEngine(transport: engineTransport, history: history, clock: clock, log: log)
        self.engine = engine
        let files = FlowFiles(directory: folder.url)
        let context = LoaderEnvironment(
            profileId: testProfileId, apiKey: "pub_t_0", environment: { .sandbox },
            awaitRegistration: { true }, registerAgain: { true }
        )
        let now: @Sendable () -> Date = { clock.now }
        services = FlowServices(
            engine: engine, mode: mode,
            loader: PlacementLoader(transport: transport, cdn: FakeCDN(), files: files, context: context, now: now, log: log),
            events: EventQueue(
                transport: transport, journal: EventJournal(directory: folder.url),
                origin: { .test }, now: now, log: log,
                settings: EventQueue.Settings(gatherTime: 0.01, retryInterval: 0.05)
            ),
            access: AccessKeeper(
                transport: transport, files: files, context: context, owned: owned,
                productAccess: { productAccess }, announce: { [board] in board.post($0) }, now: now, log: log,
                recheckDelays: [0.02, 0.02]
            ),
            board: board, products: products, store: store, owned: owned, appAccountToken: UUID(uuidString: testProfileId),
            now: now, makeUUID: { UUID() }, log: log
        )
    }
}

extension QueuedEvent.Origin {
    static let test = QueuedEvent.Origin(
        profileId: testProfileId, environment: .sandbox,
        sender: TransportRequest.Sender(sdkVersion: "0.3.0", appVersion: "1.2")
    )
}

/// Waits for something that happens in the background, for a second at most.
@MainActor
func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<100 {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
}
