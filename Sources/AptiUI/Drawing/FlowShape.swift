import Apti
import CoreGraphics
import Foundation

/// The outline of a box with its own radius at each corner, as CSS draws it.
struct FlowShape: Equatable {
    var topLeft = 0.0
    var topRight = 0.0
    var bottomRight = 0.0
    var bottomLeft = 0.0

    init(_ corners: FlowCorners?, isRightToLeft: Bool) {
        guard let corners else { return }
        topLeft = max(isRightToLeft ? corners.topEnd : corners.topStart, 0)
        topRight = max(isRightToLeft ? corners.topStart : corners.topEnd, 0)
        bottomRight = max(isRightToLeft ? corners.bottomStart : corners.bottomEnd, 0)
        bottomLeft = max(isRightToLeft ? corners.bottomEnd : corners.bottomStart, 0)
    }

    /// Radii that do not fit in a side all shrink together, so a radius of 999 makes a capsule.
    func fitted(to size: CGSize) -> FlowShape {
        let (width, height) = (Double(size.width), Double(size.height))
        var factor = 1.0
        for (side, sum) in [
            (width, topLeft + topRight), (width, bottomLeft + bottomRight), (height, topLeft + bottomLeft), (height, topRight + bottomRight)
        ] where sum > side { factor = min(factor, max(side, 0) / sum) }
        var result = self
        result.topLeft *= factor
        result.topRight *= factor
        result.bottomRight *= factor
        result.bottomLeft *= factor
        return result
    }

    /// The same radius at every corner, when it is.
    var uniform: Double? {
        topLeft == topRight && topRight == bottomRight && bottomRight == bottomLeft ? topLeft : nil
    }

    /// The outline around this one: a square corner stays square.
    func grown(by spread: Double) -> FlowShape {
        var result = self
        if topLeft > 0 { result.topLeft += spread }
        if topRight > 0 { result.topRight += spread }
        if bottomRight > 0 { result.bottomRight += spread }
        if bottomLeft > 0 { result.bottomLeft += spread }
        return result
    }

    /// The outline in a box, moved `inset` points inside it.
    func path(in rect: CGRect, inset: Double = 0) -> CGPath {
        let outer = fitted(to: rect.size)
        let box = CGRect(
            x: rect.minX + inset, y: rect.minY + inset, width: max(rect.width - 2 * inset, 0), height: max(rect.height - 2 * inset, 0)
        )
        let path = CGMutablePath()
        guard box.width > 0, box.height > 0 else { return path }
        let radii = [outer.topLeft, outer.topRight, outer.bottomRight, outer.bottomLeft].map { max($0 - inset, 0) }
        path.move(to: CGPoint(x: box.minX + radii[0], y: box.minY))
        path.addLine(to: CGPoint(x: box.maxX - radii[1], y: box.minY))
        corner(path, CGPoint(x: box.maxX - radii[1], y: box.minY + radii[1]), radii[1], from: -.pi / 2)
        path.addLine(to: CGPoint(x: box.maxX, y: box.maxY - radii[2]))
        corner(path, CGPoint(x: box.maxX - radii[2], y: box.maxY - radii[2]), radii[2], from: 0)
        path.addLine(to: CGPoint(x: box.minX + radii[3], y: box.maxY))
        corner(path, CGPoint(x: box.minX + radii[3], y: box.maxY - radii[3]), radii[3], from: .pi / 2)
        path.addLine(to: CGPoint(x: box.minX, y: box.minY + radii[0]))
        corner(path, CGPoint(x: box.minX + radii[0], y: box.minY + radii[0]), radii[0], from: .pi)
        path.closeSubpath()
        return path
    }

    /// The border: the outline without what is inside it. Drawn with the even-odd rule.
    func ring(in rect: CGRect, width: Double) -> CGPath {
        let path = CGMutablePath()
        path.addPath(self.path(in: rect))
        path.addPath(self.path(in: rect, inset: width))
        return path
    }
}

private extension FlowShape {
    func corner(_ path: CGMutablePath, _ center: CGPoint, _ radius: Double, from angle: Double) {
        guard radius > 0 else { return }
        path.addArc(center: center, radius: radius, startAngle: angle, endAngle: angle + .pi / 2, clockwise: false)
    }
}

/// A gradient for a layer, whose points are shares of its box.
struct FlowGradient: Equatable {
    struct Stop: Equatable {
        let tone: FlowPaint.Tone
        let at: Double
    }

    let start: CGPoint
    let end: CGPoint
    let stops: [Stop]

    /// - Parameter angle: CSS's: 0 goes up, and it turns clockwise.
    init(angle: Double, stops: [Stop], size: CGSize) {
        let turn = angle * .pi / 180
        let (x, y) = (sin(turn), -cos(turn))
        let (width, height) = (max(Double(size.width), 0.001), max(Double(size.height), 0.001))
        // CSS's line is long enough for the corners to be of the first and the last colour, and its
        // stripes cross it at a right angle. The layer stretches its own unit box, and with it that
        // angle, so the line in the unit box is the one whose stripes come out right.
        let length = abs(width * x) + abs(height * y)
        let (along, across) = (width * x / length, height * y / length)
        let square = along * along + across * across
        let (halfX, halfY) = (along / square / 2, across / square / 2)
        start = CGPoint(x: 0.5 - halfX, y: 0.5 - halfY)
        end = CGPoint(x: 0.5 + halfX, y: 0.5 + halfY)
        self.stops = Self.premultiplied(Self.ordered(stops))
    }
}

private extension FlowGradient {
    /// A stop before the one it follows moves up to it, as in CSS.
    static func ordered(_ stops: [Stop]) -> [Stop] {
        var least = 0.0
        return stops.enumerated().map { index, stop in
            least = index == 0 ? stop.at : max(least, stop.at)
            return Stop(tone: stop.tone, at: least)
        }
    }

    /// CSS mixes colours with their opacity in them, a layer without: where both change, stops
    /// between the two keep the layer on CSS's way.
    static func premultiplied(_ stops: [Stop]) -> [Stop] {
        guard stops.count > 1 else { return stops }
        var result = [stops[0]]
        for (from, to) in zip(stops, stops.dropFirst()) {
            let sameColor = from.tone.red == to.tone.red && from.tone.green == to.tone.green && from.tone.blue == to.tone.blue
            if from.tone.alpha != to.tone.alpha, !sameColor, to.at > from.at {
                for step in 0...steps {
                    let share = Double(step) / Double(steps)
                    result.append(Stop(tone: mix(from.tone, to.tone, share), at: from.at + (to.at - from.at) * share))
                }
            }
            result.append(to)
        }
        return result
    }

    static func mix(_ from: FlowPaint.Tone, _ to: FlowPaint.Tone, _ share: Double) -> FlowPaint.Tone {
        let alpha = from.alpha + (to.alpha - from.alpha) * share
        // With no opacity at all the colour is that of the side it comes from.
        guard alpha > 0 else {
            let side = from.alpha > 0 ? from : to
            return FlowPaint.Tone(red: side.red, green: side.green, blue: side.blue, alpha: 0)
        }
        func part(_ a: Double, _ b: Double) -> Double {
            (a * from.alpha * (1 - share) + b * to.alpha * share) / alpha
        }
        return FlowPaint.Tone(red: part(from.red, to.red), green: part(from.green, to.green), blue: part(from.blue, to.blue), alpha: alpha)
    }

    static let steps = 8
}
