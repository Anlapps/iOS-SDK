import CoreGraphics
import Foundation

/// The `d` of an SVG path as a `CGPath`. It stops where the text stops making sense and keeps what
/// it has, as browsers do.
struct SVGPathReader {
    var bytes: [UInt8]
    var index = 0
    var path = CGMutablePath()
    var point = CGPoint.zero
    var start = CGPoint.zero
    /// The last control point, for `S` and `T`.
    var control: CGPoint?
    var last: UInt8 = 0

    init(_ text: String) {
        bytes = Array(text.utf8)
    }

    static func path(_ text: String) -> CGPath {
        var reader = SVGPathReader(text)
        return reader.read()
    }

    mutating func read() -> CGPath {
        skipSeparators()
        guard index < bytes.count, bytes[index] | 0x20 == UInt8(ascii: "m") else { return path }
        while index < bytes.count {
            skipSeparators()
            guard index < bytes.count else { break }
            var command = bytes[index]
            if Self.isLetter(command) {
                index += 1
            } else {
                // Numbers again repeat the command; after a move they draw lines.
                switch last {
                case UInt8(ascii: "M"): command = UInt8(ascii: "L")
                case UInt8(ascii: "m"): command = UInt8(ascii: "l")
                case UInt8(ascii: "Z"), UInt8(ascii: "z"), 0: return path
                default: command = last
                }
            }
            guard draw(command) else { return path }
            last = command
        }
        return path
    }
}

private extension SVGPathReader {
    static func isLetter(_ byte: UInt8) -> Bool {
        (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z")
    }

    static func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    mutating func skipSeparators() {
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0C, 0x0D, UInt8(ascii: ",")].contains(bytes[index]) { index += 1 }
    }

    mutating func number() -> Double? {
        skipSeparators()
        let from = index
        if index < bytes.count, bytes[index] == UInt8(ascii: "-") || bytes[index] == UInt8(ascii: "+") { index += 1 }
        var digits = 0
        while index < bytes.count, Self.isDigit(bytes[index]) { index += 1; digits += 1 }
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            while index < bytes.count, Self.isDigit(bytes[index]) { index += 1; digits += 1 }
        }
        guard digits > 0 else {
            index = from
            return nil
        }
        if index < bytes.count, bytes[index] | 0x20 == UInt8(ascii: "e") {
            let mark = index
            index += 1
            if index < bytes.count, bytes[index] == UInt8(ascii: "-") || bytes[index] == UInt8(ascii: "+") { index += 1 }
            let first = index
            while index < bytes.count, Self.isDigit(bytes[index]) { index += 1 }
            if index == first { index = mark }
        }
        return Double(String(decoding: bytes[from..<index], as: UTF8.self))
    }

    /// A flag of an arc is one digit, and the next number may follow it at once.
    mutating func flag() -> Bool? {
        skipSeparators()
        guard index < bytes.count, bytes[index] == UInt8(ascii: "0") || bytes[index] == UInt8(ascii: "1") else { return nil }
        defer { index += 1 }
        return bytes[index] == UInt8(ascii: "1")
    }

    mutating func pair(from origin: CGPoint) -> CGPoint? {
        guard let x = number(), let y = number() else { return nil }
        return CGPoint(x: origin.x + x, y: origin.y + y)
    }

    mutating func draw(_ command: UInt8) -> Bool {
        let origin = command >= UInt8(ascii: "a") ? point : .zero
        var nextControl: CGPoint?
        switch command | 0x20 {
        case UInt8(ascii: "m"):
            guard let to = pair(from: origin) else { return false }
            path.move(to: to)
            point = to
            start = to
        case UInt8(ascii: "z"):
            path.closeSubpath()
            point = start
        case UInt8(ascii: "l"):
            guard let to = pair(from: origin) else { return false }
            line(to: to)
        case UInt8(ascii: "h"):
            guard let x = number() else { return false }
            line(to: CGPoint(x: origin.x + x, y: point.y))
        case UInt8(ascii: "v"):
            guard let y = number() else { return false }
            line(to: CGPoint(x: point.x, y: origin.y + y))
        case UInt8(ascii: "c"):
            guard let first = pair(from: origin), let second = pair(from: origin), let to = pair(from: origin) else { return false }
            curve(to: to, first, second)
            nextControl = second
        case UInt8(ascii: "s"):
            guard let second = pair(from: origin), let to = pair(from: origin) else { return false }
            curve(to: to, mirrored(after: "cs"), second)
            nextControl = second
        case UInt8(ascii: "q"):
            guard let middle = pair(from: origin), let to = pair(from: origin) else { return false }
            quad(to: to, middle)
            nextControl = middle
        case UInt8(ascii: "t"):
            let middle = mirrored(after: "qt")
            guard let to = pair(from: origin) else { return false }
            quad(to: to, middle)
            nextControl = middle
        case UInt8(ascii: "a"):
            guard let radiusX = number(), let radiusY = number(), let turn = number(), let isLarge = flag(), let isSweep = flag(),
                  let to = pair(from: origin)
            else { return false }
            arc(to: to, radiusX: abs(radiusX), radiusY: abs(radiusY), turn: turn * .pi / 180, isLarge: isLarge, isSweep: isSweep)
        default:
            return false
        }
        control = nextControl
        return true
    }

    /// Drawing goes on after `z` from where the figure began.
    mutating func open() {
        if last | 0x20 == UInt8(ascii: "z") { path.move(to: point) }
    }

    mutating func line(to: CGPoint) {
        open()
        path.addLine(to: to)
        point = to
    }

    mutating func curve(to: CGPoint, _ first: CGPoint, _ second: CGPoint) {
        open()
        path.addCurve(to: to, control1: first, control2: second)
        point = to
    }

    mutating func quad(to: CGPoint, _ middle: CGPoint) {
        open()
        path.addQuadCurve(to: to, control: middle)
        point = to
    }

    /// The last control point from the other side, when the command before was one of these.
    func mirrored(after commands: String) -> CGPoint {
        guard let control, commands.utf8.contains(last | 0x20) else { return point }
        return CGPoint(x: 2 * point.x - control.x, y: 2 * point.y - control.y)
    }

    /// The conversion of the SVG specification, B.2.4, to a circle's arc under a transform.
    mutating func arc(to: CGPoint, radiusX: Double, radiusY: Double, turn: Double, isLarge: Bool, isSweep: Bool) {
        guard to != point else { return }
        guard radiusX > 0, radiusY > 0 else {
            line(to: to)
            return
        }
        open()
        let (sine, cosine) = (sin(turn), cos(turn))
        let halfX = (point.x - to.x) / 2, halfY = (point.y - to.y) / 2
        let x = cosine * halfX + sine * halfY, y = -sine * halfX + cosine * halfY
        // Radii too small for the way between the points grow until they reach.
        let reach = x * x / (radiusX * radiusX) + y * y / (radiusY * radiusY)
        let growth = max(reach.squareRoot(), 1)
        let rx = radiusX * growth, ry = radiusY * growth
        let below = rx * rx * y * y + ry * ry * x * x
        var factor = (max(rx * rx * ry * ry - below, 0) / below).squareRoot()
        if isLarge == isSweep { factor = -factor }
        let centerX = factor * rx * y / ry, centerY = -factor * ry * x / rx
        let center = CGPoint(
            x: cosine * centerX - sine * centerY + (point.x + to.x) / 2, y: sine * centerX + cosine * centerY + (point.y + to.y) / 2
        )
        let from = atan2((y - centerY) / ry, (x - centerX) / rx)
        let until = atan2((-y - centerY) / ry, (-x - centerX) / rx)
        let transform = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: turn).scaledBy(x: rx, y: ry)
        path.addArc(center: .zero, radius: 1, startAngle: from, endAngle: until, clockwise: !isSweep, transform: transform)
        point = to
    }
}
