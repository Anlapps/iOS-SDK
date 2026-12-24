#if canImport(UIKit)
import Foundation
import Testing
import UIKit
@testable import Apti
@testable import AptiUI

/// A flow shown by a controller, with everything outside replaced.
@MainActor
final class Show: AptiFlowControllerDelegate {
    let bench: ServicesBench
    let controller: AptiFlowController
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
    var results: [AptiUI.FlowResult] = []
    var events: [AptiUI.FlowEvent] = []
    var opened: [URL] = []

    /// - Parameter store: what the App Store returns when asked while the flow is shown.
    init(
        _ name: String, products: [String] = [], locale: String = "en", handler: FakeHandler? = nil,
        store: FakeProducts = FakeProducts(), log: Log = Log(level: .none)
    ) throws {
        // Screens change at once: while one slides away nothing is tapped.
        UIView.setAnimationsEnabled(false)
        let bench = ServicesBench(products: store, log: log)
        self.bench = bench
        let document = try #require(try WebCase.recorded("screens").first { $0.name.hasPrefix(name) }).flow
        let flow = Apti.Flow(bundle: FlowBundle(flow: document, assets: [:]))
        let context = PlacementContext(placement: "main", flowVersion: "v", properties: [:], waitMilliseconds: 5)
        let configuration = AptiUI.FlowConfiguration(
            placement: Apti.Placement(key: "main", content: .flow(flow), remoteConfigData: nil, context: context), locale: locale,
            products: Dictionary(uniqueKeysWithValues: products.map { ($0, Apti.Product(id: $0, facts: .oracle($0))) }),
            flow: flow, media: FlowMedia { _ in nil }, handler: handler, services: bench.services
        )
        controller = AptiUI.flowController(with: configuration)
        controller.delegate = self
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
    }

    func flowController(_ controller: AptiFlowController, didFinish result: AptiUI.FlowResult) { results.append(result) }
    func flowController(_ controller: AptiFlowController, didSend event: AptiUI.FlowEvent) { events.append(event) }
    func flowController(_ controller: AptiFlowController, open url: URL) { opened.append(url) }

    var screen: FlowScreenView? { controller.shown }

    func element(_ id: String) -> FlowElementView? {
        func search(_ view: UIView) -> FlowElementView? {
            if let element = view as? FlowElementView, element.id == id { return element }
            return view.subviews.lazy.compactMap(search).first
        }
        return screen.flatMap(search)
    }

    /// Taps where the element is drawn, through whatever stands there, once the screen has settled.
    func tap(_ id: String) async throws {
        _ = await eventually { self.controller.leaving == nil }
        let screen = try #require(screen)
        let element = try #require(element(id))
        let point = element.convert(CGPoint(x: element.bounds.midX, y: element.bounds.midY), to: screen)
        if let hit = screen.acting(at: point) { screen.drawing.onTap(hit.id) }
    }
}

@MainActor
@Suite("The controller", .serialized)
struct ControllerTests {
    @Test("A quiz from its first screen to its end, with the answers")
    func quiz() async throws {
        let show = try Show("quiz")
        #expect(show.screen?.screenId == "brand")
        #expect(show.events.map(\.name) == ["screen_view"])
        #expect(show.element("brand_a")?.accessibilityTraits.contains(.selected) == true)

        try await show.tap("brand_b_text")
        #expect(show.screen?.screenId == "details")
        #expect((show.element("details_title")?.accessibilityLabel) == "Nice, B or C owner")

        // The field stays the same view while the user types.
        let field = try #require(show.element("model_input")?.leaf as? FlowInputView)
        field.text = "T-1000"
        field.change()
        #expect(show.element("model_input")?.leaf === field && field.text == "T-1000")

        try await show.tap("finish")
        #expect(show.results == [.completed(.next, answers: ["model": .string("T-1000"), "brand": .string("b")])])
        #expect(show.events.last?.name == "flow_completed")
    }

    @Test("Back goes back, and a swipe closes only where there is a close button")
    func back() async throws {
        let show = try Show("quiz")
        #expect(show.controller.isModalInPresentation)
        try await show.tap("brand_c")
        try await show.tap("back")
        #expect(show.screen?.screenId == "brand")
        #expect(show.element("brand_c")?.accessibilityTraits.contains(.selected) == true)
    }

    @Test("The app takes the flow away, and keeps what the user chose")
    func takenAway() async throws {
        let show = try Show("quiz")
        try await show.tap("brand_d")
        show.controller.end()
        show.controller.end()
        #expect(show.results == [.closed(.app, answers: ["model": .string(""), "brand": .string("d")])])
        #expect(show.events.last?.name == "flow_closed")
    }

    @Test("Buying: the button shows the progress, other taps do nothing, and success ends the flow")
    func purchase() async throws {
        let recorded = try #require(try WebCase.recorded("screens").first { $0.name == "paywall-paywall" })
        let handler = FakeHandler([.purchased(nil)], isHeld: true)
        let show = try Show("paywall-paywall", products: recorded.products ?? [], handler: handler)
        let button = try #require(recorded.purchaseButton)
        try await show.tap(button)
        #expect(show.element(button)?.spinner != nil)
        #expect(show.element(button)?.content.alpha == 0)
        #expect(show.controller.isModalInPresentation)
        let shown = show.events.count
        for id in recorded.frames.keys.sorted() where show.element(id) != nil { try await show.tap(id) }
        #expect(show.events.count == shown && show.results.isEmpty)
        #expect(await eventually { await !handler.held.isEmpty })
        await handler.release()
        #expect(await eventually { !show.results.isEmpty })
        guard case .completed(.purchase, _)? = show.results.first else {
            Issue.record("ended otherwise: \(show.results)")
            return
        }
        #expect(show.events.map(\.name).suffix(3) == ["purchase_started", "purchase_completed", "flow_completed"])
    }

    @Test("Products the App Store did not return in time are asked for again while the flow is shown")
    func lateProducts() async throws {
        let store = FakeProducts(returned: ["weekly": .oracle("weekly"), "yearly": .oracle("yearly")])
        let show = try Show("paywall-paywall", products: [], store: store)
        #expect(show.element("plan_weekly") == nil)

        #expect(await eventually { show.element("plan_weekly") != nil && show.element("plan_yearly") != nil })
        #expect(show.events.map(\.name) == ["products_missing", "screen_view", "paywall_shown"])
        #expect(show.controller.session.runner.state.values["plans"] != nil)
    }

    @Test("Asking again for products the App Store does not have warns no more than the first ask did")
    func absentProducts() async throws {
        let recorder = LogRecorder()
        let show = try Show("paywall-paywall", products: [], log: recorder.log())
        try await Task.sleep(for: .milliseconds(800))

        #expect(show.element("plan_weekly") == nil)
        #expect(recorder.lines(.warning, containing: "did not return").isEmpty)
    }

    @Test("A cancelled purchase leaves the screen as it was")
    func cancelled() async throws {
        let recorded = try #require(try WebCase.recorded("screens").first { $0.name == "paywall-paywall" })
        let show = try Show("paywall-paywall", products: recorded.products ?? [], handler: FakeHandler([.cancelled]))
        let button = try #require(recorded.purchaseButton)
        try await show.tap(button)
        #expect(await eventually { show.events.last?.name == "purchase_failed" })
        #expect(show.element(button)?.spinner == nil && show.element(button)?.content.alpha == 1)
        #expect(show.results.isEmpty && show.controller.presentedViewController == nil)
    }
}

extension WebCase {
    /// The element that buys.
    var purchaseButton: String? {
        var found: String?
        flow.screen(screen)?.forEachElement { element in
            if element.onTap.contains(where: { if case .purchase = $0 { return true } else { return false } }) { found = element.id }
        }
        return found
    }
}

/// Screens put together by hand, for what is touched and how it is told.
@MainActor
@Suite("Touches and accessibility", .serialized)
struct TouchTests {
    func screen(_ children: String, footer: String? = nil, locale: String = "en", icons: String = "{}") throws -> FlowScreenView {
        let json = """
        {"schemaVersion":2,"start":"s","screens":[{"id":"s","fill":[],"layout":{"direction":"vertical","alignH":"start","alignV":"start","gap":0},
        "scrollable":true,"safeArea":false,"statusBar":"dark","products":[],"children":[\(children)]\(footer.map { ",\"footer\":" + $0 } ?? "")}],
        "groups":[],"variables":{"v":"typed"},"icons":\(icons),"styles":{"colors":[],"text":[],"fonts":[]},
        "translations":{"a":{"en":"First","he":"א"},"b":{"en":"Second","he":"ב"}},"locales":{"default":"en","list":["en","he"]}}
        """
        let flow = try JSONDecoder().decode(FlowDocument.self, from: Data(json.utf8))
        let webCase = WebCase(
            name: "", flow: flow, screen: "s", locale: locale, products: [], values: nil, width: 300, height: 600, textScale: nil,
            safeArea: nil, frames: [:], body: []
        )
        let drawing = Stage.drawing(for: webCase)
        return try Stage.view(of: webCase, drawing: drawing)
    }

    func box(_ id: String, _ rest: String, children: String = "") -> String {
        """
        {"id":"\(id)","type":"stack","layout":{"direction":"horizontal","alignH":"start","alignV":"start","gap":0},\(rest),"children":[\(children)]}
        """
    }

    let size = "\"width\":{\"fixed\":100},\"height\":{\"fixed\":50}"
    let next = "\"onTap\":[{\"do\":\"next\"}]"

    @Test("The nearest element that acts takes the tap; what covers it takes it away")
    func nearest() throws {
        let inner = box("inner", "\(size)")
        let cover = box("cover", "\(size),\"position\":{\"type\":\"absolute\",\"top\":0,\"start\":100}")
        let view = try screen(
            box("outer", "\"width\":{\"fixed\":200},\"height\":{\"fixed\":50},\(next)", children: inner) + "," + cover
        )
        #expect(view.acting(at: CGPoint(x: 20, y: 20))?.id == "outer")
        #expect(view.acting(at: CGPoint(x: 150, y: 20)) == nil)
        #expect(view.acting(at: CGPoint(x: 20, y: 80)) == nil)
    }

    @Test("A child outside its parent's box is touched there")
    func outside() throws {
        let badge = box("badge", "\(size),\(next),\"margin\":{\"start\":150}")
        let view = try screen(box("card", size, children: badge))
        #expect(view.acting(at: CGPoint(x: 200, y: 20))?.id == "badge")
        #expect(view.acting(at: CGPoint(x: 120, y: 20)) == nil)
    }

    @Test("A fixed element is over the body, and lets the touches around it through")
    func fixed() throws {
        let fixed = box("fixed", "\"width\":{\"fixed\":40},\"height\":{\"fixed\":40},\(next),\"position\":{\"type\":\"fixed\",\"top\":0,\"end\":0}")
        let view = try screen(box("body", "\"width\":\"fill\",\"height\":{\"fixed\":300},\(next)") + "," + fixed)
        #expect(view.acting(at: CGPoint(x: 280, y: 20))?.id == "fixed")
        #expect(view.acting(at: CGPoint(x: 200, y: 20))?.id == "body")
    }

    @Test("From the right to the left the sides change")
    func mirrored() throws {
        let view = try screen(box("one", "\(size),\(next)"), locale: "he")
        #expect(view.acting(at: CGPoint(x: 290, y: 20))?.id == "one")
        #expect(view.acting(at: CGPoint(x: 20, y: 20)) == nil)
    }

    @Test("A carousel is touched only where it shows its slides, and slides under the finger")
    func carousel() throws {
        let slides = (0..<4).map { box("slide\($0)", "\(size),\(next)") }.joined(separator: ",")
        let view = try screen("""
        {"id":"strip","type":"carousel","width":{"fixed":150},"height":{"fixed":50},"gap":10,"slide":{"width":{"fixed":100},"height":{"fixed":50}},"children":[\(slides)]}
        """)
        let strip = try #require((view.body.views.first?.children.views.first?.leaf) as? FlowCarouselView)
        #expect(strip.box.isScrollEnabled && strip.box.contentSize.width == 430)
        #expect(strip.player == nil && strip.dotsRow.isHidden)
        #expect(view.acting(at: CGPoint(x: 20, y: 20))?.id == "slide0")
        #expect(view.acting(at: CGPoint(x: 220, y: 20)) == nil)
        strip.box.contentOffset.x = 220
        #expect(view.acting(at: CGPoint(x: 20, y: 20))?.id == "slide2")
        view.redraw()
        #expect(strip.box.contentOffset.x == 220)
    }

    @Test("A carousel that turns has the slides once more after them, which a tap takes as the slide and a screen reader skips")
    func turning() throws {
        let slides = (0..<4).map { box("slide\($0)", "\(size),\(next)") }.joined(separator: ",")
        let view = try screen("""
        {"id":"strip","type":"carousel","height":{"fixed":50},"gap":10,"slide":{"width":{"fixed":100},"height":{"fixed":50}},
        "autoScroll":{"duration":400,"delay":1400,"easing":"ease-in-out"},"children":[\(slides)]}
        """)
        let strip = try #require((view.body.views.first?.children.views.first?.leaf) as? FlowCarouselView)
        let player = try #require(strip.player)
        // 300 wide: a carousel that turns is as wide as its stack.
        #expect(strip.frame.width == 300)
        // The slides, a gap and their copies.
        #expect(abs(strip.box.contentSize.width - 870) < 0.001, "\(strip.box.contentSize.width - 870)")
        #expect(player.strip.stops == [0, 110, 220, 330, 440] && player.strip.turns)
        #expect(!strip.copies.isHidden && strip.copies.accessibilityElementsHidden)
        strip.box.contentOffset.x = 400
        #expect(view.acting(at: CGPoint(x: 60, y: 20))?.id == "slide0")
        #expect(view.acting(at: CGPoint(x: 5, y: 20))?.id == "slide3")
    }

    @Test("Dots: one a slide under the slides, the current one in its colour, centred; right to left the first is at the right")
    func dots() throws {
        let slides = (0..<3).map { box("slide\($0)", "\(size),\(next)") }.joined(separator: ",")
        // As the upsell: slides 430 high in 454, and the dots under them, at the top.
        let carousel = """
        {"id":"strip","type":"carousel","height":{"fixed":70},"gap":10,"slide":{"width":{"fixed":100},"height":{"fixed":50}},
        "dots":{"size":6,"gap":4,"padding":8,"color":{"hex":"#000000"},"activeColor":{"hex":"#ff0000"}},"children":[\(slides)]}
        """
        for locale in ["en", "he"] {
            let view = try screen(carousel, locale: locale)
            let element = try #require(view.body.views.first?.children.views.first)
            let strip = try #require(element.leaf as? FlowCarouselView)
            #expect(element.frame.size == CGSize(width: 300, height: 70))
            #expect(strip.box.frame == CGRect(x: 0, y: 0, width: 300, height: 50))
            #expect(strip.dotsRow.frame == CGRect(x: 0, y: 58, width: 300, height: 6))
            let dots = strip.dotsRow.dots
            #expect(dots.count == 3)
            let first = locale == "en" ? dots[0].frame.minX : dots[0].frame.minX - 20
            #expect(first == 137)
            #expect(dots[0].backgroundColor?.cgColor.components?.first == 1)
            #expect(dots[1].backgroundColor?.cgColor.components?.first == 0)
            #expect(!strip.dotsRow.isUserInteractionEnabled && strip.dotsRow.accessibilityElementsHidden)
        }
    }

    @Test("Dots are in the carousel's height: without one it is the slides and the dots; slides that fill take what the dots leave")
    func dotsHeight() throws {
        let slides = (0..<3).map { box("slide\($0)", "\(size),\(next)") }.joined(separator: ",")
        func carousel(height: String, slide: String) throws -> (FlowElementView, FlowCarouselView) {
            let view = try screen("""
            {"id":"strip","type":"carousel",\(height)"gap":10,"slide":{"width":{"fixed":100},"height":\(slide)},
            "dots":{"size":6,"gap":4,"padding":8,"color":{"hex":"#000000"},"activeColor":{"hex":"#ff0000"}},"children":[\(slides)]}
            """)
            let element = try #require(view.body.views.first?.children.views.first)
            return (element, try #require(element.leaf as? FlowCarouselView))
        }
        let (hugging, hugged) = try carousel(height: "", slide: #"{"fixed":50}"#)
        #expect(hugging.frame.height == 64 && hugged.dotsRow.frame.minY == 58)
        let (filled, filling) = try carousel(height: #""height":{"fixed":100},"#, slide: #""fill""#)
        #expect(filled.frame.height == 100 && filling.box.frame.height == 86 && filling.dotsRow.frame.minY == 94)
        // Too low for both: the dots go past the carousel's edge.
        let (low, lower) = try carousel(height: #""height":{"fixed":40},"#, slide: #"{"fixed":50}"#)
        #expect(low.frame.height == 40 && lower.dotsRow.frame.minY == 58)
    }

    @Test("A screen reader hears buttons by their texts, and icon buttons by what they do")
    func accessibility() throws {
        let words = "{\"id\":\"t1\",\"type\":\"text\",\"content\":{\"text\":\"a\"}},{\"id\":\"t2\",\"type\":\"text\",\"content\":{\"text\":\"b\"}}"
        let cross = "{\"id\":\"x\",\"type\":\"icon\",\"icon\":\"X:bold\",\"size\":20,\"onTap\":[{\"do\":\"close\"}]}"
        let nested = box("deep", "\(size),\(next)", children: cross)
        let view = try screen(box("button", "\(size),\(next)", children: words) + "," + cross.replacingOccurrences(of: "\"x\"", with: "\"y\"") + "," + nested)
        let elements = try #require(view.body.views.first?.children.views)
        #expect(elements[0].isAccessibilityElement && elements[0].accessibilityLabel == "First, Second")
        #expect(elements[0].accessibilityTraits == .button)
        #expect(elements[1].accessibilityLabel == FlowMessages.words().close)
        // A button in a button: both can be reached.
        #expect(!elements[2].isAccessibilityElement && elements[2].accessibilityElements?.count == 2)
        var tapped: [String] = []
        view.drawing.onTap = { tapped.append($0) }
        #expect(elements[0].accessibilityActivate())
        #expect((elements[2].accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityActivate() == true)
        #expect(tapped == ["button", "deep"])
    }

    @Test("Dark mode takes the other colours")
    func dark() throws {
        let recorded = try #require(try WebCase.recorded("screens").first { $0.name == "quiz-brand" })
        func corner(_ style: UIUserInterfaceStyle) throws -> [UInt8] {
            let view = try Stage.view(of: recorded, drawing: Stage.drawing(for: recorded))
            let window = UIWindow(frame: view.bounds)
            window.overrideUserInterfaceStyle = style
            window.addSubview(view)
            window.isHidden = false
            window.layoutIfNeeded()
            view.redraw()
            let image = try #require(Stage.shot(of: view, scale: 1).cgImage)
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return Array(pixel.prefix(3))
        }
        #expect(try corner(.light) == [255, 255, 255])
        #expect(try corner(.dark) == [16, 16, 20])
    }
}

@Suite("Messages")
struct MessageTests {
    @Test("In the device's language, English otherwise", arguments: [
        ("ru-UA", "Повторить"), ("pt-BR", "Tentar novamente"), ("zh-Hant-TW", "再試一次"), ("zh-HK", "再試一次"),
        ("zh-Hans-CN", "重试"), ("zh-CN", "重试"), ("nn-NO", "Prøv igjen"), ("xx", "Try Again")
    ])
    func languages(tag: String, retry: String) {
        #expect(FlowMessages.words(for: [tag]).retry == retry)
    }
}
#endif
