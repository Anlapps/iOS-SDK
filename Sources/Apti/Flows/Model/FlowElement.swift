import Foundation

/// A store product id, or the selection of a group.
package enum FlowProductRef: Sendable, Equatable, Decodable {
    case id(String)
    case selected(group: String)

    package init(from decoder: Decoder) throws {
        if let id = try? decoder.singleValueContainer().decode(String.self) {
            self = .id(id)
        } else {
            let container = try decoder.container(keyedBy: Key.self)
            self = .selected(group: try container.decode(String.self, forKey: .selected))
        }
    }

    private enum Key: String, CodingKey {
        case selected
    }
}

package indirect enum FlowCondition: Sendable, Equatable, Decodable {
    package enum Left: Sendable, Equatable {
        case variable(String)
        case fact(product: FlowProductRef, name: String)
    }

    package enum Operator: Sendable, Equatable {
        case equals(FlowValue)
        case differs(FlowValue)
        case isIn([FlowValue])
    }

    case all([FlowCondition])
    case any([FlowCondition])
    case compare(Left, Operator)
    /// A condition of a newer schema: it does not hold.
    case unknown

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        if container.contains(.all) {
            self = .all(try container.decode([FlowCondition].self, forKey: .all))
            return
        }
        if container.contains(.any) {
            self = .any(try container.decode([FlowCondition].self, forKey: .any))
            return
        }
        guard let left = try? container.decode(LeftSide.self, forKey: .left),
              let name = try? container.decode(String.self, forKey: .op)
        else {
            self = .unknown
            return
        }
        switch name {
        case "eq":
            self = .compare(left.value, .equals(try container.decode(FlowValue.self, forKey: .right)))
        case "ne":
            self = .compare(left.value, .differs(try container.decode(FlowValue.self, forKey: .right)))
        case "in":
            self = .compare(left.value, .isIn(try container.decode([FlowValue].self, forKey: .right)))
        default:
            self = .unknown
        }
    }

    private enum Key: String, CodingKey {
        case all, any, left, op, right
    }

    private struct LeftSide: Decodable {
        let value: Left

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Key.self)
            if let variable = try container.decodeIfPresent(String.self, forKey: .variable) {
                value = .variable(variable)
            } else {
                value = .fact(
                    product: try container.decode(FlowProductRef.self, forKey: .product),
                    name: try container.decode(String.self, forKey: .fact)
                )
            }
        }

        enum Key: String, CodingKey {
            case variable, product, fact
        }
    }
}

package enum FlowAction: Sendable, Equatable, Decodable {
    case goTo(screen: String)
    case back
    case next
    case close
    case purchase(FlowProductRef)
    case restore
    /// A text key: the address may differ by language.
    case openURL(text: String)
    case select(group: String, value: String)
    case setVariable(name: String, value: FlowValue)

    /// The action's name in the flow and in events.
    package var name: String {
        switch self {
        case .goTo: return "go_to"
        case .back: return "back"
        case .next: return "next"
        case .close: return "close"
        case .purchase: return "purchase"
        case .restore: return "restore"
        case .openURL: return "open_url"
        case .select: return "select"
        case .setVariable: return "set_variable"
        }
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        switch try container.decode(String.self, forKey: .do) {
        case "go_to":
            self = .goTo(screen: try container.decode(String.self, forKey: .screen))
        case "back":
            self = .back
        case "next":
            self = .next
        case "close":
            self = .close
        case "purchase":
            self = .purchase(try container.decode(FlowProductRef.self, forKey: .product))
        case "restore":
            self = .restore
        case "open_url":
            self = .openURL(text: try container.decode(String.self, forKey: .url))
        case "select":
            self = .select(
                group: try container.decode(String.self, forKey: .group),
                value: try container.decode(String.self, forKey: .value)
            )
        case "set_variable":
            self = .setVariable(
                name: try container.decode(String.self, forKey: .variable),
                value: try container.decode(FlowValue.self, forKey: .value)
            )
        default:
            throw DecodingError.dataCorruptedError(forKey: .do, in: container, debugDescription: "an unknown action")
        }
    }

    private enum Key: String, CodingKey {
        case `do`, screen, product, url, group, value, variable
    }
}

/// Which text an element shows: one key, or the first case that holds.
package enum FlowTextContent: Sendable, Equatable, Decodable {
    package struct Case: Sendable, Equatable, Decodable {
        package let when: FlowCondition
        package let text: String
    }

    case text(String)
    case cases([Case], otherwise: String)

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        if let text = try container.decodeIfPresent(String.self, forKey: .text) {
            self = .text(text)
        } else {
            self = .cases(
                try container.decode([Case].self, forKey: .switch),
                otherwise: try container.decode(String.self, forKey: .otherwise)
            )
        }
    }

    private enum Key: String, CodingKey {
        case text, `switch`, otherwise
    }
}

/// An element of a screen: what every kind has, and what its kind adds.
package struct FlowElement: Sendable, Equatable {
    package enum Visibility: Sendable, Equatable {
        case always
        case never
        case when(FlowCondition)
    }

    package struct Text: Sendable, Equatable {
        package let content: FlowTextContent
        package let product: FlowProductRef?
        package let style: String?
        package let font: FlowFont?
        package let color: FlowColor?
        package let align: FlowAlignment?
        package let maxLines: Int?
        package let decoration: Decoration?
    }

    package enum Decoration: String, Sendable, Decodable {
        case underline
        case strikethrough
    }

    package struct Input: Sendable, Equatable {
        package let variable: String
        package let placeholder: String?
        package let keyboard: Keyboard
        package let style: String?
        package let font: FlowFont?
        package let color: FlowColor?
    }

    package enum Keyboard: String, Sendable, Decodable {
        case text
        case email
        case number
    }

    package struct Carousel: Sendable, Equatable {
        package let slideWidth: FlowSize
        package let slideHeight: FlowSize
        package let gap: Double
        package let autoScroll: AutoScroll?
        package let dots: Dots?
        package let children: [FlowElement]
    }

    /// Slide by slide, as Adapty's: each slide stays `delay`, and the transition to the next takes
    /// `duration`, both in milliseconds. After the last slide the first one comes again, forward.
    package struct AutoScroll: Sendable, Equatable, Decodable {
        package let duration: Double
        package let delay: Double
        package let easing: String
    }

    /// One dot a slide, in a row under the slides: `size` across, `gap` apart, `padding` below them.
    package struct Dots: Sendable, Equatable, Decodable {
        package let size: Double
        package let gap: Double
        package let padding: Double
        package let color: FlowColor
        package let activeColor: FlowColor

        /// The room the row takes under the slides, in the carousel's height.
        package var height: Double { padding + size }
    }

    package indirect enum Kind: Sendable, Equatable {
        case stack(FlowLayout, [FlowElement])
        /// A screen's footer: a stack pinned under the body.
        case footer(FlowLayout, [FlowElement])
        case product(id: String, group: String, isDefault: Bool, FlowLayout, [FlowElement])
        case option(value: String, group: String, isDefault: Bool, FlowLayout, [FlowElement])
        case text(Text)
        case image(asset: String, fit: FlowFit)
        case icon(name: String, size: Double, color: FlowColor?)
        case input(Input)
        case carousel(Carousel)
    }

    package let id: String
    package let width: FlowSize
    package let height: FlowSize
    package let padding: FlowEdges?
    package let margin: FlowEdges
    package let position: FlowPosition
    package let fill: [FlowFill]?
    package let border: FlowBorder?
    package let radius: FlowCorners?
    package let opacity: Double?
    package let visible: Visibility
    package let onTap: [FlowAction]
    package let selected: FlowSelectedLook?
    package let animation: FlowPulse?
    package let kind: Kind
}

extension FlowElement {
    package var children: [FlowElement] {
        switch kind {
        case .stack(_, let children), .footer(_, let children),
             .product(_, _, _, _, let children), .option(_, _, _, _, let children):
            return children
        case .carousel(let carousel):
            return carousel.children
        case .text, .image, .icon, .input:
            return []
        }
    }

    /// A stack's, tile's or footer's layout.
    package var layout: FlowLayout? {
        switch kind {
        case .stack(let layout, _), .footer(let layout, _),
             .product(_, _, _, let layout, _), .option(_, _, _, let layout, _):
            return layout
        case .carousel, .text, .image, .icon, .input:
            return nil
        }
    }

    /// A `product` or `option` tile: its group and the value it puts there.
    package var tile: (group: String, value: String)? {
        switch kind {
        case .product(let id, let group, _, _, _):
            return (group, id)
        case .option(let value, let group, _, _, _):
            return (group, value)
        default:
            return nil
        }
    }

    package var isFixed: Bool {
        if case .fixed = position { return true }
        return false
    }

    /// Whether a tap on it does something: it has actions, or it is a tile.
    package var acts: Bool {
        !onTap.isEmpty || tile != nil
    }
}

extension FlowElement: Decodable {
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        id = try container.decode(String.self, forKey: .id)
        width = try container.decodeIfPresent(FlowSize.self, forKey: .width) ?? .hug
        height = try container.decodeIfPresent(FlowSize.self, forKey: .height) ?? .hug
        padding = try container.decodeIfPresent(FlowEdges.self, forKey: .padding)
        margin = try container.decodeIfPresent(FlowEdges.self, forKey: .margin) ?? .zero
        position = try container.decodeIfPresent(FlowPosition.self, forKey: .position) ?? .relative
        fill = try container.decodeIfPresent(Lenient<FlowFill>.self, forKey: .fill)?.members
        border = try container.decodeIfPresent(FlowBorder.self, forKey: .border)
        radius = try container.decodeIfPresent(FlowCorners.self, forKey: .radius)
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity)
        onTap = try container.decodeIfPresent(Lenient<FlowAction>.self, forKey: .onTap)?.members ?? []
        selected = try container.decodeIfPresent(FlowSelectedLook.self, forKey: .selected)
        animation = try? container.decodeIfPresent(FlowPulse.self, forKey: .animation)

        if !container.contains(.visible) {
            visible = .always
        } else if let name = try? container.decode(String.self, forKey: .visible) {
            visible = name == "never" ? .never : .always
        } else {
            visible = .when(try container.decode(FlowCondition.self, forKey: .visible))
        }

        func layout() throws -> FlowLayout {
            try container.decode(FlowLayout.self, forKey: .layout)
        }
        func children() throws -> [FlowElement] {
            try container.decode(Lenient<FlowElement>.self, forKey: .children).members
        }
        func isDefault() throws -> Bool {
            try container.decodeIfPresent(Bool.self, forKey: .default) ?? false
        }

        switch try container.decode(String.self, forKey: .type) {
        case "stack":
            kind = .stack(try layout(), try children())
        case "footer":
            kind = .footer(try layout(), try children())
        case "product":
            kind = .product(
                id: try container.decode(String.self, forKey: .product),
                group: try container.decode(String.self, forKey: .group),
                isDefault: try isDefault(), try layout(), try children()
            )
        case "option":
            kind = .option(
                value: try container.decode(String.self, forKey: .value),
                group: try container.decode(String.self, forKey: .group),
                isDefault: try isDefault(), try layout(), try children()
            )
        case "text":
            kind = .text(Text(
                content: try container.decode(FlowTextContent.self, forKey: .content),
                product: try container.decodeIfPresent(FlowProductRef.self, forKey: .product),
                style: try container.decodeIfPresent(String.self, forKey: .style),
                font: try container.decodeIfPresent(FlowFont.self, forKey: .font),
                color: try container.decodeIfPresent(FlowColor.self, forKey: .color),
                align: try container.decodeIfPresent(FlowAlignment.self, forKey: .align),
                maxLines: try container.decodeIfPresent(Int.self, forKey: .maxLines),
                decoration: try? container.decodeIfPresent(Decoration.self, forKey: .decoration)
            ))
        case "image":
            kind = .image(
                asset: try container.decode(String.self, forKey: .asset),
                fit: try container.decode(FlowFit.self, forKey: .fit)
            )
        case "icon":
            kind = .icon(
                name: try container.decode(String.self, forKey: .icon),
                size: try container.decode(Double.self, forKey: .size),
                color: try container.decodeIfPresent(FlowColor.self, forKey: .color)
            )
        case "text_input":
            kind = .input(Input(
                variable: try container.decode(String.self, forKey: .variable),
                placeholder: try container.decodeIfPresent(String.self, forKey: .placeholder),
                keyboard: (try? container.decodeIfPresent(Keyboard.self, forKey: .keyboard)) ?? .text,
                style: try container.decodeIfPresent(String.self, forKey: .style),
                font: try container.decodeIfPresent(FlowFont.self, forKey: .font),
                color: try container.decodeIfPresent(FlowColor.self, forKey: .color)
            ))
        case "carousel":
            let slide = try container.nestedContainer(keyedBy: Key.self, forKey: .slide)
            kind = .carousel(Carousel(
                slideWidth: try slide.decode(FlowSize.self, forKey: .width),
                slideHeight: try slide.decode(FlowSize.self, forKey: .height),
                gap: try container.decode(Double.self, forKey: .gap),
                autoScroll: try? container.decodeIfPresent(AutoScroll.self, forKey: .autoScroll),
                dots: try? container.decodeIfPresent(Dots.self, forKey: .dots),
                children: try children()
            ))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "an unknown element")
        }
    }

    private enum Key: String, CodingKey {
        case type, id, width, height, padding, margin, position, fill, border, radius, opacity, visible, onTap
        case selected, animation, layout, children, product, group, value, content, style, font, color, align
        case maxLines, decoration, asset, fit, icon, size, variable, placeholder, keyboard, slide, gap, autoScroll, dots
        case `default`
    }
}
