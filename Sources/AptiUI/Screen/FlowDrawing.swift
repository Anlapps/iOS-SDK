#if canImport(UIKit)
import Apti
import UIKit

/// What the views of one flow draw with, and where they report.
@MainActor
final class FlowDrawing {
    let flow: FlowDocument
    let texts: FlowTexts
    let measurer: FlowMeasurer
    let media: FlowMedia
    let isRightToLeft: Bool
    var scale: CGFloat = 3
    /// The element that buys or restores now.
    var running: String?
    var onTap: (String) -> Void = { _ in }
    var onInput: (String, String) -> Void = { _, _ in }
    var icons: [String: FlowIcon] = [:]

    init(flow: FlowDocument, texts: FlowTexts, fonts: FlowFontBook, media: FlowMedia) {
        self.flow = flow
        self.texts = texts
        self.media = media
        measurer = FlowMeasurer(typesetter: FlowTypesetter(fonts: fonts))
        isRightToLeft = texts.isRightToLeft
    }

    var typesetter: FlowTypesetter { measurer.typesetter }

    /// The box on whole pixels: a box between two pixels is a blurred one.
    func snap(_ rect: CGRect) -> CGRect {
        func round(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let (left, top) = (round(rect.minX), round(rect.minY))
        return CGRect(x: left, y: top, width: round(rect.maxX) - left, height: round(rect.maxY) - top)
    }

    func icon(_ name: String) -> FlowIcon? {
        if let known = icons[name] { return known }
        guard let icon = flow.icons[name].flatMap(FlowIcon.init) else { return nil }
        icons[name] = icon
        return icon
    }
}

struct FlowIcon {
    let viewBox: CGRect
    let paths: [(path: CGPath, opacity: Double)]

    init?(_ icon: FlowDocument.Icon) {
        let numbers = icon.viewBox.split { $0 == " " || $0 == "," }.compactMap { Double($0) }
        guard numbers.count == 4, numbers[2] > 0, numbers[3] > 0 else { return nil }
        viewBox = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        paths = icon.paths.map { (SVGPathReader.path($0.d), $0.opacity ?? 1) }
    }

    /// The whole icon in a box, in its middle.
    func transform(into box: CGRect) -> CGAffineTransform {
        let scale = min(box.width / viewBox.width, box.height / viewBox.height)
        return CGAffineTransform(translationX: box.midX, y: box.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -viewBox.midX, y: -viewBox.midY)
    }
}

extension FlowPaint {
    /// Follows the light and the dark mode.
    var color: UIColor {
        let paint = self
        return UIColor { ($0.userInterfaceStyle == .dark ? paint.dark : paint.light).color }
    }

    func tone(_ traits: UITraitCollection) -> Tone {
        traits.userInterfaceStyle == .dark ? dark : light
    }
}

extension FlowPaint.Tone {
    var color: UIColor { UIColor(red: red, green: green, blue: blue, alpha: alpha) }
}
#endif
