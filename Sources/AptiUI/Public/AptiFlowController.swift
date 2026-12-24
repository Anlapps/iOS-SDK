#if canImport(UIKit)
import Apti
import UIKit

/// What happens in a flow on the screen. Everything has a default, so an app writes only what it needs.
@MainActor
public protocol AptiFlowControllerDelegate: AnyObject {
    func flowControllerDidAppear(_ controller: AptiFlowController)
    func flowControllerDidDisappear(_ controller: AptiFlowController)

    func flowController(_ controller: AptiFlowController, didStartPurchase product: Apti.Product)
    /// The events about the purchase are sent, and the user is told, without the app.
    func flowController(_ controller: AptiFlowController, didFinishPurchase product: Apti.Product, outcome: Apti.PurchaseOutcome)
    func flowController(_ controller: AptiFlowController, didFinishRestore outcome: Apti.RestoreOutcome)

    /// An event of the flow, already on its way to the apti server.
    func flowController(_ controller: AptiFlowController, didSend event: AptiUI.FlowEvent)

    /// A link of the flow. By default it opens in the browser.
    func flowController(_ controller: AptiFlowController, open url: URL)

    /// The flow is over. By default the controller dismisses itself.
    func flowController(_ controller: AptiFlowController, didFinish result: AptiUI.FlowResult)
}

extension AptiFlowControllerDelegate {
    public func flowControllerDidAppear(_ controller: AptiFlowController) {}
    public func flowControllerDidDisappear(_ controller: AptiFlowController) {}
    public func flowController(_ controller: AptiFlowController, didStartPurchase product: Apti.Product) {}
    public func flowController(_ controller: AptiFlowController, didFinishPurchase product: Apti.Product, outcome: Apti.PurchaseOutcome) {}
    public func flowController(_ controller: AptiFlowController, didFinishRestore outcome: Apti.RestoreOutcome) {}
    public func flowController(_ controller: AptiFlowController, didSend event: AptiUI.FlowEvent) {}

    public func flowController(_ controller: AptiFlowController, open url: URL) {
        UIApplication.shared.open(url)
    }

    public func flowController(_ controller: AptiFlowController, didFinish result: AptiUI.FlowResult) {
        controller.dismissAfter(result)
    }
}

/// Shows one flow, from its first screen to its end.
public final class AptiFlowController: UIViewController {
    public let configuration: AptiUI.FlowConfiguration
    public weak var delegate: (any AptiFlowControllerDelegate)?

    /// What the user has entered and chosen so far, by name. The end of the flow brings them too.
    public var answers: [String: Apti.AttributeValue] {
        session.runner.answers.mapValues(\.attribute)
    }

    let session: FlowSession
    let drawing: FlowDrawing
    var shown: FlowScreenView?
    var leaving: FlowScreenView?
    var historyDepth = 0
    var keyboard: CGFloat = 0
    var isClosedByGesture = false
    /// The products the App Store did not return in time, asked for again.
    var productsAsked: Task<Void, Never>?

    init(configuration: AptiUI.FlowConfiguration, delegate: (any AptiFlowControllerDelegate)?) {
        self.configuration = configuration
        self.delegate = delegate
        session = FlowSession(
            placement: configuration.placement, flow: configuration.flow, products: configuration.products,
            locale: configuration.locale, handler: configuration.handler, services: configuration.services
        )
        drawing = FlowDrawing(
            flow: configuration.flow.bundle.flow, texts: session.texts,
            fonts: FlowFontBook(fonts: configuration.flow.bundle.flow.fonts, files: configuration.flow.fonts), media: configuration.media
        )
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalPresentationCapturesStatusBarAppearance = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("made with AptiUI.flowController(with:delegate:)")
    }

    public override var preferredStatusBarStyle: UIStatusBarStyle {
        shown?.screen?.statusBar == .light ? .lightContent : .darkContent
    }

    public override var prefersStatusBarHidden: Bool {
        shown?.screen?.statusBar == .hidden
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.semanticContentAttribute = .forceLeftToRight
        drawing.onTap = { [weak self] in self?.session.tap($0) }
        drawing.onInput = { [weak self] in self?.session.input($0, text: $1) }
        drawing.media.onPicture = { [weak self] _ in self?.shown?.redraw() }
        session.delegate = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillMove), name: UIResponder.keyboardWillChangeFrameNotification, object: nil
        )
        refresh(animated: false)
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let shown, shown.transform.isIdentity, leaving == nil else { return }
        fit(shown)
    }

    public override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isClosedByGesture = false
        session.start()
        askForMissingProducts()
        delegate?.flowControllerDidAppear(self)
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isClosedByGesture = isLeaving && transitionCoordinator?.isInteractive == true
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isLeaving { end() }
        delegate?.flowControllerDidDisappear(self)
    }

    public override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        guard isViewLoaded, traitCollection.preferredContentSizeCategory != previous?.preferredContentSizeCategory else { return }
        refresh(animated: false)
    }

    /// The flow left the screen: when it had not ended by itself, it ends now.
    func end() {
        guard session.hasStarted else { return }
        if isClosedByGesture, session.allowsClosingGesture {
            session.closeByGesture()
        } else {
            session.closeByApp()
        }
    }

    func dismissAfter(_ result: AptiUI.FlowResult) {
        switch result {
        case .completed, .closed(.closeButton, _): dismiss(animated: true)
        case .closed(.gesture, _), .closed(.app, _): break
        }
    }
}

// MARK: - The session

extension AptiFlowController: FlowSessionDelegate {
    package func sessionDidChange(_ session: FlowSession) {
        refresh(animated: true)
    }

    package func session(_ session: FlowSession, show notice: FlowNotice) {
        let words = FlowMessages.words()
        let alert: UIAlertController
        switch notice {
        case .purchasePending:
            alert = UIAlertController(title: words.pendingTitle, message: words.pending, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: words.done, style: .default))
        case .nothingToRestore:
            alert = UIAlertController(title: words.nothingToRestore, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: words.done, style: .default))
        case .failed(let message, let retry):
            alert = UIAlertController(title: words.failed, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: words.cancel, style: .cancel))
            let again = UIAlertAction(title: words.retry, style: .default) { _ in retry() }
            alert.addAction(again)
            alert.preferredAction = again
        }
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        present(alert, animated: true)
    }

    package func session(_ session: FlowSession, open url: URL) {
        if let delegate {
            delegate.flowController(self, open: url)
        } else {
            UIApplication.shared.open(url)
        }
    }

    package func session(_ session: FlowSession, didEnd ending: FlowEnding) {
        productsAsked?.cancel()
        let result = AptiUI.FlowResult(ending, answers: session.runner.answers)
        if let delegate {
            delegate.flowController(self, didFinish: result)
        } else {
            dismissAfter(result)
        }
    }

    package func session(_ session: FlowSession, didStartPurchase product: Apti.Product) {
        delegate?.flowController(self, didStartPurchase: product)
    }

    package func session(_ session: FlowSession, didFinishPurchase product: Apti.Product, outcome: Apti.PurchaseOutcome) {
        delegate?.flowController(self, didFinishPurchase: product, outcome: outcome)
    }

    package func session(_ session: FlowSession, didFinishRestore outcome: Apti.RestoreOutcome) {
        delegate?.flowController(self, didFinishRestore: outcome)
    }

    package func session(
        _ session: FlowSession, didSend name: String, screen: String?, properties: [String: Apti.AttributeValue]
    ) {
        delegate?.flowController(self, didSend: AptiUI.FlowEvent(name: name, screen: screen, properties: properties))
    }
}

extension AptiUI.FlowResult {
    init(_ ending: FlowEnding, answers: [String: FlowValue]) {
        let answers = answers.mapValues(\.attribute)
        switch ending {
        case .completed(let way):
            let completion: Completion
            switch way {
            case .next: completion = .next
            case .purchase: completion = .purchase
            case .restore: completion = .restore
            }
            self = .completed(completion, answers: answers)
        case .closed(.closeButton): self = .closed(.closeButton, answers: answers)
        case .closed(.gesture): self = .closed(.gesture, answers: answers)
        case .closed(.app): self = .closed(.app, answers: answers)
        }
    }
}

// MARK: - Screens

private extension AptiFlowController {
    /// While the flow is shown, the products the App Store did not return in time are asked for
    /// again, a few times with growing pauses; those that come are drawn at once.
    func askForMissingProducts() {
        guard productsAsked == nil, !session.missingProducts.isEmpty else { return }
        let services = configuration.services
        productsAsked = Task { [weak self] in
            for pause in Self.productPauses {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                guard !Task.isCancelled, let missing = self?.session.missingProducts, !missing.isEmpty else { return }
                let found = await services.productsAgain(missing)
                self?.session.take(products: found)
            }
        }
    }

    static let productPauses: [TimeInterval] = [0.5, 1, 2, 4, 8]

    /// Whether the controller, or what holds it, goes away for good, and not under another screen.
    var isLeaving: Bool {
        var controller: UIViewController? = self
        while let current = controller {
            if current.isBeingDismissed || current.isMovingFromParent { return true }
            controller = current.parent
        }
        return false
    }

    var textScale: Double {
        Double(UIFontMetrics(forTextStyle: .body).scaledValue(for: 1_000, compatibleWith: traitCollection)) / 1_000
    }

    /// Draws where the session stands now.
    func refresh(animated: Bool) {
        let document = drawing.flow
        guard let screen = document.screen(session.runner.state.screen) else { return }
        drawing.running = session.running?.element
        let node = FlowNodeBuilder(flow: document, texts: session.texts, scope: session.scope, textScale: textScale).screen(screen)
        let depth = session.runner.state.history.count
        if let shown, shown.screenId == screen.id {
            shown.show(node)
        } else {
            open(node, isBack: depth < historyDepth, animated: animated)
        }
        historyDepth = depth
        // A swipe down closes only where the flow draws its own way out.
        isModalInPresentation = !session.allowsClosingGesture
    }

    func fit(_ screen: FlowScreenView) {
        screen.insets = view.safeAreaInsets
        screen.keyboard = keyboard
        screen.frame = view.bounds
        screen.redraw()
    }

    func open(_ node: FlowScreenNode, isBack: Bool, animated: Bool) {
        view.endEditing(true)
        // A move still going is over at once.
        leaving?.layer.removeAllAnimations()
        leaving?.removeFromSuperview()
        leaving = nil
        shown?.layer.removeAllAnimations()
        shown?.transform = .identity
        shown?.alpha = 1

        let next = FlowScreenView(screenId: node.id, drawing: drawing)
        let last = shown
        view.addSubview(next)
        next.screen = node
        fit(next)
        drawing.flow.pictures(oneTapFrom: node.id).forEach(drawing.media.load)
        shown = next
        setNeedsStatusBarAppearanceUpdate()
        guard animated, let last, view.window != nil else {
            last?.removeFromSuperview()
            return
        }
        leaving = last
        last.isUserInteractionEnabled = false
        next.isUserInteractionEnabled = false
        let moves = !UIAccessibility.isReduceMotionEnabled
        let side: CGFloat = isBack != drawing.isRightToLeft ? -1 : 1
        if moves {
            next.transform = CGAffineTransform(translationX: side * view.bounds.width, y: 0)
        } else {
            next.alpha = 0
        }
        UIView.animate(withDuration: moves ? 0.35 : 0.25, delay: 0, options: .curveEaseInOut) {
            next.transform = .identity
            next.alpha = 1
            if moves { last.transform = CGAffineTransform(translationX: -side * self.view.bounds.width, y: 0) }
        } completion: { [weak self] _ in
            last.removeFromSuperview()
            guard let self, self.leaving === last else { return }
            self.leaving = nil
            next.isUserInteractionEnabled = true
            UIAccessibility.post(notification: .screenChanged, argument: nil)
            self.view.setNeedsLayout()
        }
    }

    @objc func keyboardWillMove(_ notification: Notification) {
        guard let info = notification.userInfo, let window = view.window,
              let frame = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        else { return }
        let place = view.convert(window.convert(frame, from: window.screen.coordinateSpace), from: window)
        let overlap = place.minY < view.bounds.maxY ? max(view.bounds.maxY - place.minY, 0) : 0
        guard overlap != keyboard else { return }
        keyboard = overlap
        guard let shown else { return }
        let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        let curve = info[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 7
        UIView.animate(withDuration: duration, delay: 0, options: [UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState]) {
            self.fit(shown)
            shown.revealField()
        }
    }
}
#endif
