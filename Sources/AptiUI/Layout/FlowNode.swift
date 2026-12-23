import Apti
import Foundation

/// One element as it is drawn now: its look with the `selected` one laid over it, and what is
/// drawn inside. What is not drawn has no node.
struct FlowNode: Sendable {
    enum Content: Sendable {
        case stack(FlowLayout)
        case text(FlowTextBlock)
        case image(asset: String, fit: FlowFit)
        case icon(name: String, size: Double, color: FlowPaint)
        case input(FlowInputBlock)
        case carousel(FlowElement.Carousel)
    }

    /// A button often drawn with no words: a screen reader needs them.
    enum Purpose: Sendable {
        case close
        case back
        case restore
    }

    let id: String
    var width: FlowSize
    var height: FlowSize
    var margin: FlowEdges
    var padding: FlowEdges
    var position: FlowPosition
    var fill: [FlowFill]
    var border: FlowBorder?
    var radius: FlowCorners?
    var opacity: Double
    var animation: FlowPulse?
    /// A tap on it does something.
    var acts: Bool
    /// A tile whose value its group holds; `nil`: not a tile.
    var isChosen: Bool?
    /// What a tap on it is for, when a picture alone may say it.
    var purpose: Purpose?
    var content: Content
    /// Without the `fixed` ones: the screen draws those itself.
    var children: [FlowNode]

    var borderWidth: Double { border?.width ?? 0 }

    /// Something in it acts too, or takes text.
    var holdsActing: Bool {
        children.contains { child in
            if case .input = child.content { return true }
            return child.acts || child.holdsActing
        }
    }

    var z: Int {
        switch position {
        case .relative: return 0
        case .absolute(let offsets), .fixed(let offsets): return offsets.z ?? 0
        }
    }
}

/// A colour with its light and dark values.
struct FlowPaint: Sendable, Hashable {
    struct Tone: Sendable, Hashable {
        let red: Double
        let green: Double
        let blue: Double
        let alpha: Double

        static let clear = Tone(red: 0, green: 0, blue: 0, alpha: 0)
        static let black = Tone(red: 0, green: 0, blue: 0, alpha: 1)
        static let white = Tone(red: 1, green: 1, blue: 1, alpha: 1)

        init(red: Double, green: Double, blue: Double, alpha: Double) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }

        init(_ value: FlowHex) {
            let number = UInt32(value.hex.dropFirst(), radix: 16) ?? 0
            self.init(
                red: Double((number >> 16) & 255) / 255, green: Double((number >> 8) & 255) / 255,
                blue: Double(number & 255) / 255, alpha: value.opacity ?? 1
            )
        }
    }

    let light: Tone
    let dark: Tone

    /// A text or an icon that names no colour.
    static let ink = FlowPaint(light: .black, dark: .white)
    static let clear = FlowPaint(light: .clear, dark: .clear)
}

/// A text ready to be drawn.
struct FlowTextBlock: Sendable, Hashable {
    let string: String
    let type: FlowType
    let color: FlowPaint
    let align: FlowAlignment
    let maxLines: Int?
    let decoration: FlowElement.Decoration?
}

/// A font as the flow gives it, already scaled to the user's text size.
struct FlowType: Sendable, Hashable {
    /// The font's name in the flow; `nil`: the system font.
    let family: String?
    let size: Double
    let weight: Int
    /// A multiple of the size; `nil`: the font's own.
    let lineHeight: Double?
    let letterSpacing: Double
}

struct FlowInputBlock: Sendable, Equatable {
    let value: String
    let placeholder: String
    let keyboard: FlowElement.Keyboard
    let type: FlowType
    let color: FlowPaint
}

/// A screen as it is drawn now.
struct FlowScreenNode: Sendable {
    let id: String
    /// The scrolling part: the screen's own layout and padding.
    let body: FlowNode
    /// Pinned under the body; `nil` also when the footer is `fixed`.
    let footer: FlowNode?
    let fixed: [FlowNode]
    let fill: [FlowFill]
    let isScrollable: Bool
    let usesSafeArea: Bool
    let statusBar: FlowDocument.Screen.StatusBar
}
