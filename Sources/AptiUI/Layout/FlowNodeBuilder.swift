import Apti
import Foundation

/// Turns a screen of the document and the values of the moment into what is drawn.
struct FlowNodeBuilder {
    /// The user's text size is followed between these.
    static let textScales = 0.5...2.0

    let flow: FlowDocument
    let texts: FlowTexts
    let scope: FlowScope
    let textScale: Double

    init(flow: FlowDocument, texts: FlowTexts, scope: FlowScope, textScale: Double) {
        self.flow = flow
        self.texts = texts
        self.scope = scope
        self.textScale = min(max(textScale, Self.textScales.lowerBound), Self.textScales.upperBound)
    }

    func screen(_ screen: FlowDocument.Screen) -> FlowScreenNode {
        var fixed: [FlowNode] = []
        let place = Place(isSelected: false, tile: nil)
        let children = screen.children.compactMap { node($0, in: place, fixed: &fixed) }
        let footer = screen.footer.flatMap { node($0, in: place, fixed: &fixed) }
        return FlowScreenNode(
            id: screen.id,
            body: FlowNode(
                id: "screen:\(screen.id)", width: .fill, height: .fill, margin: .zero, padding: screen.padding, position: .relative,
                fill: [], border: nil, radius: nil, opacity: 1, animation: nil, acts: false, isChosen: nil,
                purpose: nil, content: .stack(screen.layout), children: children
            ),
            footer: footer, fixed: fixed, fill: screen.fill, isScrollable: screen.scrollable,
            usesSafeArea: screen.safeArea, statusBar: screen.statusBar
        )
    }
}

private extension FlowNodeBuilder {
    /// Where an element stands: in a selected tile or not, and the product of its tile.
    struct Place {
        let isSelected: Bool
        let tile: String?
    }

    /// `nil`: not drawn here. A `fixed` element is noted aside, with the place it stands in.
    func node(_ element: FlowElement, in place: Place, fixed: inout [FlowNode]) -> FlowNode? {
        guard scope.draws(element) else { return nil }
        let isChosen = scope.isChosen(element)
        let isSelected = place.isSelected || isChosen
        let look = isSelected ? element.selected : nil
        var tile = place.tile
        if case .product(let id, _, _, _, _) = element.kind { tile = id }
        let inner = Place(isSelected: isSelected, tile: tile)
        // The element first, then what is in it: the order they are drawn in over the screen.
        let index = fixed.count
        var deeper: [FlowNode] = []
        let node = FlowNode(
            id: element.id, width: element.width, height: element.height, margin: element.margin,
            padding: look?.padding ?? element.padding ?? .zero, position: element.position,
            fill: look?.fill ?? element.fill ?? [], border: look?.border ?? element.border,
            radius: look?.radius ?? element.radius, opacity: look?.opacity ?? element.opacity ?? 1,
            animation: element.animation, acts: element.acts, isChosen: element.tile == nil ? nil : isChosen,
            purpose: purpose(of: element), content: content(of: element, look: look, tile: place.tile),
            children: element.children.compactMap { self.node($0, in: inner, fixed: &deeper) }
        )
        fixed.append(contentsOf: deeper)
        guard element.isFixed else { return node }
        fixed.insert(node, at: index)
        return nil
    }

    func purpose(of element: FlowElement) -> FlowNode.Purpose? {
        for action in element.onTap {
            switch action {
            case .close: return .close
            case .back: return .back
            case .restore: return .restore
            default: continue
            }
        }
        return nil
    }

    func content(of element: FlowElement, look: FlowSelectedLook?, tile: String?) -> FlowNode.Content {
        switch element.kind {
        case .stack(let layout, _), .footer(let layout, _),
             .product(_, _, _, let layout, _), .option(_, _, _, let layout, _):
            return .stack(layout)
        case .text(let text):
            return .text(FlowTextBlock(
                string: texts.text(of: text, in: scope, tile: tile),
                type: type(style: look?.style ?? text.style, font: look?.font ?? text.font),
                color: (look?.color ?? text.color).map(flow.paint) ?? .ink,
                align: text.align ?? .start, maxLines: text.maxLines, decoration: text.decoration
            ))
        case .image(let asset, let fit):
            return .image(asset: asset, fit: fit)
        case .icon(let name, let size, let color):
            return .icon(name: name, size: size, color: (look?.color ?? color).map(flow.paint) ?? .ink)
        case .input(let input):
            return .input(FlowInputBlock(
                value: scope.values[input.variable]?.text ?? "",
                placeholder: input.placeholder.map { texts.text($0, in: scope, product: tile) } ?? "",
                keyboard: input.keyboard,
                type: type(style: look?.style ?? input.style, font: look?.font ?? input.font),
                color: (look?.color ?? input.color).map(flow.paint) ?? .ink
            ))
        case .carousel(let carousel):
            return .carousel(carousel)
        }
    }

    /// The type style, with the element's own font over it field by field. Without either, 16 points
    /// as on the web.
    func type(style: String?, font: FlowFont?) -> FlowType {
        let base = style.flatMap { flow.textStyles[$0] }
        return FlowType(
            family: font?.family ?? base?.family,
            size: (font?.size ?? base?.size ?? 16) * textScale,
            weight: font?.weight ?? base?.weight ?? 400,
            lineHeight: font?.lineHeight ?? base?.lineHeight,
            letterSpacing: (font?.letterSpacing ?? base?.letterSpacing ?? 0) * textScale
        )
    }
}

extension FlowDocument {
    /// A colour that names a style takes it from the flow; a style that does not exist is transparent.
    func paint(_ color: FlowColor) -> FlowPaint {
        switch color {
        case .style(let id):
            guard let style = colors[id] else { return .clear }
            return FlowPaint(light: FlowPaint.Tone(style.light), dark: FlowPaint.Tone(style.dark))
        case .hex(let hex):
            return FlowPaint(light: FlowPaint.Tone(hex), dark: FlowPaint.Tone(hex))
        }
    }
}
