#if canImport(UIKit)
import Foundation
import Testing
import UIKit
@testable import Apti
@testable import AptiUI

/// A recorded screen on the screen.
@MainActor
enum Stage {
    static func drawing(for webCase: WebCase) -> FlowDrawing {
        let media = FlowMedia { _ in nil }
        for hash in webCase.flow.assetHashes.images { media.pictures[hash] = placeholder(hash) }
        return FlowDrawing(
            flow: webCase.flow, texts: FlowTexts(flow: webCase.flow, locale: webCase.locale ?? "en"), fonts: FlowFontBook(), media: media
        )
    }

    static func view(of webCase: WebCase, drawing: FlowDrawing) throws -> FlowScreenView {
        let screen = try #require(webCase.flow.screen(webCase.screen))
        let facts = Dictionary(uniqueKeysWithValues: (webCase.products ?? []).map { ($0, ProductFacts.oracle($0)) })
        let scope = FlowScope(
            values: webCase.flow.variables.merging(webCase.values ?? [:]) { _, given in given },
            products: facts, locale: drawing.texts.shownLocale
        )
        let view = FlowScreenView(screenId: screen.id, drawing: drawing)
        view.frame = CGRect(x: 0, y: 0, width: webCase.width, height: webCase.height)
        if let area = webCase.safeArea {
            view.insets = UIEdgeInsets(top: area.top, left: area.left, bottom: area.bottom, right: area.right)
        }
        view.show(FlowNodeBuilder(flow: webCase.flow, texts: drawing.texts, scope: scope, textScale: 1).screen(screen))
        return view
    }

    /// The oracle's picture: one colour by the hash, 300 by 200.
    static func placeholder(_ hash: String) -> FlowMedia.Picture? {
        let hue = Double((Int(hash.prefix(4), radix: 16) ?? 0) % 360) / 360
        // hsl(h, 60%, 60%) as hsb.
        let color = UIColor(hue: hue, saturation: 2 * (1 - 0.6 / 0.84), brightness: 0.84, alpha: 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        return image.cgImage.map { FlowMedia.Picture(image: $0, size: image.size) }
    }

    static func shot(of view: UIView, scale: CGFloat = 2) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { context in
            UIColor.white.setFill()
            context.fill(view.bounds)
            view.layer.render(in: context.cgContext)
        }
    }
}

@MainActor
@Suite("Pictures of the screens")
struct ScreenShotTests {
    /// `TEST_RUNNER_APTI_SHOTS=<directory>` writes every recorded screen there, to be looked at
    /// beside the web renderer's.
    @Test("Written to a directory", .enabled(if: ProcessInfo.processInfo.environment["APTI_SHOTS"] != nil))
    func write() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["APTI_SHOTS"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for webCase in try WebCase.recorded("screens") {
            let view = try Stage.view(of: webCase, drawing: Stage.drawing(for: webCase))
            try Stage.shot(of: view).pngData()?.write(to: directory.appendingPathComponent("\(webCase.name).png"))
        }
    }
}
#endif
