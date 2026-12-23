import Apti
import Foundation

/// Where an element is, from the top left corner of what it is drawn in, and what is in it.
struct FlowPlaced: Sendable {
    let node: FlowNode
    var frame: CGRect
    /// The children by the order they are drawn in: later ones over earlier ones.
    var children: [FlowPlaced] = []
    /// A carousel's strip of slides, inside its border and padding.
    var track: FlowTrack?

    /// The room inside the border and the padding, from the element's own corner. RTL swaps the sides.
    func contentRect(isRightToLeft: Bool) -> CGRect {
        let border = node.borderWidth
        let left = border + (isRightToLeft ? node.padding.end : node.padding.start)
        let right = border + (isRightToLeft ? node.padding.start : node.padding.end)
        let top = border + node.padding.top
        return CGRect(
            x: left, y: top, width: max(frame.width - left - right, 0),
            height: max(frame.height - top - border - node.padding.bottom, 0)
        )
    }
}

struct FlowTrack: Sendable {
    /// The strip from the carousel's corner; wider than its box when it scrolls. From the right to
    /// the left it begins at the right.
    var frame: CGRect
    /// Each slide from the strip's corner, with its element placed in it.
    var slides: [(frame: CGRect, child: FlowPlaced)]
}

struct FlowInsets: Sendable, Equatable {
    var top: Double = 0
    var left: Double = 0
    var bottom: Double = 0
    var right: Double = 0

    static let zero = FlowInsets()
}

/// A screen laid out in a window.
struct FlowScreenGeometry: Sendable {
    let screen: FlowScreenNode
    /// The part of the window the body scrolls in.
    let bodyViewport: CGRect
    /// What scrolls: from the viewport's corner, the insets above it and below it included.
    let bodyContent: CGSize
    let body: FlowPlaced
    /// In the window.
    let footer: FlowPlaced?
    /// In the window, by the order they are drawn in.
    let fixed: [FlowPlaced]
}
