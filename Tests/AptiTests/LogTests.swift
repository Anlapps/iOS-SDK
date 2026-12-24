import Foundation
import Testing
@testable import Apti

/// What a developer reads in the console: each step that went through, not only what went wrong,
/// and never the key, the profile id, a transaction or a custom attribute's value.
@MainActor
@Suite("What the SDK writes to its log")
struct LogTests {
    let recorder = LogRecorder()
    let folder = TemporaryFolder()

    // MARK: The launch and the profile

    @Test("Activation is written with the SDK's version and who buys")
    func activation() async {
        let probe = ActivationProbe(resolutions: [.resolved(ProfileIdentity(profileId: testProfileId, firstSeen: testNow))])
        let activation = probe.makeActivation(log: recorder.log())
        activation.activate(Apti.Configuration(apiKey: "pub_t_0").with(purchaseMode: .sdk))
        await activation.waitUntilIdle()

        let line = recorder.lines(.info, containing: "Activated")
        #expect(line.count == 1)
        #expect(line.first?.contains(Apti.sdkVersion) == true)
        #expect(line.first?.contains("the SDK buys") == true)
    }

    @Test("The server taking the profile is written with what it carried; custom attributes by key only")
    func profileTaken() async {
        let engine = makeEngine(log: recorder.log())
        await engine.start()
        await engine.waitUntilIdle()
        await engine.updateProfile(Apti.ProfileParameters().with(customAttribute: .string("gold"), forKey: "plan"))
        await engine.waitUntilIdle()

        let taken = recorder.lines(.info, containing: "The server took the profile")
        #expect(taken.first == "The server took the profile with the Apple Ads token")
        #expect(taken.contains("The server took the profile with custom attributes: plan"))
        #expect(!recorder.lines.contains { $0.text.contains("gold") })
    }

    @Test("A profile that could not go is written as waiting")
    func profileWaits() async {
        let transport = FakeTransport(script: Array(repeating: .network, count: RetryPolicy.maxAttempts))
        let engine = makeEngine(transport: transport, log: recorder.log())
        await engine.start()
        await engine.waitUntilIdle()

        #expect(recorder.lines(.info, containing: "The profile could not be sent").count == 1)
        #expect(recorder.lines(.info, containing: "The server took the profile").isEmpty)
    }

    // MARK: Purchases

    @Test("A transactions report the server took is written by its count and source, not by its ids")
    func reportTaken() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport, log: recorder.log())
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([http(200, body: #"{"profile":{},"accepted":["2000000123"],"rejected":[]}"#)])
        await engine.reportPurchase(ReportItem(jws: "jws-2000000123", transactionId: "2000000123", environment: .production))
        await engine.waitUntilIdle()

        #expect(recorder.lines(.info, containing: "The server took 1 transaction of a purchase").count == 1)
        #expect(!recorder.lines.contains { $0.text.contains("2000000123") })
    }

    @Test("A transaction the server refused is written with its reason")
    func reportRefused() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport, log: recorder.log())
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript([http(
            200, body: #"{"profile":{},"accepted":[],"rejected":[{"transaction_id":"2000000123","code":"wrong_bundle"}]}"#
        )])
        await engine.reportPurchase(ReportItem(jws: "jws-2000000123", transactionId: "2000000123", environment: .production))
        await engine.waitUntilIdle()

        #expect(recorder.lines(.warning, containing: "The server refused 1 transaction: wrong_bundle").count == 1)
    }

    @Test("Purchases that could not go are written as waiting")
    func reportsWait() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport, log: recorder.log())
        await engine.start()
        await engine.waitUntilIdle()
        await transport.setScript(Array(repeating: .network, count: RetryPolicy.maxAttempts))
        await engine.reportPurchase(ReportItem(jws: "jws-2000000123", transactionId: "2000000123", environment: .production))
        await engine.waitUntilIdle()

        #expect(recorder.lines(.info, containing: "Purchases could not be sent").count == 1)
    }

    @Test("Products the App Store did not return are written as a warning")
    func missingProducts() async {
        let bench = ServicesBench(products: FakeProducts(returned: ["p.year": .sample()]), log: recorder.log())
        _ = await bench.services.products(["p.week", "p.year"], timeout: 0.1)

        #expect(recorder.lines(.warning, containing: "The App Store did not return 1 of 2 products: p.week").count == 1)
    }

    @Test("A purchase and a restore are written with how they ended")
    func purchaseAndRestore() async {
        let bench = ServicesBench(log: recorder.log())
        let product = Apti.Product(id: "weekly", facts: .sample())
        _ = await bench.services.purchase(product, shownIn: nil, handler: FakeHandler([.cancelled]))
        _ = await bench.services.restore(handler: FakeHandler(restore: .nothingToRestore))

        #expect(recorder.lines(.info, containing: "Purchase of weekly: cancelled").count == 1)
        #expect(recorder.lines(.info, containing: "Restore: nothing to restore").count == 1)
    }

    // MARK: Placements

    @Test("A placement is written with what it shows, the variant and where the answer came from")
    func placement() async throws {
        let bench = ServicesBench(log: recorder.log())
        await bench.transport.route("placements/main", [Published.answer([
            "placement": "main", "kind": "custom_paywall", "publication_id": Published.publication,
            "products": ["p.week", "p.year"],
            "event_properties": ["rule_index": 0, "rule_id": "payers", "variant_id": "yearly_first"],
            "fresh_seconds": 300, "keep_seconds": 2_592_000
        ])])

        _ = try await bench.services.placement("main", timeout: 1)

        let line = try #require(recorder.lines(.info, containing: "Placement main:").first)
        #expect(line.contains("the app's own paywall with 2 products"))
        #expect(line.contains("variant yearly_first"))
        #expect(line.contains("from the server"))
    }

    @Test("A placement that cannot be had, and a key that is not one, are written as warnings")
    func placementFails() async {
        let bench = ServicesBench(log: recorder.log())
        await #expect(throws: Apti.FlowError.unavailable) { try await bench.services.placement("main", timeout: 0.1) }
        await #expect(throws: Apti.FlowError.invalidPlacement) { try await bench.services.placement("Main-1", timeout: 0.1) }

        #expect(recorder.lines(.warning, containing: "Placement main: no answer in time").count == 1)
        #expect(recorder.lines(.warning, containing: "\"Main-1\"").count == 1)
    }

    @Test("Preloading is written with the keys, and each placement as it is ready")
    func preload() async {
        let bench = ServicesBench(log: recorder.log())
        await bench.transport.route("placements/main", [Published.noneDecision("no_audience")])

        await bench.services.preload(["main"])

        #expect(recorder.lines(.debug, containing: "Preloading main").count == 1)
        #expect(recorder.lines(.info, containing: "Placement main: nothing of ours (no_audience)").count == 1)
    }

    @Test("An app with nothing published is written once its manifest is asked for")
    func noManifest() async {
        let loader = LoaderBench(folder: folder).loader(log: recorder.log())
        await loader.start()
        await loader.settleManifest()

        #expect(recorder.lines(.info, containing: "The CDN has no flows for this app").count == 1)
    }

    @Test("A manifest read is written with how many placements it has")
    func manifestRead() async {
        let bench = LoaderBench(folder: folder)
        await bench.publish(Published.manifest([:]))
        let loader = bench.loader(log: recorder.log())
        await loader.start()
        await loader.settleManifest()

        #expect(recorder.lines(.debug, containing: "The flows' manifest for sandbox was read: 0 placements").count == 1)
    }

    // MARK: Events

    @Test("An event is written when it is queued, and again when the server took it")
    func eventQueued() async {
        let bench = ServicesBench(log: recorder.log())
        await bench.transport.route("events", [Published.answer(["accepted": 1, "rejected": []])])
        let placement = Apti.Placement(LoadedPlacement(
            key: "main", content: .customPaywall(products: ["weekly"], remoteConfig: nil),
            eventProperties: [:], source: .server, waitMilliseconds: 0
        ))

        bench.services.paywallShown(placement.context)

        #expect(recorder.lines(.debug, containing: "Event paywall_shown in main").count == 1)
        #expect(await eventually { !recorder.lines(.info, containing: "The server took 1 event: paywall_shown in main").isEmpty })
    }

    @Test("The events the server took are written by name and placement; those it refused are not")
    func eventsTaken() async {
        let transport = RoutedTransport()
        await transport.route("events", [Published.answer(["accepted": 2, "rejected": [["index": 1, "reason": "too_old"]]])])
        let queue = queue(transport)
        queue.send(SDKEvent(id: UUID(), occurredAt: testNow, name: "paywall_shown", placement: "main", properties: [:]))
        queue.send(SDKEvent(id: UUID(), occurredAt: testNow, name: "screen_view", placement: "onboarding", properties: [:]))
        queue.send(SDKEvent(id: UUID(), occurredAt: testNow, name: "screen_view", placement: "onboarding", properties: [:]))
        queue.send(SDKEvent(id: UUID(), occurredAt: testNow, name: "screen_view", placement: "onboarding", properties: [:]))

        #expect(await eventually { !recorder.lines(.info, containing: "The server took").isEmpty })
        #expect(recorder.lines(.info, containing: "The server took") == [
            "The server took 3 events: paywall_shown in main, screen_view ×2 in onboarding"
        ])
    }

    @Test("Events that could not go are written as waiting")
    func eventsWait() async {
        let transport = RoutedTransport()
        let queue = queue(transport)
        queue.send(SDKEvent(id: UUID(), occurredAt: testNow, name: "paywall_shown", placement: "main", properties: [:]))

        #expect(await eventually { !recorder.lines(.info, containing: "1 event could not be sent").isEmpty })
    }

    // MARK: Sign-in and access

    @Test("A sign-in, a sign-out and the access levels they bring are written")
    func signIn() async throws {
        let other = "11111111-2222-4333-8444-555555555555"
        let device = DeviceBench(log: recorder.log())
        await device.serve(testProfileId)
        await device.activate()
        await device.serve(other, user: "u-1", isPremium: true)
        await device.identified(as: other)

        try await device.activation.identify("u-1")
        await device.activation.waitUntilIdle()
        #expect(recorder.lines(.info, containing: "identify: the device goes over to the user's profile").count == 1)
        #expect(await eventually { !recorder.lines(.info, containing: "Access: premium until 2027-06-01").isEmpty })

        try await device.activation.logout()
        #expect(recorder.lines(.info, containing: "logout: the device goes on with a new profile").count == 1)
        #expect(!recorder.lines.contains { $0.text.contains(testProfileId) || $0.text.contains(other) })
    }

    // MARK: What never goes

    @Test("Nothing written names the key, the profile, the user or the Apple Ads token")
    func privacy() async {
        let engine = makeEngine(log: recorder.log())
        await engine.start()
        await engine.updateProfile(Apti.ProfileParameters().with(customerUserId: "u-1"))
        await engine.waitUntilIdle()

        #expect(!recorder.lines.isEmpty)
        #expect(recorder.lines(.info, containing: "its customer user id").count == 1)
        #expect(!recorder.lines.contains { line in
            [testProfileId, "pub_t_0", "u-1", "asa-1"].contains { line.text.contains($0) }
        })
    }
}

private extension LogTests {
    func queue(_ transport: RoutedTransport) -> EventQueue {
        EventQueue(
            transport: transport, journal: EventJournal(directory: folder.url), origin: { .test },
            now: { testNow }, log: recorder.log(), settings: EventQueue.Settings(gatherTime: 0.01, retryInterval: 0.05)
        )
    }
}
