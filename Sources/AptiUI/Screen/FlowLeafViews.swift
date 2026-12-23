#if canImport(UIKit)
import Apti
import UIKit

/// A text. The letters may stand out of their box, so the view is larger than it.
final class FlowTextView: UIView {
    var layout: FlowTextLayout?
    /// The text's box in this view.
    var box = CGRect.zero

    init() {
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not made from a file")
    }

    func update(_ text: FlowTextBlock, in room: CGRect, drawing: FlowDrawing) {
        let layout = drawing.typesetter.layout(
            text, width: Double(room.width), color: text.color.tone(traitCollection).color, isRightToLeft: drawing.isRightToLeft
        )
        let out = max(CGFloat(text.type.size) * 0.5, layout.size.width - room.width, layout.size.height - room.height, 2).rounded(.up)
        let place = drawing.snap(room.insetBy(dx: -out, dy: -out))
        self.layout = layout
        frame = place
        box = room.offsetBy(dx: -place.minX, dy: -place.minY)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let layout, let context = UIGraphicsGetCurrentContext() else { return }
        layout.draw(in: box, context: context)
    }
}

/// A picture in its element, cut by the element's corners.
final class FlowPictureView: UIView {
    var picture: CALayer?

    func update(_ asset: String, fit: FlowFit, node: FlowNode, in room: CGRect, size: CGSize, drawing: FlowDrawing) {
        isUserInteractionEnabled = false
        frame = CGRect(origin: .zero, size: size)
        picture?.removeFromSuperlayer()
        picture = nil
        guard let loaded = drawing.media.picture(asset) else { return }
        let picture = FlowBox.pictureLayer(loaded, fit: fit)
        picture.frame = drawing.snap(room)
        layer.addSublayer(picture)
        self.picture = picture
        let shape = FlowShape(node.radius, isRightToLeft: drawing.isRightToLeft).fitted(to: size)
        layer.cornerRadius = 0
        layer.mask = nil
        layer.masksToBounds = false
        if let radius = shape.uniform {
            layer.cornerRadius = radius
            layer.masksToBounds = radius > 0
        } else {
            let mask = CAShapeLayer()
            mask.path = shape.path(in: bounds)
            layer.mask = mask
        }
    }
}

final class FlowIconView: UIView {
    func update(_ name: String, color: FlowPaint, in room: CGRect, drawing: FlowDrawing) {
        isUserInteractionEnabled = false
        frame = CGRect(origin: .zero, size: superview?.bounds.size ?? room.size)
        guard let icon = drawing.icon(name) else {
            layer.replaceSublayers(with: [])
            return
        }
        var transform = icon.transform(into: room)
        let tone = color.tone(traitCollection).color.cgColor
        layer.replaceSublayers(with: icon.paths.map { path, opacity in
            let shape = CAShapeLayer()
            shape.path = path.copy(using: &transform)
            shape.fillColor = tone
            shape.opacity = Float(opacity)
            return shape
        })
    }
}

/// A text the user types: into the flow's variable at every change.
final class FlowInputView: UITextField, UITextFieldDelegate {
    var id = ""
    var drawing: FlowDrawing?

    init() {
        super.init(frame: .zero)
        delegate = self
        borderStyle = .none
        returnKeyType = .done
        addTarget(self, action: #selector(change), for: .editingChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not made from a file")
    }

    func update(_ input: FlowInputBlock, id: String, in room: CGRect, drawing: FlowDrawing) {
        self.id = id
        self.drawing = drawing
        frame = drawing.snap(room)
        // Text the keyboard is still composing is not replaced under it.
        if text != input.value, markedTextRange == nil { text = input.value }
        let color = input.color.color
        font = drawing.typesetter.fonts.font(input.type)
        textColor = color
        tintColor = color
        textAlignment = drawing.isRightToLeft ? .right : .left
        semanticContentAttribute = drawing.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
        attributedPlaceholder = NSAttributedString(
            string: input.placeholder, attributes: [.foregroundColor: color.withAlphaComponent(0.45)]
        )
        accessibilityLabel = input.placeholder
        switch input.keyboard {
        case .text:
            keyboardType = .default
        case .email:
            keyboardType = .emailAddress
            textContentType = .emailAddress
            autocapitalizationType = .none
            autocorrectionType = .no
        case .number:
            keyboardType = .numberPad
        }
        isUserInteractionEnabled = drawing.running == nil
    }

    @objc func change() {
        drawing?.onInput(id, text ?? "")
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        resignFirstResponder()
        return true
    }
}
#endif
