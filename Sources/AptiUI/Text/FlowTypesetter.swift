import Apti
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Lays out and draws texts with the web's line boxes: a line breaks only where the language lets
/// it, every line is `lineHeight` sizes tall, and the letters stand in the middle of it.
final class FlowTypesetter {
    let fonts: FlowFontBook

    init(fonts: FlowFontBook) {
        self.fonts = fonts
    }

    /// - Parameter width: where lines break; `nil`: only at the text's own breaks.
    func layout(_ text: FlowTextBlock, width: Double?, color: PlatformColor = .black, isRightToLeft: Bool = false) -> FlowTextLayout {
        let font = fonts.font(text.type)
        let attributes = attributes(text.type, font: font, color: color, isRightToLeft: isRightToLeft)
        var lines: [FlowTextLayout.Line] = []
        let limit = text.maxLines ?? .max
        for paragraph in Self.paragraphs(text.string) {
            guard lines.count < limit else { break }
            lines += breakLines(
                NSAttributedString(string: paragraph, attributes: attributes), width: width, limit: limit - lines.count
            )
        }
        // More text than lines: the last one says so.
        if let limit = text.maxLines, lines.count == limit, let last = lines.last {
            let isCut = last.isCut || Self.paragraphs(text.string).count > lines.filter(\.endsParagraph).count
            if isCut { lines[lines.count - 1] = truncated(last, width: width, attributes: attributes) }
        }
        let natural = Double(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        return FlowTextLayout(
            lines: lines, lineHeight: text.type.lineHeight.map { $0 * text.type.size } ?? natural.rounded(),
            font: font, color: color, align: text.align, decoration: text.decoration, isRightToLeft: isRightToLeft
        )
    }

    /// The widest piece between two places where a line may break.
    func minimumWidth(_ text: FlowTextBlock) -> Double {
        let attributes = attributes(text.type, font: fonts.font(text.type), color: .black, isRightToLeft: false)
        var widest = 0.0
        for paragraph in Self.paragraphs(text.string) {
            let string = paragraph as NSString
            var start = 0
            for end in Self.breaks(paragraph) {
                let piece = string.substring(with: NSRange(location: start, length: end - start))
                widest = max(widest, Self.width(CTLineCreateWithAttributedString(NSAttributedString(string: piece, attributes: attributes))))
                start = end
            }
        }
        return widest
    }

    func attributes(_ type: FlowType, font: PlatformFont, color: PlatformColor, isRightToLeft: Bool) -> [NSAttributedString.Key: Any] {
        var direction = isRightToLeft ? CTWritingDirection.rightToLeft : .leftToRight
        let paragraph = withUnsafeBytes(of: &direction) { bytes in
            // The style copies the value while it is made.
            var setting = CTParagraphStyleSetting(
                spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size, value: bytes.baseAddress!
            )
            return CTParagraphStyleCreate(&setting, 1)
        }
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph
        ]
        if type.letterSpacing != 0 { attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = type.letterSpacing }
        return attributes
    }
}

private extension FlowTypesetter {
    /// A line break at the very end opens no line of its own.
    static func paragraphs(_ string: String) -> [String] {
        guard !string.isEmpty else { return [] }
        var paragraphs = string.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if paragraphs.last?.isEmpty == true { paragraphs.removeLast() }
        return paragraphs
    }

    /// The ends of the pieces a line may break after, in UTF-16 units, the end of the text last.
    static func breaks(_ string: String) -> [Int] {
        let length = (string as NSString).length
        guard length > 0,
              let tokenizer = CFStringTokenizerCreate(
                  nil, string as CFString, CFRange(location: 0, length: length), kCFStringTokenizerUnitLineBreak, nil
              )
        else { return [] }
        var ends = Set([length])
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            ends.insert(range.location + range.length)
        }
        // As browsers do, and the Unicode rules do not: a space is always a place to break, so
        // "$4.99 / week" may go on after the price.
        let units = Array(string.utf16)
        for index in units.indices.dropFirst() where Self.isSpace(units[index - 1]) && !Self.isSpace(units[index]) {
            ends.insert(index)
        }
        return ends.sorted()
    }

    /// Without the spaces at its end, which hang outside the line.
    static func width(_ line: CTLine) -> Double {
        CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
    }

    func breakLines(_ paragraph: NSAttributedString, width: Double?, limit: Int) -> [FlowTextLayout.Line] {
        let whole = CTLineCreateWithAttributedString(paragraph)
        let fullWidth = Self.width(whole)
        // A hair wider: a text as wide as its box must not break for a rounding.
        guard let width, paragraph.length > 0, fullWidth > width + Self.slack else {
            return [FlowTextLayout.Line(line: whole, width: fullWidth, rest: paragraph, endsParagraph: true)]
        }
        let typesetter = CTTypesetterCreateWithAttributedString(paragraph)
        let ends = Self.breaks(paragraph.string)
        var lines: [FlowTextLayout.Line] = []
        var start = 0
        var index = 0
        while start < paragraph.length, index < ends.count, lines.count < limit {
            // As many pieces as fit; a piece wider than the line stands out of it, alone.
            var end = ends[index]
            index += 1
            var line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: end - start))
            while index < ends.count {
                let longer = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: ends[index] - start))
                guard Self.width(longer) <= width + Self.slack else { break }
                line = longer
                end = ends[index]
                index += 1
            }
            lines.append(FlowTextLayout.Line(
                line: line, width: Self.width(line),
                rest: paragraph.attributedSubstring(from: NSRange(location: start, length: paragraph.length - start)),
                endsParagraph: end == paragraph.length
            ))
            start = end
        }
        return lines
    }

    func truncated(_ line: FlowTextLayout.Line, width: Double?, attributes: [NSAttributedString.Key: Any]) -> FlowTextLayout.Line {
        let token = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attributes))
        let rest = NSMutableAttributedString(attributedString: line.rest)
        // The paragraph fits, but more of them follow: the sign goes after it.
        if line.endsParagraph { rest.append(NSAttributedString(string: "\u{2026}", attributes: attributes)) }
        let long = CTLineCreateWithAttributedString(rest)
        guard let width, let cut = CTLineCreateTruncatedLine(long, width + Self.slack, .end, token) else { return line }
        return FlowTextLayout.Line(line: cut, width: Self.width(cut), rest: line.rest, endsParagraph: true)
    }

    static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09
    }

    static let slack = 0.02
}

/// A text broken into lines.
struct FlowTextLayout {
    struct Line {
        let line: CTLine
        let width: Double
        /// The paragraph from this line on.
        let rest: NSAttributedString
        let endsParagraph: Bool

        var isCut: Bool { !endsParagraph }
    }

    let lines: [Line]
    let lineHeight: Double
    let font: PlatformFont
    let color: PlatformColor
    let align: FlowAlignment
    let decoration: FlowElement.Decoration?
    let isRightToLeft: Bool

    var size: CGSize {
        CGSize(width: lines.map(\.width).max() ?? 0, height: lineHeight * Double(lines.count))
    }

    /// Draws in a box, in a context whose y goes down.
    func draw(in box: CGRect, context: CGContext) {
        let ascent = Double(CTFontGetAscent(font))
        let descent = Double(CTFontGetDescent(font))
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (index, line) in lines.enumerated() {
            let baseline = Double(box.minY) + lineHeight * Double(index) + (lineHeight - ascent - descent) / 2 + ascent
            let x = Double(box.minX) + offset(of: line, in: Double(box.width))
            context.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(line.line, context)
            decorate(line, x: x, baseline: baseline, context: context)
        }
        context.restoreGState()
    }
}

private extension FlowTextLayout {
    /// A line wider than its box stands out at its end, as on the web.
    func offset(of line: Line, in width: Double) -> Double {
        let free = width - line.width
        guard free > 0 else { return isRightToLeft ? free : 0 }
        switch align {
        case .start: return isRightToLeft ? free : 0
        case .center: return free / 2
        case .end: return isRightToLeft ? 0 : free
        }
    }

    func decorate(_ line: Line, x: Double, baseline: Double, context: CGContext) {
        guard let decoration else { return }
        let thickness = max(Double(CTFontGetUnderlineThickness(font)), 1)
        let y: Double
        switch decoration {
        case .underline: y = baseline - Double(CTFontGetUnderlinePosition(font))
        case .strikethrough: y = baseline - Double(CTFontGetXHeight(font)) / 2 - thickness / 2
        }
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: x, y: y, width: line.width, height: thickness))
    }
}

/// Measures with the fonts of the flow and the images already loaded, and remembers.
final class FlowMeasurer: FlowMeasuring {
    let typesetter: FlowTypesetter
    var imageSizes: [String: CGSize]
    var texts: [TextKey: CGSize] = [:]
    var minimums: [FlowTextBlock: Double] = [:]

    init(typesetter: FlowTypesetter, imageSizes: [String: CGSize] = [:]) {
        self.typesetter = typesetter
        self.imageSizes = imageSizes
    }

    struct TextKey: Hashable {
        let text: FlowTextBlock
        let width: Double?
    }

    func size(of text: FlowTextBlock, width: Double?) -> CGSize {
        let key = TextKey(text: text, width: width)
        if let known = texts[key] { return known }
        let size = typesetter.layout(text, width: width).size
        texts[key] = size
        return size
    }

    func minimumWidth(of text: FlowTextBlock) -> Double {
        if let known = minimums[text] { return known }
        let width = typesetter.minimumWidth(text)
        minimums[text] = width
        return width
    }

    func size(of input: FlowInputBlock) -> CGSize {
        let line = FlowTextBlock(
            string: input.placeholder.isEmpty ? "M" : input.placeholder, type: input.type, color: input.color,
            align: .start, maxLines: 1, decoration: nil
        )
        let size = size(of: line, width: nil)
        return CGSize(width: max(size.width, Self.leastInputWidth), height: size.height)
    }

    func size(ofImage asset: String) -> CGSize? {
        imageSizes[asset]
    }
}

private extension FlowMeasurer {
    static let leastInputWidth: CGFloat = 150
}
