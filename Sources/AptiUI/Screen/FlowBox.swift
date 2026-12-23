#if canImport(UIKit)
import Apti
import UIKit

/// The box of an element: its fills, bottom to top, inside the border and cut by the corners, and
/// its border.
@MainActor
final class FlowBox {
    /// Under everything the element draws.
    let layer = CALayer()
    let fills = CALayer()
    let border = CAShapeLayer()
    let mask = CAShapeLayer()

    init() {
        layer.addSublayer(fills)
        border.fillRule = .evenOdd
    }

    func update(_ node: FlowNode, size: CGSize, drawing: FlowDrawing, traits: UITraitCollection) {
        let shape = FlowShape(node.radius, isRightToLeft: drawing.isRightToLeft)
        update(
            fill: node.fill, border: node.border, shape: shape, size: size, drawing: drawing, traits: traits
        )
    }

    func update(
        fill: [FlowFill], border look: FlowBorder?, shape: FlowShape, size: CGSize, drawing: FlowDrawing, traits: UITraitCollection
    ) {
        let bounds = CGRect(origin: .zero, size: size)
        let width = look?.width ?? 0
        layer.frame = bounds
        fills.frame = bounds
        // The corners cut the fills, never the children.
        let fitted = shape.fitted(to: size)
        fills.mask = nil
        fills.masksToBounds = true
        fills.cornerRadius = 0
        if let radius = fitted.uniform {
            fills.cornerRadius = radius
        } else {
            mask.frame = bounds
            mask.path = fitted.path(in: bounds)
            fills.mask = mask
        }
        let inside = bounds.insetBy(dx: min(width, size.width / 2), dy: min(width, size.height / 2))
        fills.isHidden = fill.isEmpty
        fills.replaceSublayers(with: fill.compactMap { Self.layer(for: $0, frame: inside, drawing: drawing, traits: traits) })

        guard let look, width > 0 else {
            border.removeFromSuperlayer()
            return
        }
        border.frame = bounds
        border.path = fitted.ring(in: bounds, width: width)
        border.fillColor = drawing.flow.paint(look.color).tone(traits).color.cgColor
        if border.superlayer == nil { layer.addSublayer(border) }
    }

    /// `nil`: a video, which the screen draws, or a picture that is not here yet.
    static func layer(for fill: FlowFill, frame: CGRect, drawing: FlowDrawing, traits: UITraitCollection) -> CALayer? {
        let layer: CALayer
        switch fill {
        case .color(let color):
            layer = CALayer()
            layer.backgroundColor = drawing.flow.paint(color).tone(traits).color.cgColor
        case .gradient(let angle, let stops):
            let look = FlowGradient(
                angle: angle, stops: stops.map { FlowGradient.Stop(tone: drawing.flow.paint($0.color).tone(traits), at: $0.at) },
                size: frame.size
            )
            let gradient = CAGradientLayer()
            gradient.startPoint = look.start
            gradient.endPoint = look.end
            gradient.colors = look.stops.map(\.tone.color.cgColor)
            gradient.locations = look.stops.map { NSNumber(value: $0.at) }
            layer = gradient
        case .image(let asset, let fit):
            guard let picture = drawing.media.picture(asset) else { return nil }
            layer = pictureLayer(picture, fit: fit)
        case .video:
            return nil
        }
        layer.frame = frame
        return layer
    }

    static func pictureLayer(_ picture: FlowMedia.Picture, fit: FlowFit) -> CALayer {
        let layer = CALayer()
        layer.contents = picture.image
        layer.contentsGravity = fit == .cover ? .resizeAspectFill : .resizeAspect
        layer.minificationFilter = .trilinear
        layer.masksToBounds = true
        return layer
    }
}

extension CALayer {
    func replaceSublayers(with layers: [CALayer]) {
        sublayers?.forEach { $0.removeFromSuperlayer() }
        layers.forEach(addSublayer)
    }
}
#endif
