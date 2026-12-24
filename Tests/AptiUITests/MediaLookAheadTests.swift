#if canImport(UIKit)
import Foundation
import Testing
import UIKit
@testable import Apti
@testable import AptiUI

/// A screen opens with its pictures in hand: those of the screens one tap away are read while the
/// screen before them is shown.
@MainActor
@Suite("Pictures read ahead", .serialized)
struct MediaLookAheadTests {
    static let welcome = String(repeating: "a", count: 64)
    static let poster = String(repeating: "b", count: 64)
    static let video = String(repeating: "c", count: 64)
    static let chosen = String(repeating: "d", count: 64)
    static let later = String(repeating: "e", count: 64)
    static let middle = String(repeating: "f", count: 64)

    @Test("The screens one tap away, by go_to and by next, have their pictures read before the tap")
    func oneTapAway() async throws {
        let media = try Self.media()
        let controller = try show(Self.flow(), media: media)
        defer { controller.view.window?.isHidden = true }

        // The offer by `go_to`, the middle screen by `next`; the last one is two taps away.
        try await until { media.pictures[Self.poster] != nil && media.pictures[Self.middle] != nil }
        #expect(media.pictures[Self.later] == nil)

        controller.shown?.drawing.onTap("go")
        try await until { media.pictures[Self.later] != nil }
    }

    @Test("A selected tile's own fill is one of the screen's pictures")
    func selectedFill() throws {
        let flow = try Self.flow()
        #expect(flow.bundle.flow.screen("offer")?.pictures == [Self.poster, Self.chosen])
    }
}

private extension MediaLookAheadTests {
    /// Every picture is one small PNG.
    static func media() throws -> FlowMedia {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("look-ahead-\(UUID().uuidString).png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        try #require(image.pngData()).write(to: url)
        let video = video
        return FlowMedia { hash in hash == video ? nil : url }
    }

    /// Welcome → offer by `go_to` or middle by `next`; offer → last by `go_to`.
    static func flow() throws -> Apti.Flow {
        func screen(_ id: String, fill: [[String: Any]], children: [[String: Any]]) -> [String: Any] {
            ["id": id, "layout": ["direction": "vertical", "gap": 0, "alignH": "start", "alignV": "start"], "fill": fill, "children": children]
        }
        func text(_ id: String, onTap: [[String: Any]] = [], selected: [String: Any]? = nil) -> [String: Any] {
            var element: [String: Any] = [
                "id": id, "type": "text", "width": "fill", "height": "hug", "content": ["text": "t"], "font": ["size": 17, "weight": 400],
                "onTap": onTap
            ]
            element["selected"] = selected
            return element
        }
        let flow: [String: Any] = [
            "schemaVersion": 2, "start": "welcome", "locales": ["default": "en", "list": ["en"]],
            "translations": ["t": ["en": "Hello"]], "variables": [:], "groups": [], "icons": [:], "styles": ["colors": [], "text": []],
            "screens": [
                screen("welcome", fill: [["type": "image", "asset": welcome, "fit": "cover"]], children: [
                    text("go", onTap: [["do": "go_to", "screen": "offer"]]),
                    text("skip", onTap: [["do": "next"]])
                ]),
                screen("middle", fill: [["type": "image", "asset": middle, "fit": "cover"]], children: [text("stay")]),
                screen("offer", fill: [["type": "video", "asset": video, "poster": poster, "loop": true]], children: [
                    text("tile", selected: ["fill": [["type": "image", "asset": chosen, "fit": "cover"]]]),
                    text("cta", onTap: [["do": "go_to", "screen": "last"]])
                ]),
                screen("last", fill: [["type": "image", "asset": later, "fit": "cover"]], children: [text("end")])
            ]
        ]
        let assets: [String: Any] = [
            welcome: ["kind": "image", "contentType": "image/png", "path": "a/\(welcome).png"],
            later: ["kind": "image", "contentType": "image/png", "path": "a/\(later).png"],
            middle: ["kind": "image", "contentType": "image/png", "path": "a/\(middle).png"],
            poster: ["kind": "image", "contentType": "image/png", "path": "a/\(poster).png"],
            chosen: ["kind": "image", "contentType": "image/png", "path": "a/\(chosen).png"],
            video: ["kind": "video", "contentType": "video/mp4", "path": "a/\(video).mp4"]
        ]
        let data = try JSONSerialization.data(withJSONObject: ["schemaVersion": 2, "flow": flow, "assets": assets])
        return Apti.Flow(bundle: try JSONDecoder().decode(FlowBundle.self, from: data))
    }

    func show(_ flow: Apti.Flow, media: FlowMedia) throws -> AptiFlowController {
        let bench = ServicesBench()
        let context = PlacementContext(placement: "main", flowVersion: "v", properties: [:], waitMilliseconds: 5)
        let configuration = AptiUI.FlowConfiguration(
            placement: Apti.Placement(key: "main", content: .flow(flow), remoteConfigData: nil, context: context), locale: "en",
            products: [:], flow: flow, media: media, handler: nil, services: bench.services
        )
        let controller = AptiUI.flowController(with: configuration)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        return controller
    }

    /// Waits up to a second for `condition`.
    func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("The condition did not hold within a second")
    }
}
#endif
