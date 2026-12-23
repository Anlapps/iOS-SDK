#if canImport(UIKit)
import Apti
import UIKit

/// A pulse, as the web renderer's keyframes, and the user's Reduce Motion setting, which turns it
/// and a carousel's auto-scroll off. The carousel plays itself: `FlowCarouselPlayer`.
@MainActor
enum FlowMotion {
    static var isAllowed: Bool { !UIAccessibility.isReduceMotionEnabled }

    /// Grows and comes back within `duration`, then rests for `delay`.
    static func pulse(_ pulse: FlowPulse, on view: UIView, ring: CAShapeLayer, shape: FlowShape, color: CGColor) {
        let cycle = (pulse.duration + pulse.delay) / 1_000
        view.layer.removeAnimation(forKey: scaleKey)
        ring.removeAnimation(forKey: ringKey)
        ring.fillColor = nil
        guard isAllowed, cycle > 0, pulse.duration > 0 else { return }
        let end = pulse.duration / (pulse.duration + pulse.delay)
        var times = [0, end / 2, end]
        if pulse.delay > 0 { times.append(1) }

        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = Array([1, 1 + pulse.scale / 100, 1, 1].prefix(times.count))
        run(scale, times: times, cycle: cycle, easing: pulse.easing)
        view.layer.add(scale, forKey: scaleKey)

        guard pulse.shadowSize > 0 else { return }
        // Around the element and never under it: only what is outside the box is drawn.
        let bounds = view.bounds
        let rest = ringPath(shape, in: bounds, spread: 0)
        ring.fillRule = .evenOdd
        ring.fillColor = color
        ring.path = rest
        let spread = CAKeyframeAnimation(keyPath: "path")
        spread.values = Array([rest, ringPath(shape, in: bounds, spread: pulse.shadowSize), rest, rest].prefix(times.count))
        run(spread, times: times, cycle: cycle, easing: pulse.easing)
        ring.add(spread, forKey: ringKey)
    }

    static func stopPulse(on view: UIView, ring: CAShapeLayer) {
        view.layer.removeAnimation(forKey: scaleKey)
        ring.removeAnimation(forKey: ringKey)
        ring.fillColor = nil
    }

    /// A CSS timing function.
    static func timing(_ easing: String) -> CAMediaTimingFunction {
        switch easing {
        case "linear": return CAMediaTimingFunction(name: .linear)
        case "ease-in": return CAMediaTimingFunction(name: .easeIn)
        case "ease-out": return CAMediaTimingFunction(name: .easeOut)
        case "ease-in-out": return CAMediaTimingFunction(name: .easeInEaseOut)
        default: break
        }
        if easing.hasPrefix("cubic-bezier("), easing.hasSuffix(")") {
            let numbers = easing.dropFirst("cubic-bezier(".count).dropLast().split(separator: ",")
                .compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
            if numbers.count == 4 {
                return CAMediaTimingFunction(controlPoints: numbers[0], numbers[1], numbers[2], numbers[3])
            }
        }
        return CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
    }
}

private extension FlowMotion {
    static let scaleKey = "apti.pulse"
    static let ringKey = "apti.ring"

    static func run(_ animation: CAKeyframeAnimation, times: [Double], cycle: Double, easing: String) {
        animation.keyTimes = times.map { NSNumber(value: $0) }
        // CSS eases every part between two keyframes on its own.
        animation.timingFunctions = Array(repeating: timing(easing), count: times.count - 1)
        animation.duration = cycle
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
    }

    static func ringPath(_ shape: FlowShape, in bounds: CGRect, spread: Double) -> CGPath {
        let fitted = shape.fitted(to: bounds.size)
        let path = CGMutablePath()
        path.addPath(fitted.grown(by: spread).path(in: bounds.insetBy(dx: -spread, dy: -spread)))
        path.addPath(fitted.path(in: bounds))
        return path
    }
}
#endif
