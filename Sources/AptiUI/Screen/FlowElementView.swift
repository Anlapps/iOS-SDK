#if canImport(UIKit)
import Apti
import UIKit

/// One element on the screen. It stays the same view while its screen is shown, so a field keeps
/// its cursor and a carousel its place when something else changes.
final class FlowElementView: UIView {
    let id: String
    let box = FlowBox()
    let ring = CAShapeLayer()
    /// What is drawn in the box: hidden while the element shows its progress.
    let content = UIView()
    let children: FlowElementGroup
    var node: FlowNode?
    var leaf: UIView?
    var spinner: UIActivityIndicatorView?
    var drawing: FlowDrawing?
    var isPressed = false { didSet { if isPressed != oldValue { showPress() } } }

    init(id: String) {
        self.id = id
        children = FlowElementGroup(container: content)
        super.init(frame: .zero)
        semanticContentAttribute = .forceLeftToRight
        content.semanticContentAttribute = .forceLeftToRight
        layer.addSublayer(ring)
        layer.addSublayer(box.layer)
        addSubview(content)
        NotificationCenter.default.addObserver(
            self, selector: #selector(restartMotion), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not made from a file")
    }

    /// - Parameter origin: where the parent stands, not rounded: the element is rounded by where it
    ///   is itself, so that roundings do not add up.
    func update(_ placed: FlowPlaced, from origin: CGPoint, drawing: FlowDrawing) {
        let node = placed.node
        self.node = node
        self.drawing = drawing
        let exact = placed.frame.offsetBy(dx: origin.x, dy: origin.y)
        let snapped = drawing.snap(exact)
        let parent = drawing.snap(CGRect(origin: origin, size: .zero)).origin
        bounds = CGRect(origin: .zero, size: snapped.size)
        center = CGPoint(x: snapped.midX - parent.x, y: snapped.midY - parent.y)
        content.frame = bounds
        ring.frame = bounds
        box.update(node, size: snapped.size, drawing: drawing, traits: traitCollection)
        alpha = shownOpacity

        var room = placed.contentRect(isRightToLeft: drawing.isRightToLeft)
        room.origin.x += exact.minX - snapped.minX
        room.origin.y += exact.minY - snapped.minY
        switch node.content {
        case .stack:
            children.update(placed.children, from: exact.origin, drawing: drawing)
        case .text(let text):
            let view = leaf(FlowTextView.self) { FlowTextView() }
            view.update(text, in: room, drawing: drawing)
        case .image(let asset, let fit):
            let view = leaf(FlowPictureView.self) { FlowPictureView() }
            view.update(asset, fit: fit, node: node, in: room, size: snapped.size, drawing: drawing)
        case .icon(let name, _, let color):
            let view = leaf(FlowIconView.self) { FlowIconView() }
            view.update(name, color: color, in: room, drawing: drawing)
        case .input(let input):
            let view = leaf(FlowInputView.self) { FlowInputView() }
            view.update(input, id: id, in: room, drawing: drawing)
        case .carousel(let carousel):
            let view = leaf(FlowCarouselView.self) { FlowCarouselView() }
            view.update(placed, carousel: carousel, in: bounds.insetBy(dx: node.borderWidth, dy: node.borderWidth), drawing: drawing)
        }
        showProgress(drawing.running == id)
        startMotion()
        describe()
    }

    /// The colour of the element's first text or icon: the progress is drawn with it.
    var ink: FlowPaint? {
        guard let node else { return nil }
        return Self.ink(of: node)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Animations end when the view leaves its window.
        if window != nil { startMotion() }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden else { return nil }
        if let inside = leaf?.hitTest(convert(point, to: leaf), with: event) { return inside }
        // Children may stand outside the box, and take their touches there.
        for child in children.views.reversed() {
            if let inside = child.hitTest(convert(point, to: child), with: event) { return inside }
        }
        return bounds.contains(point) ? self : nil
    }

    // MARK: Accessibility

    override func accessibilityActivate() -> Bool {
        guard let node, node.acts else { return false }
        drawing?.onTap(id)
        return true
    }
}

private extension FlowElementView {
    static func ink(of node: FlowNode) -> FlowPaint? {
        switch node.content {
        case .text(let text): return text.color
        case .icon(_, _, let color): return color
        default: return node.children.lazy.compactMap(ink).first
        }
    }

    func leaf<View: UIView>(_ type: View.Type, make: () -> View) -> View {
        if let view = leaf as? View { return view }
        leaf?.removeFromSuperview()
        let view = make()
        content.insertSubview(view, at: 0)
        leaf = view
        return view
    }

    var shownOpacity: CGFloat {
        CGFloat(node?.opacity ?? 1) * (isPressed ? 0.6 : 1)
    }

    func showPress() {
        UIView.animate(withDuration: isPressed ? 0.08 : 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.alpha = self.shownOpacity
        }
    }

    func showProgress(_ isRunning: Bool) {
        content.alpha = isRunning ? 0 : 1
        guard isRunning else {
            spinner?.removeFromSuperview()
            spinner = nil
            return
        }
        let view = spinner ?? UIActivityIndicatorView(style: .medium)
        view.color = (ink ?? .ink).color
        view.center = CGPoint(x: bounds.midX, y: bounds.midY)
        let room = min(bounds.width, bounds.height)
        let scale = room > 0 ? min(room / max(view.bounds.height, 1), 1) : 1
        view.transform = CGAffineTransform(scaleX: scale, y: scale)
        if spinner == nil {
            spinner = view
            addSubview(view)
        }
        view.startAnimating()
    }

    @objc func restartMotion() {
        startMotion()
        (leaf as? FlowCarouselView)?.motionChanged()
    }

    func startMotion() {
        guard let node, let drawing, let pulse = node.animation else {
            FlowMotion.stopPulse(on: self, ring: ring)
            return
        }
        FlowMotion.pulse(
            pulse, on: self, ring: ring, shape: FlowShape(node.radius, isRightToLeft: drawing.isRightToLeft),
            color: drawing.flow.paint(pulse.shadowColor).tone(traitCollection).color.cgColor
        )
    }

    /// What acts is a button named by its texts; a text on its own is read; pictures are not.
    func describe() {
        guard let node, let drawing else { return }
        isAccessibilityElement = false
        accessibilityElements = nil
        accessibilityTraits = []
        accessibilityLabel = nil
        if node.acts {
            var words = Self.words(in: node)
            if words.isEmpty, let purpose = node.purpose { words = [FlowMessages.name(of: purpose)] }
            let traits: UIAccessibilityTraits = node.isChosen == true ? [.button, .selected] : .button
            if node.holdsActing {
                // A button with buttons in it: itself first, then they.
                let button = FlowButtonElement(accessibilityContainer: self)
                button.accessibilityFrameInContainerSpace = bounds
                button.accessibilityLabel = words.joined(separator: ", ")
                button.accessibilityTraits = traits
                button.activate = { [weak self] in _ = self?.accessibilityActivate() }
                accessibilityElements = [button, content]
            } else {
                isAccessibilityElement = true
                accessibilityLabel = words.joined(separator: ", ")
                accessibilityTraits = traits
                if drawing.running == id { accessibilityTraits.insert(.updatesFrequently) }
            }
        } else if case .text(let text) = node.content, !text.string.isEmpty {
            isAccessibilityElement = true
            accessibilityLabel = text.string
            accessibilityTraits = .staticText
        }
    }

    static func words(in node: FlowNode) -> [String] {
        var words: [String] = []
        if case .text(let text) = node.content, !text.string.isEmpty { words.append(text.string) }
        return words + node.children.flatMap(Self.words)
    }
}

/// Stands for an element that acts and holds others that act.
final class FlowButtonElement: UIAccessibilityElement {
    var activate: () -> Void = {}

    override func accessibilityActivate() -> Bool {
        activate()
        return true
    }
}

/// Elements drawn in one view, in their order.
@MainActor
final class FlowElementGroup {
    let container: UIView
    var views: [FlowElementView] = []

    init(container: UIView) {
        self.container = container
    }

    func update(_ placed: [FlowPlaced], from origin: CGPoint, drawing: FlowDrawing) {
        var known = Dictionary(views.map { ($0.id, $0) }) { first, _ in first }
        views = placed.enumerated().map { index, child in
            let view = known.removeValue(forKey: child.node.id) ?? FlowElementView(id: child.node.id)
            if view.superview !== container {
                container.insertSubview(view, at: index)
            } else if index >= container.subviews.count || container.subviews[index] !== view {
                container.insertSubview(view, at: index)
            }
            return view
        }
        known.values.forEach { $0.removeFromSuperview() }
        for (view, child) in zip(views, placed) { view.update(child, from: origin, drawing: drawing) }
    }
}
#endif
