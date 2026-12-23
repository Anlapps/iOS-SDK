#if canImport(UIKit)
import UIKit

/// A tap on what acts: it dims under the finger, and does nothing once the finger scrolls or
/// leaves it. Taps pass by the elements that do not act, up to the nearest one around that does.
final class FlowPressRecognizer: UIGestureRecognizer {
    let find: (CGPoint) -> FlowElementView?
    var element: FlowElementView?
    var finger: UITouch?
    var dimming: DispatchWorkItem?

    init(find: @escaping (CGPoint) -> FlowElementView?) {
        self.find = find
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    /// The tapped element; `nil` when nothing there acts.
    private(set) var tapped: FlowElementView?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, let touch = touches.first else {
            touches.forEach { ignore($0, for: event) }
            return
        }
        finger = touch
        element = find(touch.location(in: view))
        // Not at once: a finger that begins to scroll should not flash what is under it.
        let dimming = DispatchWorkItem { [weak self] in self?.element?.isPressed = true }
        self.dimming = dimming
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: dimming)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger), let element else { return }
        if !element.bounds.insetBy(dx: -Self.slack, dy: -Self.slack).contains(finger.location(in: element)) { state = .failed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        tapped = element
        state = .recognized
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    override func reset() {
        super.reset()
        dimming?.cancel()
        element?.isPressed = false
        element = nil
        finger = nil
        tapped = nil
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool {
        false
    }

    /// A scroll or a closing swipe takes the finger away.
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer
    }

    static let slack: CGFloat = 20
}
#endif
