import CoreGraphics
import Foundation
import Testing
@testable import Apti
@testable import AptiUI

@Suite("SVG paths")
struct SVGPathTests {
    func box(_ d: String) -> [Double] {
        let box = SVGPathReader.path(d).boundingBoxOfPath
        return [box.minX, box.minY, box.maxX, box.maxY].map { (Double($0) * 100).rounded() / 100 }
    }

    @Test("Lines, absolute and relative, and numbers that repeat the command")
    func lines() {
        #expect(box("M0 0H256V256H0Z") == [0, 0, 256, 256])
        #expect(box("m10,10 20 0 0 20-20 0z") == [10, 10, 30, 30])
        #expect(box("M1.5.5L-3-4") == [-3, -4, 1.5, 0.5])
    }

    @Test("Curves reflect the control point only after a curve of their kind")
    func curves() {
        let smooth = SVGPathReader.path("M0 0C0 10 10 10 10 0S20-10 20 0")
        let spelled = SVGPathReader.path("M0 0C0 10 10 10 10 0C10-10 20-10 20 0")
        #expect(smooth == spelled)
        #expect(SVGPathReader.path("M0 0L10 0S20 10 20 0") == SVGPathReader.path("M0 0L10 0C10 0 20 10 20 0"))
        #expect(SVGPathReader.path("M0 0Q5 10 10 0T20 0") == SVGPathReader.path("M0 0Q5 10 10 0Q15-10 20 0"))
    }

    @Test("Arcs, with their flags written without spaces")
    func arcs() {
        // The circle of Phosphor's icons.
        #expect(box("M128,24A104,104,0,1,0,232,128,104.11,104.11,0,0,0,128,24Z") == [24, 24, 232, 232])
        #expect(box("M0 0a5 5 0 0110 0") == [0, -5, 10, 0])
        #expect(box("M0 0a5 5 0 0010 0") == [0, 0, 10, 5])
        // Radii too small grow; a zero radius is a line.
        #expect(box("M0 0a1 1 0 0110 0") == [0, -5, 10, 0])
        #expect(box("M0 0a0 5 0 0110 4") == [0, 0, 10, 4])
        #expect(box("M0 0A20 10 90 0 1 20 0")[1] < -10)
    }

    @Test("After closing, drawing goes on from the figure's start")
    func reopening() {
        #expect(box("M10 10h10v10zl-5-5") == [5, 5, 20, 20])
    }

    @Test("Text that makes no sense keeps what came before it")
    func broken() {
        #expect(box("M0 0L10 10L20") == [0, 0, 10, 10])
        #expect(SVGPathReader.path("").isEmpty)
        #expect(SVGPathReader.path("L10 10").isEmpty)
        #expect(SVGPathReader.path("M0 0ZZ 5 5").boundingBoxOfPath.width == 0)
    }
}

@Suite("Shapes and gradients")
struct ShapeTests {
    @Test("Radii that do not fit shrink together")
    func capsule() {
        let shape = FlowShape(FlowCorners(topStart: 999, topEnd: 999, bottomEnd: 999, bottomStart: 999), isRightToLeft: false)
        #expect(shape.fitted(to: CGSize(width: 200, height: 40)).uniform == 20)
        let one = FlowShape(FlowCorners(topStart: 60, topEnd: 20), isRightToLeft: false).fitted(to: CGSize(width: 40, height: 100))
        #expect(one.topLeft == 30 && one.topRight == 10)
    }

    @Test("Start and end corners change sides from the right to the left")
    func mirrored() {
        let shape = FlowShape(FlowCorners(topStart: 1, topEnd: 2, bottomEnd: 3, bottomStart: 4), isRightToLeft: true)
        #expect([shape.topLeft, shape.topRight, shape.bottomRight, shape.bottomLeft] == [2, 1, 4, 3])
    }

    @Test("The border is only the ring")
    func ring() {
        let shape = FlowShape(FlowCorners(topStart: 8, topEnd: 8, bottomEnd: 8, bottomStart: 8), isRightToLeft: false)
        let ring = shape.ring(in: CGRect(x: 0, y: 0, width: 100, height: 50), width: 2)
        #expect(ring.contains(CGPoint(x: 50, y: 1), using: .evenOdd))
        #expect(!ring.contains(CGPoint(x: 50, y: 25), using: .evenOdd))
        #expect(!ring.contains(CGPoint(x: 0.5, y: 0.5), using: .evenOdd))
    }

    func value(_ gradient: FlowGradient, at point: CGPoint) -> Double {
        let (x, y) = (gradient.end.x - gradient.start.x, gradient.end.y - gradient.start.y)
        return Double(((point.x - gradient.start.x) * x + (point.y - gradient.start.y) * y) / (x * x + y * y))
    }

    @Test("CSS's angles", arguments: [
        (0.0, CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0)), (90.0, CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)),
        (180.0, CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1)), (135.0, CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1))
    ] as [(Double, CGPoint, CGPoint)])
    func angles(angle: Double, first: CGPoint, last: CGPoint) {
        // In any box the corners the line starts and ends at have the first and the last colour.
        let gradient = FlowGradient(angle: angle, stops: [], size: CGSize(width: 300, height: 100))
        #expect(abs(value(gradient, at: first)) < 0.0001)
        #expect(abs(value(gradient, at: last) - 1) < 0.0001)
    }

    @Test("The stripes cross the line at a right angle in points, not in shares of the box")
    func stripes() {
        let size = CGSize(width: 300, height: 100)
        let gradient = FlowGradient(angle: 45, stops: [], size: size)
        // 40 points right and 40 down is along a stripe.
        let there = CGPoint(x: 100 / size.width, y: 20 / size.height), here = CGPoint(x: 140 / size.width, y: 60 / size.height)
        #expect(abs(value(gradient, at: there) - value(gradient, at: here)) < 0.0001)
    }

    @Test("From nothing to a colour there is no grey on the way")
    func transparent() {
        let red = FlowPaint.Tone(red: 1, green: 0, blue: 0, alpha: 1)
        let gradient = FlowGradient(
            angle: 0, stops: [FlowGradient.Stop(tone: .clear, at: 0), FlowGradient.Stop(tone: red, at: 1)], size: CGSize(width: 1, height: 1)
        )
        #expect(gradient.stops.count > 2)
        #expect(gradient.stops.dropFirst().allSatisfy { $0.tone.red == 1 })
        let half = gradient.stops.first { $0.at == 0.5 }
        #expect(half?.tone.alpha == 0.5)
    }
}
