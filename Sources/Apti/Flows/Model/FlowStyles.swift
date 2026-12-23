import Foundation

/// One side of an element: a share of the free room, its content, or points.
package enum FlowSize: Sendable, Equatable {
    case fill
    case hug
    case fixed(Double)
}

/// Points on the four sides, by reading direction. A side not given is 0.
package struct FlowEdges: Sendable, Equatable, Decodable {
    package var top: Double
    package var end: Double
    package var bottom: Double
    package var start: Double

    package static let zero = FlowEdges(top: 0, end: 0, bottom: 0, start: 0)

    package init(top: Double = 0, end: Double = 0, bottom: Double = 0, start: Double = 0) {
        self.top = top
        self.end = end
        self.bottom = bottom
        self.start = start
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        top = try container.decodeIfPresent(Double.self, forKey: .top) ?? 0
        end = try container.decodeIfPresent(Double.self, forKey: .end) ?? 0
        bottom = try container.decodeIfPresent(Double.self, forKey: .bottom) ?? 0
        start = try container.decodeIfPresent(Double.self, forKey: .start) ?? 0
    }

    private enum Key: String, CodingKey {
        case top, end, bottom, start
    }
}

package struct FlowCorners: Sendable, Equatable, Decodable {
    package var topStart: Double
    package var topEnd: Double
    package var bottomEnd: Double
    package var bottomStart: Double

    package init(topStart: Double = 0, topEnd: Double = 0, bottomEnd: Double = 0, bottomStart: Double = 0) {
        self.topStart = topStart
        self.topEnd = topEnd
        self.bottomEnd = bottomEnd
        self.bottomStart = bottomStart
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        topStart = try container.decodeIfPresent(Double.self, forKey: .topStart) ?? 0
        topEnd = try container.decodeIfPresent(Double.self, forKey: .topEnd) ?? 0
        bottomEnd = try container.decodeIfPresent(Double.self, forKey: .bottomEnd) ?? 0
        bottomStart = try container.decodeIfPresent(Double.self, forKey: .bottomStart) ?? 0
    }

    private enum Key: String, CodingKey {
        case topStart, topEnd, bottomEnd, bottomStart
    }
}

/// `#rrggbb` with an opacity.
package struct FlowHex: Sendable, Equatable, Decodable {
    package let hex: String
    package let opacity: Double?
}

/// A colour: one of the flow's styles, or a value of its own.
package enum FlowColor: Sendable, Equatable, Decodable {
    case style(String)
    case hex(FlowHex)

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        if let style = try container.decodeIfPresent(String.self, forKey: .style) {
            self = .style(style)
        } else {
            self = .hex(try FlowHex(from: decoder))
        }
    }

    private enum Key: String, CodingKey {
        case style
    }
}

package enum FlowFit: String, Sendable, Decodable {
    case cover
    case contain
}

/// One layer of a fill. Layers draw bottom to top.
package enum FlowFill: Sendable, Equatable, Decodable {
    case color(FlowColor)
    case gradient(angle: Double, stops: [Stop])
    case image(asset: String, fit: FlowFit)
    /// Only a screen has one.
    case video(asset: String, poster: String, loop: Bool)

    package struct Stop: Sendable, Equatable, Decodable {
        package let color: FlowColor
        package let at: Double
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "color":
            self = .color(try container.decode(FlowColor.self, forKey: .color))
        case "gradient":
            self = .gradient(
                angle: try container.decode(Double.self, forKey: .angle),
                stops: try container.decode([Stop].self, forKey: .stops)
            )
        case "image":
            self = .image(
                asset: try container.decode(String.self, forKey: .asset),
                fit: try container.decode(FlowFit.self, forKey: .fit)
            )
        case "video":
            self = .video(
                asset: try container.decode(String.self, forKey: .asset),
                poster: try container.decode(String.self, forKey: .poster),
                loop: try container.decodeIfPresent(Bool.self, forKey: .loop) ?? false
            )
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "an unknown fill")
        }
    }

    private enum Key: String, CodingKey {
        case type, color, angle, stops, asset, fit, poster, loop
    }
}

package struct FlowBorder: Sendable, Equatable, Decodable {
    package let color: FlowColor
    package let width: Double
}

package enum FlowAlignment: String, Sendable, Decodable {
    case start
    case center
    case end
}

/// How a box lays out its children: a flex box that never wraps.
package struct FlowLayout: Sendable, Equatable, Decodable {
    package enum Direction: String, Sendable, Decodable {
        case vertical
        case horizontal
    }

    package enum Gap: Sendable, Equatable {
        case points(Double)
        /// The free room is shared between the children, none at the ends.
        case between
    }

    package let direction: Direction
    package let alignH: FlowAlignment
    package let alignV: FlowAlignment
    package let gap: Gap

    package init(direction: Direction, alignH: FlowAlignment, alignV: FlowAlignment, gap: Gap) {
        self.direction = direction
        self.alignH = alignH
        self.alignV = alignV
        self.gap = gap
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        direction = try container.decode(Direction.self, forKey: .direction)
        alignH = try container.decode(FlowAlignment.self, forKey: .alignH)
        alignV = try container.decode(FlowAlignment.self, forKey: .alignV)
        if let points = try? container.decode(Double.self, forKey: .gap) {
            gap = .points(points)
        } else {
            gap = .between
        }
    }

    private enum Key: String, CodingKey {
        case direction, alignH, alignV, gap
    }
}

package enum FlowPosition: Sendable, Equatable, Decodable {
    /// Offsets from the edges of the box it is placed in; a missing one is not set.
    package struct Offsets: Sendable, Equatable, Decodable {
        package let top: Double?
        package let end: Double?
        package let bottom: Double?
        package let start: Double?
        package let z: Int?
    }

    case relative
    /// In the nearest stack, tile or footer.
    case absolute(Offsets)
    /// Against the screen, above its body and footer.
    case fixed(Offsets)

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        switch try container.decode(String.self, forKey: .type) {
        case "absolute":
            self = .absolute(try Offsets(from: decoder))
        case "fixed":
            self = .fixed(try Offsets(from: decoder))
        default:
            self = .relative
        }
    }

    private enum Key: String, CodingKey {
        case type
    }
}

/// A text's own font. `lineHeight` is a multiple of `size`; `letterSpacing` is points at 100 % text size.
package struct FlowFont: Sendable, Equatable, Decodable {
    package let family: String?
    package let size: Double
    package let weight: Int
    package let lineHeight: Double?
    package let letterSpacing: Double?
}

/// The look of a tile and of what is in it while the tile is selected, laid over the usual one field by field.
package struct FlowSelectedLook: Sendable, Equatable, Decodable {
    package let fill: [FlowFill]?
    package let border: FlowBorder?
    package let radius: FlowCorners?
    package let padding: FlowEdges?
    package let opacity: Double?
    package let color: FlowColor?
    package let style: String?
    package let font: FlowFont?

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        fill = try container.decodeIfPresent(Lenient<FlowFill>.self, forKey: .fill)?.members
        border = try container.decodeIfPresent(FlowBorder.self, forKey: .border)
        radius = try container.decodeIfPresent(FlowCorners.self, forKey: .radius)
        padding = try container.decodeIfPresent(FlowEdges.self, forKey: .padding)
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity)
        color = try container.decodeIfPresent(FlowColor.self, forKey: .color)
        style = try container.decodeIfPresent(String.self, forKey: .style)
        font = try container.decodeIfPresent(FlowFont.self, forKey: .font)
    }

    private enum Key: String, CodingKey {
        case fill, border, radius, padding, opacity, color, style, font
    }
}

/// A pulse: the box grows by `scale` percent with a shadow spreading around it, then rests for `delay`.
package struct FlowPulse: Sendable, Equatable, Decodable {
    /// Milliseconds.
    package let duration: Double
    /// Milliseconds between two pulses.
    package let delay: Double
    /// A CSS timing function.
    package let easing: String
    package let scale: Double
    package let shadowSize: Double
    package let shadowColor: FlowColor
}

extension FlowSize: Decodable {
    package init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            self = name == "fill" ? .fill : .hug
        } else {
            let container = try decoder.container(keyedBy: Key.self)
            self = .fixed(try container.decode(Double.self, forKey: .fixed))
        }
    }

    private enum Key: String, CodingKey {
        case fixed
    }
}
