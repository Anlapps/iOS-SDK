import Foundation

/// A flow as published, schema v2: its screens and everything they name.
/// Read leniently: keys, elements, actions and fills this build does not know are skipped.
package struct FlowDocument: Sendable, Equatable {
    package struct Screen: Sendable, Equatable {
        package enum StatusBar: String, Sendable, Decodable {
            /// Light content, for a dark background.
            case light
            case dark
            case hidden
        }

        package let id: String
        package let fill: [FlowFill]
        package let layout: FlowLayout
        package let padding: FlowEdges
        package let scrollable: Bool
        package let safeArea: Bool
        package let statusBar: StatusBar
        /// The store products the screen names.
        package let products: [String]
        package let children: [FlowElement]
        package let footer: FlowElement?
    }

    package struct Group: Sendable, Equatable, Decodable {
        package let id: String
        package let kind: String

        package var isProduct: Bool { kind == "product" }
        package var isOption: Bool { kind == "option" }
    }

    package struct ColorStyle: Sendable, Equatable, Decodable {
        package let id: String
        package let light: FlowHex
        package let dark: FlowHex
    }

    package struct TextStyle: Sendable, Equatable, Decodable {
        package let id: String
        package let family: String?
        package let size: Double
        package let weight: Int
        package let lineHeight: Double?
        package let letterSpacing: Double?
    }

    package struct FontEntry: Sendable, Equatable, Decodable {
        package let family: String
        /// `system`, `app` (the app ships it) or `apti` (a file of the flow).
        package let source: String
        package let asset: String?
    }

    package struct Icon: Sendable, Equatable, Decodable {
        package struct Path: Sendable, Equatable, Decodable {
            package let d: String
            package let opacity: Double?
        }

        package let viewBox: String
        package let paths: [Path]
    }

    package let start: String
    package let screens: [Screen]
    package let groups: [Group]
    package let colors: [String: ColorStyle]
    package let textStyles: [String: TextStyle]
    package let fonts: [FontEntry]
    package let variables: [String: FlowValue]
    package let icons: [String: Icon]
    /// Text key → locale → ICU message.
    package let translations: [String: [String: String]]
    package let defaultLocale: String
    package let locales: [String]
}

extension FlowDocument {
    package func screen(_ id: String) -> Screen? {
        screens.first { $0.id == id }
    }

    /// Every element of every screen, in screens order: depth first, the body before the footer.
    package func forEachElement(_ visit: (FlowElement) -> Void) {
        for screen in screens {
            screen.forEachElement(visit)
        }
    }

    /// Every store product the flow names, each once, in screens order: the screens' lists, the
    /// tiles, the texts, the purchases, the selections and the conditions.
    package var productIds: [String] {
        let productGroups = Set(groups.filter(\.isProduct).map(\.id))
        var found: [String] = []
        var seen = Set<String>()
        func note(_ id: String) {
            if seen.insert(id).inserted { found.append(id) }
        }
        func note(_ ref: FlowProductRef) {
            if case .id(let id) = ref { note(id) }
        }
        func note(_ condition: FlowCondition) {
            switch condition {
            case .all(let parts), .any(let parts):
                parts.forEach(note)
            case .compare(.fact(let product, _), _):
                note(product)
            case .compare(.variable(let name), let comparison) where productGroups.contains(name):
                switch comparison {
                case .equals(let value), .differs(let value):
                    value.string.map(note)
                case .isIn(let values):
                    values.compactMap(\.string).forEach(note)
                }
            case .compare, .unknown:
                break
            }
        }
        for screen in screens {
            screen.products.forEach(note)
            screen.forEachElement { element in
                if case .product(let id, _, _, _, _) = element.kind { note(id) }
                if case .text(let text) = element.kind {
                    text.product.map(note)
                    if case .cases(let cases, _) = text.content { cases.forEach { note($0.when) } }
                }
                for action in element.onTap {
                    if case .purchase(let product) = action { note(product) }
                    if case .select(let group, let value) = action, productGroups.contains(group) { note(value) }
                }
                if case .when(let condition) = element.visible { note(condition) }
            }
        }
        return found
    }

    /// The hashes of the files a flow draws with, by kind.
    package var assetHashes: (images: Set<String>, videos: Set<String>, fonts: Set<String>) {
        var images = Set<String>()
        var videos = Set<String>()
        func note(_ fills: [FlowFill]) {
            for fill in fills {
                switch fill {
                case .image(let asset, _):
                    images.insert(asset)
                case .video(let asset, let poster, _):
                    videos.insert(asset)
                    images.insert(poster)
                case .color, .gradient:
                    break
                }
            }
        }
        for screen in screens {
            note(screen.fill)
            screen.forEachElement { element in
                if case .image(let asset, _) = element.kind { images.insert(asset) }
                note(element.fill ?? [])
                note(element.selected?.fill ?? [])
            }
        }
        return (images, videos, Set(fonts.compactMap { $0.source == "apti" ? $0.asset : nil }))
    }
}

extension FlowDocument.Screen {
    package func forEachElement(_ visit: (FlowElement) -> Void) {
        func walk(_ element: FlowElement) {
            visit(element)
            element.children.forEach(walk)
        }
        children.forEach(walk)
        footer.map(walk)
    }
}

extension FlowDocument: Decodable {
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        guard try container.decode(Int.self, forKey: .schemaVersion) == 2 else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion, in: container, debugDescription: "not a schema v2 flow"
            )
        }
        start = try container.decode(String.self, forKey: .start)
        screens = try container.decode([Screen].self, forKey: .screens)
        groups = try container.decodeIfPresent([Group].self, forKey: .groups) ?? []
        variables = try container.decodeIfPresent([String: FlowValue].self, forKey: .variables) ?? [:]
        icons = try container.decodeIfPresent([String: Icon].self, forKey: .icons) ?? [:]
        translations = try container.decode([String: [String: String]].self, forKey: .translations)

        let styles = try container.nestedContainer(keyedBy: Key.self, forKey: .styles)
        colors = Dictionary(
            try styles.decodeIfPresent([ColorStyle].self, forKey: .colors)?.map { ($0.id, $0) } ?? [],
            uniquingKeysWith: { first, _ in first }
        )
        textStyles = Dictionary(
            try styles.decodeIfPresent([TextStyle].self, forKey: .text)?.map { ($0.id, $0) } ?? [],
            uniquingKeysWith: { first, _ in first }
        )
        fonts = try styles.decodeIfPresent([FontEntry].self, forKey: .fonts) ?? []

        let locales = try container.nestedContainer(keyedBy: Key.self, forKey: .locales)
        defaultLocale = try locales.decode(String.self, forKey: .default)
        self.locales = try locales.decodeIfPresent([String].self, forKey: .list) ?? [defaultLocale]

        guard screens.contains(where: { $0.id == start }) else {
            throw DecodingError.dataCorruptedError(
                forKey: .start, in: container, debugDescription: "the start screen is not in the flow"
            )
        }
    }

    private enum Key: String, CodingKey {
        case schemaVersion, start, screens, groups, styles, variables, icons, translations, locales
        case colors, text, fonts, `default`, list
    }
}

extension FlowDocument.Screen: Decodable {
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        id = try container.decode(String.self, forKey: .id)
        fill = try container.decodeIfPresent(Lenient<FlowFill>.self, forKey: .fill)?.members ?? []
        layout = try container.decode(FlowLayout.self, forKey: .layout)
        padding = try container.decodeIfPresent(FlowEdges.self, forKey: .padding) ?? .zero
        scrollable = try container.decodeIfPresent(Bool.self, forKey: .scrollable) ?? true
        safeArea = try container.decodeIfPresent(Bool.self, forKey: .safeArea) ?? true
        statusBar = (try? container.decodeIfPresent(StatusBar.self, forKey: .statusBar)) ?? .dark
        products = try container.decodeIfPresent([String].self, forKey: .products) ?? []
        children = try container.decode(Lenient<FlowElement>.self, forKey: .children).members
        footer = try container.decodeIfPresent(FlowElement.self, forKey: .footer)
    }

    private enum Key: String, CodingKey {
        case id, fill, layout, padding, scrollable, safeArea, statusBar, products, children, footer
    }
}
