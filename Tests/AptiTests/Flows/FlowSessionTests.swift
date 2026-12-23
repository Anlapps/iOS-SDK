import Foundation
import Testing
@testable import Apti

@MainActor
@Suite("A show of a flow")
struct FlowSessionTests {
    let recorder = SessionRecorder()

    func session(
        _ name: String = "paywall", returned: [String] = ["weekly", "yearly"], handler: FakeHandler? = FakeHandler(),
        bench: ServicesBench = ServicesBench()
    ) throws -> FlowSession {
        let bundle = FlowBundle(flow: try FlowFixtures.flow(name), assets: [:])
        let loaded = LoadedPlacement(
            key: "main", content: .flow(bundle, version: Published.version, fonts: [:]),
            eventProperties: ["rule_index": .int(0), "publication_id": .string("p")], source: .server, waitMilliseconds: 120
        )
        let products = Dictionary(uniqueKeysWithValues: returned.map {
            ($0, Apti.Product(id: $0, facts: .sample(price: $0 == "weekly" ? 4.99 : 59.99, unit: $0 == "weekly" ? .week : .year)))
        })
        let session = FlowSession(
            placement: Apti.Placement(loaded), flow: Apti.Flow(bundle: bundle), products: products, locale: "en",
            handler: handler, services: bench.services
        )
        session.delegate = recorder
        return session
    }

    @Test("The first events carry the decision, the show and the wait")
    func firstEvents() async throws {
        let bench = ServicesBench()
        await bench.transport.route("events", [Published.answer(["accepted": 2, "rejected": []])])
        let session = try session(bench: bench)
        session.start()
        session.start()

        #expect(recorder.names == ["screen_view", "paywall_shown"])
        #expect(recorder.properties(of: "screen_view")?["decision_wait_ms"] == .int(120))
        #expect(recorder.properties(of: "paywall_shown")?["decision_wait_ms"] == nil)

        #expect(await eventually { await bench.transport.count("events") == 1 })
        let request = try #require(await bench.transport.requests.first { $0.path == "events" })
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        let events = try #require(body["events"] as? [[String: Any]])
        #expect(events.map { $0["name"] as? String } == ["screen_view", "paywall_shown"])
        for event in events {
            #expect(event["placement"] as? String == "main")
            #expect(event["flow_version"] as? String == Published.version)
            #expect(event["screen"] as? String == "paywall")
            let properties = try #require(event["properties"] as? [String: Any])
            #expect(properties["decision_source"] as? String == "server")
            #expect(properties["rule_index"] as? Int == 0)
            #expect((properties["presentation_id"] as? String).flatMap(UUID.init(uuidString:)) == session.presentation.id)
        }
    }

    @Test("Products the store did not return are named once, before the first screen")
    func missing() throws {
        let session = try session(returned: ["weekly"])
        session.start()
        #expect(recorder.names == ["products_missing", "screen_view", "paywall_shown"])
        #expect(recorder.properties(of: "products_missing") == [
            "missing_products": .string("yearly"), "missing_count": .int(1), "shown": .bool(true)
        ])
        #expect(session.runner.state.values["plans"] == .string("weekly"))
    }

    @Test("None returned: the screen is seen, the paywall is not")
    func noneReturned() throws {
        try session(returned: []).start()
        #expect(recorder.names == ["products_missing", "screen_view"])
    }

    @Test("A purchase ends the flow, with its events in order")
    func purchase() async throws {
        let handler = FakeHandler([.purchased(nil)])
        let session = try session(handler: handler)
        session.start()
        session.tap("plan_weekly")
        session.tap("purchase")

        #expect(session.running == FlowSession.Running(element: "purchase", work: .purchase))
        #expect(await eventually { !recorder.endings.isEmpty })
        #expect(recorder.endings == [.completed(.purchase)])
        #expect(await handler.bought == ["weekly"])
        #expect(Array(recorder.names.suffix(4)) == ["button_tap", "purchase_started", "purchase_completed", "flow_completed"])
        #expect(recorder.properties(of: "purchase_started") == ["product_id": .string("weekly")])
        #expect(recorder.properties(of: "flow_completed")?["ended_by"] == .string("purchase"))
    }

    @Test("While a purchase runs, taps and gestures do nothing and send nothing")
    func busy() async throws {
        let handler = FakeHandler([.cancelled], isHeld: true)
        let session = try session(handler: handler)
        session.start()
        #expect(session.allowsClosingGesture)
        session.tap("purchase")
        let count = recorder.sent.count
        session.tap("plan_weekly")
        session.tap("close")
        session.closeByGesture()
        #expect(recorder.sent.count == count)
        #expect(!session.allowsClosingGesture)
        #expect(session.runner.state.values["plans"] == .string("yearly"))

        #expect(await eventually { await !handler.bought.isEmpty })
        await handler.release()
        #expect(await eventually { session.running == nil })
        #expect(recorder.properties(of: "purchase_failed") == ["product_id": .string("yearly"), "reason": .string("cancelled")])
        #expect(recorder.notices.isEmpty)
        #expect(!session.isEnded)
    }

    @Test("A pending purchase is told, and the flow stays")
    func pending() async throws {
        let session = try session(handler: FakeHandler([.pending]))
        session.start()
        session.tap("purchase")
        #expect(await eventually { !recorder.notices.isEmpty })
        guard case .purchasePending = recorder.notices.first else {
            Issue.record("another notice")
            return
        }
        #expect(recorder.properties(of: "purchase_failed")?["reason"] == .string("pending"))
        #expect(!session.isEnded)
    }

    @Test("A failed purchase is told with its error, and Try again buys once more")
    func failedThenRetried() async throws {
        let session = try session(handler: FakeHandler([.failed(TestError()), .purchased(nil)]))
        session.start()
        session.tap("purchase")
        #expect(await eventually { !recorder.notices.isEmpty })
        guard case .failed(let message, let retry) = recorder.notices.first else {
            Issue.record("another notice")
            return
        }
        #expect(message == "The card was declined.")
        retry()
        #expect(await eventually { !recorder.endings.isEmpty })
        #expect(recorder.names.filter { $0 == "purchase_started" }.count == 2)
        #expect(recorder.endings == [.completed(.purchase)])
    }

    @Test("The app takes the flow away during a purchase: it ends at once, the outcome is still sent, and no second ending")
    func dismissedDuringPurchase() async throws {
        let handler = FakeHandler([.purchased(nil)], isHeld: true)
        let bench = ServicesBench()
        await bench.transport.route("events", [Published.answer(["accepted": 1, "rejected": []])])
        let session = try session(handler: handler, bench: bench)
        session.start()
        session.tap("purchase")
        #expect(await eventually { await !handler.bought.isEmpty })
        session.closeByApp()
        #expect(recorder.endings == [.closed(.app)])
        await handler.release()

        func sentNames() async -> [String] {
            await bench.transport.requests.filter { $0.path == "events" }.flatMap { request -> [String] in
                let body = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]
                return (body?["events"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            }
        }
        #expect(await eventually { await sentNames().last == "purchase_completed" })
        #expect(await sentNames() == [
            "screen_view", "paywall_shown", "button_tap", "purchase_started", "flow_closed", "purchase_completed"
        ])
        #expect(recorder.endings.count == 1)
    }

    @Test("A restore that gives access ends the flow; one that gives none is told")
    func restore() async throws {
        let given = try session(handler: FakeHandler(restore: .restored))
        given.start()
        given.tap("link_restore")
        #expect(await eventually { !recorder.endings.isEmpty })
        #expect(recorder.endings == [.completed(.restore)])
        #expect(recorder.properties(of: "flow_completed")?["ended_by"] == .string("restore"))

        let none = try session(handler: FakeHandler(restore: .nothingToRestore))
        none.start()
        none.tap("link_restore")
        #expect(await eventually { !recorder.notices.isEmpty })
        guard case .nothingToRestore = recorder.notices.first else {
            Issue.record("another notice")
            return
        }
        #expect(!none.isEnded)
    }

    @Test("The close button, the gesture and the app each say how the flow closed")
    func closing() throws {
        let button = try session()
        button.start()
        button.tap("close")
        #expect(recorder.properties(of: "flow_closed") == ["ended_by": .string("close_button")])
        button.closeByApp()
        #expect(recorder.names.filter { $0 == "flow_closed" }.count == 1)

        let gesture = try session()
        gesture.start()
        gesture.closeByGesture()
        #expect(recorder.properties(of: "flow_closed") == ["ended_by": .string("gesture")])
        #expect(recorder.endings == [.closed(.closeButton), .closed(.gesture)])
    }

    @Test("A link opens outside, and the flow stays")
    func link() throws {
        let session = try session()
        session.start()
        session.tap("link_terms")
        #expect(recorder.opened.count == 1)
        #expect(recorder.opened.first?.scheme == "https")
        #expect(!session.isEnded)
    }

    @Test("The app buys but gave no handler: the purchase fails and says why")
    func noHandler() async throws {
        let session = try session(handler: nil)
        session.start()
        session.tap("purchase")
        #expect(await eventually { !recorder.notices.isEmpty })
        #expect(recorder.properties(of: "purchase_failed")?["reason"] == .string("failed"))
    }

    @Test("The SDK buys with the profile's token when the configuration says so")
    func sdkBuys() async throws {
        let store = FakeStore { .purchased(nil) }
        let session = try session(handler: nil, bench: ServicesBench(mode: .sdk, store: store))
        session.start()
        session.tap("purchase")
        #expect(await eventually { !recorder.endings.isEmpty })
        #expect(store.tokens.withLock { $0 } == [UUID(uuidString: testProfileId)])
    }

    @Test("Events' times never go back, though the clock did")
    func times() async throws {
        let bench = ServicesBench()
        let session = try session(bench: bench)
        session.start()
        bench.clock.advance(-100)
        session.tap("close")
        #expect(await eventually { await bench.services.events.pendingCount == 4 })
        let times = await bench.services.events.queue.map(\.event.occurredAt)
        #expect(times == times.sorted())
        #expect(times.count == 4)
    }

    @Test("A quiz's answers go with its completion")
    func answers() throws {
        let session = try session("quiz", returned: [])
        session.start()
        session.tap("brand_b")
        session.input("model_input", text: "T-1")
        session.tap("finish")
        #expect(recorder.names == ["screen_view", "button_tap", "screen_view", "button_tap", "flow_completed"])
        #expect(recorder.properties(of: "flow_completed") == [
            "ended_by": .string("next"), "var.model": .string("T-1"), "var.brand": .string("b")
        ])
        #expect(recorder.endings == [.completed(.next)])
    }
}

@Suite("The app's own paywall")
struct CustomPaywallTests {
    @Test("Its show and the purchase on it share a presentation; another purchase has none")
    func tied() async throws {
        let bench = ServicesBench()
        let loaded = LoadedPlacement(
            key: "main", content: .customPaywall(products: ["weekly"], remoteConfig: nil),
            eventProperties: ["rule_index": .int(0)], source: .stored, waitMilliseconds: 40
        )
        let placement = Apti.Placement(loaded)
        let product = Apti.Product(id: "weekly", facts: .sample())
        bench.services.paywallShown(placement.context)
        _ = await bench.services.purchase(product, shownIn: placement, handler: FakeHandler([.purchased(nil)]))
        _ = await bench.services.purchase(product, shownIn: nil, handler: FakeHandler([.cancelled]))

        #expect(await eventually { await bench.services.events.pendingCount == 5 })
        let events = await bench.services.events.queue.map(\.event)
        #expect(events.map(\.name) == ["paywall_shown", "purchase_started", "purchase_completed", "purchase_started", "purchase_failed"])
        let id = try #require(events[0].properties["presentation_id"])
        #expect(events[0].properties["decision_wait_ms"] == .int(40))
        #expect(events[0].properties["decision_source"] == .string("stored"))
        #expect(events[0].flowVersion == nil)
        #expect(events[1].properties["presentation_id"] == id)
        #expect(events[2].properties["presentation_id"] == id)
        #expect(events[3].placement == nil)
        #expect(events[3].properties == ["product_id": .string("weekly")])
    }

    @Test("Placement keys the server would not take are refused here", arguments: ["", "Main", "a-b", String(repeating: "a", count: 65)])
    func keys(key: String) async {
        await #expect(throws: Apti.FlowError.invalidPlacement) {
            try await ServicesBench().services.placement(key, timeout: 0.1)
        }
    }
}
