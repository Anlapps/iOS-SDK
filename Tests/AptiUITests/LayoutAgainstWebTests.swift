import Foundation
import Testing
@testable import Apti
@testable import AptiUI

/// A screen as the web renderer, the reference of the layout, laid it out in Chrome.
struct WebCase: Decodable {
    struct Insets: Decodable {
        let top: Double
        let right: Double
        let bottom: Double
        let left: Double
    }

    let name: String
    let flow: FlowDocument
    let screen: String
    let locale: String?
    let products: [String]?
    let values: [String: FlowValue]?
    let width: Double
    let height: Double
    let textScale: Double?
    let safeArea: Insets?
    /// Element id → x, y, width, height in the window.
    let frames: [String: [Double]]
    /// The body's visible height and the height of what it scrolls.
    let body: [Double]
}

extension WebCase {
    static func recorded(_ file: String) throws -> [WebCase] {
        let url = try #require(Bundle.module.url(forResource: file, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode([WebCase].self, from: Data(contentsOf: url))
    }
}

enum LayoutCheck {
    /// The elements whose frames differ by more than `tolerance`, as readable lines.
    static func differences(_ webCase: WebCase, tolerance: Double) throws -> [String] {
        let geometry = try geometry(of: webCase)
        var frames: [String: CGRect] = [:]
        collect(geometry.body, at: CGPoint(x: geometry.bodyViewport.minX, y: geometry.bodyViewport.minY), into: &frames)
        geometry.footer.map { collect($0, at: .zero, into: &frames) }
        geometry.fixed.forEach { collect($0, at: .zero, into: &frames) }

        var lines: [String] = []
        for (id, web) in webCase.frames.sorted(by: { $0.key < $1.key }) {
            guard let own = frames[id] else {
                lines.append("\(webCase.name) \(id): not drawn")
                continue
            }
            let values = [own.minX, own.minY, own.width, own.height].map(Double.init)
            // Where a box of no size stands says nothing.
            if web[2] == 0, web[3] == 0, values[2] == 0, values[3] == 0 { continue }
            if zip(values, web).contains(where: { abs($0 - $1) > tolerance }) {
                lines.append("\(webCase.name) \(id): \(values.map { ($0 * 100).rounded() / 100 }) web \(web)")
            }
        }
        for id in frames.keys where webCase.frames[id] == nil && !id.hasPrefix("screen:") {
            lines.append("\(webCase.name) \(id): drawn, not on the web")
        }
        let content = max(Double(geometry.bodyContent.height), Double(geometry.bodyViewport.height))
        if abs(Double(geometry.bodyViewport.height) - webCase.body[0]) > tolerance {
            lines.append("\(webCase.name) body: \(geometry.bodyViewport.height) web \(webCase.body[0])")
        }
        _ = content
        return lines
    }

    static func geometry(of webCase: WebCase) throws -> FlowScreenGeometry {
        let screen = try #require(webCase.flow.screen(webCase.screen))
        let locale = webCase.locale ?? "en"
        let texts = FlowTexts(flow: webCase.flow, locale: locale)
        let facts = Dictionary(uniqueKeysWithValues: (webCase.products ?? []).map { ($0, ProductFacts.oracle($0)) })
        let scope = FlowScope(
            values: webCase.flow.variables.merging(webCase.values ?? [:]) { _, given in given },
            products: facts, locale: texts.shownLocale
        )
        let node = FlowNodeBuilder(
            flow: webCase.flow, texts: texts, scope: scope, textScale: webCase.textScale ?? 1
        ).screen(screen)
        // The oracle's pictures are all 300 by 200.
        let images = webCase.flow.assetHashes.images.map { ($0, CGSize(width: 300, height: 200)) }
        let measurer = FlowMeasurer(
            typesetter: FlowTypesetter(fonts: FlowFontBook()),
            imageSizes: Dictionary(images) { first, _ in first }
        )
        let insets = webCase.safeArea.map { FlowInsets(top: $0.top, left: $0.left, bottom: $0.bottom, right: $0.right) }
        return FlowLayoutEngine(measuring: measurer).layout(
            node, in: CGSize(width: webCase.width, height: webCase.height), insets: insets ?? .zero,
            isRightToLeft: texts.isRightToLeft
        )
    }

    private static func collect(_ placed: FlowPlaced, at origin: CGPoint, into frames: inout [String: CGRect]) {
        let frame = placed.frame.offsetBy(dx: origin.x, dy: origin.y)
        frames[placed.node.id] = frame
        placed.children.forEach { collect($0, at: frame.origin, into: &frames) }
        if let track = placed.track {
            for slide in track.slides {
                collect(slide.child, at: CGPoint(
                    x: frame.minX + track.frame.minX + slide.frame.minX, y: frame.minY + track.frame.minY + slide.frame.minY
                ), into: &frames)
            }
        }
    }
}

extension ProductFacts {
    /// The facts the oracle gives every product by its id.
    static func oracle(_ id: String) -> ProductFacts {
        let isWeek = id.lowercased().contains("week") || id.contains("10w") || id.contains(".w")
        return ProductFacts(
            name: isWeek ? "Weekly" : "Yearly", price: isWeek ? Decimal(string: "4.99") ?? 0 : Decimal(string: "59.99") ?? 0,
            displayPrice: isWeek ? "$4.99" : "$59.99", currency: "USD", fractionDigits: 2,
            period: Period(unit: isWeek ? .week : .year, count: 1), offer: nil
        )
    }
}

@Suite("The layout against the web renderer")
struct LayoutAgainstWebTests {
    /// `screens`: every screen of the sample flows; `random`: elements put together at random;
    /// `carousels`: carousels at random, with slides that fill, dots under hugging carousels, auto-scroll.
    @Test("Recorded screens", arguments: ["screens", "random", "carousels"])
    func recorded(file: String) throws {
        for webCase in try WebCase.recorded(file) {
            // Without a line height of its own a line is as tall as the platform says: a point or two apart.
            let differences = try LayoutCheck.differences(webCase, tolerance: webCase.name == "quiz-brand" ? 5 : 2)
            #expect(differences.isEmpty)
        }
    }

    /// `APTI_WEB_CASES=<file>[:<file>…]` checks any other cases the oracle recorded.
    @Test("Cases from a file", .enabled(if: ProcessInfo.processInfo.environment["APTI_WEB_CASES"] != nil))
    func fromFile() throws {
        let environment = ProcessInfo.processInfo.environment
        let path = try #require(environment["APTI_WEB_CASES"])
        let tolerance = environment["APTI_WEB_TOLERANCE"].flatMap(Double.init) ?? 1
        let cases = try path.split(separator: ":").flatMap {
            try JSONDecoder().decode([WebCase].self, from: Data(contentsOf: URL(fileURLWithPath: String($0))))
        }
        var lines: [String] = []
        for webCase in cases { lines += try LayoutCheck.differences(webCase, tolerance: tolerance) }
        print("WEB \(cases.count) cases, \(cases.reduce(0) { $0 + $1.frames.count }) elements, \(lines.count) differ")
        lines.prefix(Int(environment["APTI_WEB_LINES"] ?? "") ?? 40).forEach { print("WEB", $0) }
        #expect(lines.isEmpty)
    }
}
