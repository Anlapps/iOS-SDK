import Foundation

/// What a session tells its view.
@MainActor
package protocol FlowSessionDelegate: AnyObject {
    /// The screen, the values or the running purchase changed.
    func sessionDidChange(_ session: FlowSession)
    func session(_ session: FlowSession, show notice: FlowNotice)
    func session(_ session: FlowSession, open url: URL)
    func session(_ session: FlowSession, didEnd ending: FlowEnding)
    func session(_ session: FlowSession, didStartPurchase product: Apti.Product)
    func session(_ session: FlowSession, didFinishPurchase product: Apti.Product, outcome: Apti.PurchaseOutcome)
    func session(_ session: FlowSession, didFinishRestore outcome: Apti.RestoreOutcome)
    func session(_ session: FlowSession, didSend name: String, screen: String?, properties: [String: Apti.AttributeValue])
}

/// What the user is told over the flow.
package enum FlowNotice {
    case purchasePending
    case nothingToRestore
    case failed(message: String, retry: @MainActor () -> Void)
}

/// One show of a flow: plays its document, sends its events, and buys and restores for it.
/// Everything but the drawing.
@MainActor
package final class FlowSession {
    package enum Work: Sendable, Equatable {
        case purchase
        case restore
    }

    package struct Running: Sendable, Equatable {
        /// The tapped element: it shows the progress.
        package let element: String
        package let work: Work
    }

    package let flow: Apti.Flow
    package let texts: FlowTexts
    package internal(set) var products: [String: Apti.Product]
    package weak var delegate: (any FlowSessionDelegate)?
    package internal(set) var runner: FlowRunner
    /// The purchase or restore in progress: other taps and the closing gestures do nothing.
    package internal(set) var running: Running?
    let services: FlowServices
    let presentation: Presentation
    let handler: (any Apti.PurchaseHandler)?
    package internal(set) var hasStarted = false
    var lastEventAt = Date.distantPast

    /// - Parameter products: what the store returned of the flow's products.
    package init(
        placement: Apti.Placement, flow: Apti.Flow, products: [String: Apti.Product], locale: String,
        handler: (any Apti.PurchaseHandler)?, services: FlowServices
    ) {
        self.flow = flow
        self.products = products
        self.handler = handler
        self.services = services
        texts = FlowTexts(flow: flow.bundle.flow, locale: locale)
        runner = FlowRunner(flow: flow.bundle.flow, products: products.mapValues(\.facts))
        presentation = Presentation(id: services.makeUUID(), context: placement.context)
    }

    package var isEnded: Bool { runner.state.ended != nil }

    /// The flow's products the store has not returned.
    package var missingProducts: [String] { flow.productIds.filter { products[$0] == nil } }
    package var scope: FlowScope { runner.scope(locale: texts.shownLocale) }

    /// Whether the system's closing gestures work now.
    package var allowsClosingGesture: Bool {
        running == nil && !isEnded && runner.drawsCloseAction
    }

    /// The flow is on the screen: its first events go. Later calls do nothing.
    package func start() {
        guard !hasStarted else { return }
        hasStarted = true
        let missing = flow.productIds.filter { products[$0] == nil }.sorted()
        if !missing.isEmpty {
            send("products_missing", screen: nil, properties: [
                "missing_products": .string(String(missing.joined(separator: ",").prefix(Self.maxMissingText))),
                "missing_count": .int(missing.count),
                "shown": .bool(true)
            ])
        }
        for (index, event) in runner.startEvents.enumerated() {
            send(event, adding: index == 0 ? ["decision_wait_ms": .int(presentation.context.waitMilliseconds)] : [:])
        }
    }

    package func tap(_ element: String) {
        guard running == nil, !isEnded else { return }
        let (events, requests) = runner.tap(element)
        events.forEach { send($0) }
        delegate?.sessionDidChange(self)
        for request in requests {
            switch request {
            case .purchase(let product):
                purchase(product, from: element)
            case .restore:
                restore(from: element)
            case .openURL(let text):
                open(text)
            }
        }
        reportEnding()
    }

    package func input(_ element: String, text: String) {
        guard running == nil else { return }
        runner.input(element, text: text)
        delegate?.sessionDidChange(self)
    }

    /// Products the store returned after the flow was shown: they are drawn now.
    package func take(products returned: [String: Apti.Product]) {
        guard hasStarted, !isEnded else { return }
        let new = returned.filter { products[$0.key] == nil }
        guard !new.isEmpty else { return }
        products.merge(new) { old, _ in old }
        runner.take(products: new.mapValues(\.facts)).forEach { send($0) }
        delegate?.sessionDidChange(self)
    }

    /// The user dismissed the flow with a system gesture.
    package func closeByGesture() {
        guard allowsClosingGesture else { return }
        end(.closed(.gesture))
    }

    /// The app took the flow away. A purchase in progress goes on, and its event is still sent.
    package func closeByApp() {
        end(.closed(.app))
    }
}

private extension FlowSession {
    static let maxMissingText = 1_000

    func end(_ ending: FlowEnding) {
        guard !isEnded else { return }
        runner.end(ending).forEach { send($0) }
        reportEnding()
    }

    func reportEnding() {
        guard let ending = runner.state.ended, let delegate else { return }
        self.delegate = nil
        delegate.session(self, didEnd: ending)
    }

    func purchase(_ id: String?, from element: String) {
        guard running == nil else { return }
        guard let id, let product = products[id] else {
            services.log.warning("A purchase button had no product the store returned")
            return
        }
        running = Running(element: element, work: .purchase)
        send("purchase_started", screen: runner.state.screen, properties: ["product_id": .string(id)])
        delegate?.sessionDidChange(self)
        delegate?.session(self, didStartPurchase: product)
        // Holds the session: the outcome's event is sent though the app took the flow away.
        Task {
            let outcome = await services.purchase(product, handler: handler)
            finish(product, outcome: outcome, from: element)
        }
    }

    func finish(_ product: Apti.Product, outcome: Apti.PurchaseOutcome, from element: String) {
        running = nil
        let event = outcome.event(product: product.id)
        send(event.name, screen: runner.state.screen, properties: event.properties)
        delegate?.session(self, didFinishPurchase: product, outcome: outcome)
        guard !isEnded else { return }
        delegate?.sessionDidChange(self)
        switch outcome {
        case .purchased:
            end(.completed(.purchase))
        case .cancelled:
            break
        case .pending:
            delegate?.session(self, show: .purchasePending)
        case .failed(let error):
            delegate?.session(self, show: .failed(message: error.localizedDescription) { [weak self] in
                self?.purchase(product.id, from: element)
            })
        }
    }

    func restore(from element: String) {
        guard running == nil else { return }
        running = Running(element: element, work: .restore)
        delegate?.sessionDidChange(self)
        Task {
            let outcome = await services.restore(handler: handler)
            finishRestore(outcome, from: element)
        }
    }

    func finishRestore(_ outcome: Apti.RestoreOutcome, from element: String) {
        running = nil
        delegate?.session(self, didFinishRestore: outcome)
        guard !isEnded else { return }
        delegate?.sessionDidChange(self)
        switch outcome {
        case .restored:
            end(.completed(.restore))
        case .nothingToRestore:
            delegate?.session(self, show: .nothingToRestore)
        case .cancelled:
            break
        case .failed(let error):
            delegate?.session(self, show: .failed(message: error.localizedDescription) { [weak self] in
                self?.restore(from: element)
            })
        }
    }

    /// Only `https`: a flow opens web pages, never the app's or the system's own addresses.
    func open(_ key: String) {
        let address = texts.text(key, in: scope, product: nil).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address), url.scheme?.lowercased() == "https", url.host != nil else {
            services.log.warning("A flow's link is not an https address; it was not opened")
            return
        }
        delegate?.session(self, open: url)
    }

    func send(_ event: FlowEvent, adding properties: [String: Apti.AttributeValue] = [:]) {
        send(
            event.name.rawValue, screen: event.screen,
            properties: event.properties.mapValues(\.attribute).merging(properties) { _, added in added }
        )
    }

    /// The clock may be set back during a show; the events' times never go back.
    func send(_ name: String, screen: String?, properties: [String: Apti.AttributeValue]) {
        lastEventAt = max(services.now(), lastEventAt)
        services.track(name, presentation, screen: screen, properties: properties, at: lastEventAt)
        delegate?.session(self, didSend: name, screen: screen, properties: properties)
    }
}
