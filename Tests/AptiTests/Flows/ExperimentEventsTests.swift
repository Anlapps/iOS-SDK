import Foundation
import Testing
@testable import Apti

/// What the server's A/B tests read from the events. An exposure is a `screen_view` or a
/// `paywall_shown` with the variant's id and the decision's source; a purchase ties to it by a
/// `purchase_completed` with the placement, the decision's ids and the transaction id as a string.
@MainActor
@Suite("What an A/B test reads")
struct ExperimentEventsTests {
    static let decision: [String: Apti.AttributeValue] = [
        "publication_id": .string(Published.publication), "rule_index": .int(1), "variant_index": .int(1),
        "rule_id": .string("payers"), "variant_id": .string("b_yearly")
    ]

    @Test("A flow's show and the purchase in it carry the variant and where the decision came from")
    func flow() async throws {
        let bench = ServicesBench()
        await bench.transport.route("events", [Published.answer(["accepted": 0, "rejected": []])])
        let bundle = FlowBundle(flow: try FlowFixtures.flow("paywall"), assets: [:])
        let loaded = LoadedPlacement(
            key: "main", content: .flow(bundle, version: Published.version, fonts: [:]),
            eventProperties: Self.decision, source: .stored, waitMilliseconds: 0
        )
        let products = [
            "weekly": Apti.Product(id: "weekly", facts: .sample(price: 4.99, unit: .week)),
            "yearly": Apti.Product(id: "yearly", facts: .sample())
        ]
        let session = FlowSession(
            placement: Apti.Placement(loaded), flow: Apti.Flow(bundle: bundle), products: products, locale: "en",
            handler: FakeHandler([.purchased(nil)]), services: bench.services
        )
        session.start()
        session.tap("purchase")

        #expect(await eventually { await Self.sent(bench).contains { $0["name"] as? String == "purchase_completed" } })
        let events = await Self.sent(bench)
        for name in ["screen_view", "paywall_shown", "purchase_completed"] {
            let event = try #require(events.first { $0["name"] as? String == name })
            Self.expectDecision(event, source: "stored")
        }
    }

    @Test("A purchase on the app's own paywall names its decision, with its show logged or not")
    func customPaywall() async throws {
        let bench = ServicesBench()
        await bench.transport.route("events", [Published.answer(["accepted": 0, "rejected": []])])
        let placement = Apti.Placement(LoadedPlacement(
            key: "main", content: .customPaywall(products: ["weekly"], remoteConfig: nil),
            eventProperties: Self.decision, source: .server, waitMilliseconds: 0
        ))
        let product = Apti.Product(id: "weekly", facts: .sample())
        // No show logged, as when the user signed in after the paywall appeared.
        _ = await bench.services.purchase(product, shownIn: placement, handler: FakeHandler([.purchased(nil)]))
        bench.services.paywallShown(placement.context)
        _ = await bench.services.purchase(product, shownIn: placement, handler: FakeHandler([.purchased(nil)]))

        #expect(await eventually { await Self.sent(bench).count == 5 })
        let events = await Self.sent(bench)
        #expect(events.map { $0["name"] as? String } == [
            "purchase_started", "purchase_completed", "paywall_shown", "purchase_started", "purchase_completed"
        ])
        events.forEach { Self.expectDecision($0, source: "server") }
        let shows = events.map { ($0["properties"] as? [String: Any])?["presentation_id"] as? String }
        #expect(shows[0] == nil && shows[1] == nil)
        #expect(shows[2] != nil && shows[3] == shows[2] && shows[4] == shows[2])
    }

    @Test("The transaction id goes as a string: the server ties a number to nothing")
    func transactionId() async throws {
        let bench = ServicesBench()
        await bench.transport.route("events", [Published.answer(["accepted": 0, "rejected": []])])
        let placement = Apti.Placement(LoadedPlacement(
            key: "main", content: .customPaywall(products: ["weekly"], remoteConfig: nil),
            eventProperties: Self.decision, source: .server, waitMilliseconds: 0
        ))
        let completed = Apti.PurchaseOutcome.completed(product: "weekly", transactionId: 2_000_000_987_654_321)
        #expect(completed.name == "purchase_completed")
        #expect(completed.properties["transaction_id"] == .string("2000000987654321"))
        #expect(Apti.PurchaseOutcome.completed(product: "weekly", transactionId: nil).properties["transaction_id"] == nil)

        bench.services.track(completed.name, placement.context, presentationId: nil, properties: completed.properties)
        #expect(await eventually { await bench.transport.count("events") == 1 })
        let request = try #require(await bench.transport.requests.first { $0.path == "events" })
        let text = String(decoding: request.body, as: UTF8.self)
        // The server's own test of the text (tie.sql.ts): a digit right after the colon is a number.
        #expect(text.range(of: #""transaction_id"[[:space:]]*:[[:space:]]*-?[0-9]"#, options: .regularExpression) == nil)
        let event = try #require(await Self.sent(bench).first)
        let properties = try #require(event["properties"] as? [String: Any])
        #expect(properties["transaction_id"] as? String == "2000000987654321")
        Self.expectDecision(event, source: "server")
    }
}

private extension ExperimentEventsTests {
    /// Every event the bench sent, in order.
    static func sent(_ bench: ServicesBench) async -> [[String: Any]] {
        await bench.transport.requests.filter { $0.path == "events" }.flatMap { request -> [[String: Any]] in
            let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
            return body?["events"] as? [[String: Any]] ?? []
        }
    }

    static func expectDecision(_ event: [String: Any], source: String) {
        #expect(event["placement"] as? String == "main")
        let properties = event["properties"] as? [String: Any] ?? [:]
        #expect(properties["variant_id"] as? String == "b_yearly")
        #expect(properties["rule_id"] as? String == "payers")
        #expect(properties["publication_id"] as? String == Published.publication)
        #expect(properties["decision_source"] as? String == source)
    }
}
