#if canImport(UIKit)
import Apti
import UIKit

/// One screen of a flow: what is behind it, the scrolling body, the footer pinned under it, and
/// what is fixed over both.
final class FlowScreenView: UIView {
    let screenId: String
    let drawing: FlowDrawing
    let backdrop = FlowBackdropView()
    let scroll = UIScrollView()
    let body: FlowElementGroup
    let front = FlowFrontView()
    let over: FlowElementGroup
    var screen: FlowScreenNode?
    var insets = UIEdgeInsets.zero
    /// How much of the bottom the keyboard covers.
    var keyboard: CGFloat = 0
    var geometry: FlowScreenGeometry?

    init(screenId: String, drawing: FlowDrawing) {
        self.screenId = screenId
        self.drawing = drawing
        body = FlowElementGroup(container: scroll)
        over = FlowElementGroup(container: front)
        super.init(frame: .zero)
        clipsToBounds = true
        semanticContentAttribute = .forceLeftToRight
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.keyboardDismissMode = .interactive
        scroll.semanticContentAttribute = .forceLeftToRight
        [backdrop, scroll, front].forEach(addSubview)
        front.group = over
        let press = FlowPressRecognizer { [weak self] in self?.acting(at: $0) }
        press.addTarget(self, action: #selector(tap))
        addGestureRecognizer(press)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not made from a file")
    }

    /// Lays the screen out in the view's size and draws it. The elements already there stay.
    func show(_ screen: FlowScreenNode) {
        self.screen = screen
        redraw()
    }

    func redraw() {
        guard let screen, bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        drawing.scale = max(window?.screen.scale ?? traitCollection.displayScale, 1)
        for (hash, picture) in drawing.media.pictures { drawing.measurer.imageSizes[hash] = picture.size }
        var room = FlowInsets(top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right)
        if keyboard > 0 { room.bottom = 0 }
        let geometry = FlowLayoutEngine(measuring: drawing.measurer).layout(
            screen, in: CGSize(width: bounds.width, height: max(bounds.height - keyboard, 0)), insets: room,
            isRightToLeft: drawing.isRightToLeft
        )
        self.geometry = geometry
        backdrop.frame = bounds
        backdrop.update(screen.fill, drawing: drawing)
        scroll.frame = geometry.bodyViewport
        scroll.contentSize = CGSize(width: geometry.bodyViewport.width, height: max(geometry.bodyContent.height, geometry.bodyViewport.height))
        scroll.isScrollEnabled = screen.isScrollable && geometry.bodyContent.height > geometry.bodyViewport.height + 0.5
        body.update([geometry.body], from: .zero, drawing: drawing)
        front.frame = bounds
        over.update((geometry.footer.map { [$0] } ?? []) + geometry.fixed, from: .zero, drawing: drawing)
        accessibilityElements = [scroll, front]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        redraw()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) { redraw() }
    }

    /// What a tap at a point is for: the nearest element that acts, from the topmost one there up.
    func acting(at point: CGPoint) -> FlowElementView? {
        guard drawing.running == nil else { return nil }
        var view = hitTest(point, with: nil)
        while let current = view, current !== self {
            if let element = current as? FlowElementView, element.node?.acts == true { return element }
            view = current.superview
        }
        return nil
    }

    /// The field with the cursor, brought into view over the keyboard.
    func revealField() {
        guard let field = firstField(in: scroll), scroll.contentSize.height > scroll.bounds.height else { return }
        scroll.scrollRectToVisible(field.convert(field.bounds, to: scroll).insetBy(dx: 0, dy: -16), animated: false)
    }
}

private extension FlowScreenView {
    @objc func tap(_ press: FlowPressRecognizer) {
        guard press.state == .recognized, drawing.running == nil else { return }
        if firstField(in: self).map({ !$0.bounds.contains(press.location(in: $0)) }) ?? false { endEditing(true) }
        if let element = press.tapped { drawing.onTap(element.id) }
    }

    func firstField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField, field.isFirstResponder { return field }
        return view.subviews.lazy.compactMap { self.firstField(in: $0) }.first
    }
}

/// Over the body: takes only the touches of what stands in it.
final class FlowFrontView: UIView {
    weak var group: FlowElementGroup?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for view in (group?.views ?? []).reversed() {
            if let hit = view.hitTest(convert(point, to: view), with: event) { return hit }
        }
        return nil
    }
}
#endif
