import Foundation
import Testing
@testable import Apti

@Suite("Loading a placement")
struct PlacementLoaderTests {
    let bench = LoaderBench()
    let bundle = Published.bundle(title: "decided")
    let path = "placements/main"

    @Test("The published bundle of these tests is one the SDK reads")
    func readable() throws {
        #expect(try JSONDecoder().decode(FlowBundle.self, from: bundle).flow.screens.count == 1)
    }

    @Test("The server's decision is shown, with its properties and how long it took")
    func server() async throws {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        await bench.transport.route(path, [Published.flowDecision(bundle)])

        let placement = try #require(await bench.loader().load("main", timeout: nil))

        #expect(placement.title == "decided")
        #expect(placement.source == .server)
        #expect(placement.eventProperties["rule_id"] == .string("r0"))
        guard case .flow(_, let version, _) = placement.content else { return }
        #expect(version == Published.version)
        let request = try #require(await bench.transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.body.isEmpty)
        #expect(request.idempotencyKey == nil)
        #expect(request.profileId == testProfileId)
    }

    @Test("A fresh stored decision is shown without a request, also after a relaunch")
    func fresh() async throws {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        _ = await bench.loader().load("main", timeout: nil)
        await bench.cdn.setDown(true)

        let placement = try #require(await bench.loader().load("main", timeout: nil))

        #expect(placement.title == "decided")
        #expect(placement.source == .server)
        #expect(placement.waitMilliseconds == 0)
        #expect(await bench.transport.count(path) == 1)
    }

    @Test("Once its fresh time is over, or an answer about the profile came, it is asked for again")
    func freshnessEnds() async throws {
        let next = Published.bundle(title: "next")
        await bench.publish(Published.manifest([:]), bundles: [bundle, next])
        await bench.transport.route(path, [Published.flowDecision(bundle), Published.flowDecision(next)])
        let loader = bench.loader()
        _ = await loader.load("main", timeout: nil)

        await loader.endFreshness()
        #expect(await loader.load("main", timeout: nil)?.title == "next")

        bench.clock.advance(301)
        _ = await loader.load("main", timeout: nil)
        #expect(await bench.transport.count(path) == 3)
    }

    @Test("Without the server's answer the last decision is shown, for as long as it may be kept")
    func stored() async throws {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        let loader = bench.loader()
        _ = await loader.load("main", timeout: nil)
        await bench.transport.route(path, [.network])

        bench.clock.advance(3_600)
        let placement = try #require(await loader.load("main", timeout: 0.1))
        #expect(placement.title == "decided")
        #expect(placement.source == .stored)

        bench.clock.advance(2_592_000)
        #expect(await loader.load("main", timeout: 0.1) == nil)
    }

    @Test("Then the manifest on the device: the last rule's first variant")
    func manifest() async throws {
        let everyone = Published.bundle(title: "everyone")
        await bench.publish(
            Published.manifest(["main": Published.flowPlacement([
                Published.flowReference(bundle, minSdk: "0.1.0"), Published.flowReference(everyone, minSdk: "0.1.0")
            ])]),
            bundles: [everyone]
        )
        let loader = bench.loader()
        await loader.start()
        await loader.manifestRefresh?.value

        let placement = try #require(await loader.load("main", timeout: 0.2))

        #expect(placement.title == "everyone")
        #expect(placement.source == .manifest)
        #expect(placement.eventProperties["rule_index"] == .int(1))
        #expect(placement.eventProperties["rule_id"] == .string("r1"))
        #expect(placement.eventProperties["variant_index"] == .int(0))
        #expect(placement.eventProperties["publication_id"] == .string(Published.publication))
    }

    @Test("While the server is awaited, the manifest's flow is downloaded: a server too late leaves it to show")
    func manifestFlowDownloadedMeanwhile() async throws {
        let everyone = Published.bundle(title: "everyone")
        await bench.publish(
            Published.manifest(["main": Published.flowPlacement([Published.flowReference(everyone, minSdk: "0.1.0")])]),
            bundles: [everyone]
        )
        let loader = bench.loader()
        await loader.start()
        await loader.manifestRefresh?.value
        await bench.cdn.setDelay(0.15)
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        await bench.transport.setDelay(1)

        let placement = try #require(await loader.load("main", timeout: 0.4))
        #expect(placement.title == "everyone")
        #expect(placement.source == .manifest)
    }

    @Test("So it is when the manifest itself arrives during the wait")
    func manifestArrivesDuringTheWait() async throws {
        let everyone = Published.bundle(title: "everyone")
        await bench.publish(
            Published.manifest(["main": Published.flowPlacement([Published.flowReference(everyone, minSdk: "0.1.0")])]),
            bundles: [everyone]
        )
        await bench.cdn.setDelay(0.1)
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        await bench.transport.setDelay(1)
        let loader = bench.loader()
        await loader.start()

        let placement = try #require(await loader.load("main", timeout: 0.5))
        #expect(placement.title == "everyone")
    }

    @Test("A change no audience of the manifest reads leaves the decisions fresh")
    func unreadChange() async throws {
        let audience: [String: Any] = ["all": [["not": ["attr": "custom", "key": "plan", "op": "eq", "value": "gold"]]]]
        await bench.publish(
            Published.manifest(["main": Published.flowPlacement([Published.flowReference(bundle)], audience: audience)]),
            bundles: [bundle]
        )
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        let loader = bench.loader()
        await loader.start()
        await loader.manifestRefresh?.value
        _ = await loader.load("main", timeout: nil)

        await loader.endFreshness(after: .none)
        await loader.endFreshness(after: .custom(["appsflyer_id"]))
        _ = await loader.load("main", timeout: nil)
        #expect(await bench.transport.count(path) == 1)

        await loader.endFreshness(after: .custom(["plan"]))
        _ = await loader.load("main", timeout: nil)
        #expect(await bench.transport.count(path) == 2)
    }

    @Test("Without a manifest to tell what audiences read, a custom attribute ends the freshness")
    func customChangeWithoutManifest() async throws {
        await bench.cdn.set(Published.bundle(title: "decided"), at: "b/\(FlowFiles.sha256(bundle)).json")
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        let loader = bench.loader()
        _ = await loader.load("main", timeout: nil)

        await loader.endFreshness(after: .custom(["appsflyer_id"]))
        _ = await loader.load("main", timeout: nil)
        #expect(await bench.transport.count(path) == 2)
    }

    @Test("A fresh decision reads the manifest again only when it was read a while ago")
    func freshHitKeepsManifest() async throws {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        await bench.transport.route(path, [Published.flowDecision(bundle, fresh: 3_600)])
        let loader = bench.loader()
        await loader.start()
        await loader.manifestRefresh?.value
        for _ in 1...3 {
            _ = await loader.load("main", timeout: nil)
            await loader.manifestRefresh?.value
        }
        #expect(await bench.cdn.fetched.filter { $0.hasPrefix("m/") }.count == 1)

        bench.clock.advance(301)
        _ = await loader.load("main", timeout: nil)
        await loader.manifestRefresh?.value
        #expect(await bench.cdn.fetched.filter { $0.hasPrefix("m/") }.count == 2)
    }

    @Test("A flow for a newer SDK gives its fallback, and without one nothing")
    func minSdk() throws {
        let old = Published.bundle(title: "old")
        let fallback: [String: Any] = ["bundle": FlowFiles.sha256(old), "minSdk": "0.1.0", "components": ["text"]]
        func decision(_ reference: [String: Any]) throws -> PlacementDecision.Offline? {
            let data = Published.json(Published.manifest(["main": Published.flowPlacement([reference])]))
            return try JSONDecoder().decode(FlowManifest.self, from: data).decision(for: "main", sdkVersion: "0.3.0")
        }

        let shown = try decision(Published.flowReference(bundle, minSdk: "1.0.0", fallback: fallback))
        #expect(shown?.content == .flow(bundle: FlowFiles.sha256(old), version: nil))
        #expect(try decision(Published.flowReference(bundle, minSdk: "1.0.0")) == nil)
    }

    @Test("Last comes the file built into the app, with its bundle and fonts inside")
    func fallbackFile() async throws {
        let font = Data("font".utf8)
        let hash = FlowFiles.sha256(font)
        let packed = Published.bundle(title: "packed", fontHash: hash)
        let manifest = Published.manifest(["main": Published.flowPlacement([Published.flowReference(packed, minSdk: "0.1.0")])])
        let file = Published.json([
            "schemaVersion": 1, "manifest": manifest,
            "bundles": [FlowFiles.sha256(packed): try JSONSerialization.jsonObject(with: packed)],
            "assets": [hash: ["kind": "font", "contentType": "font/ttf", "base64": font.base64EncodedString()]]
        ])
        try FileManager.default.createDirectory(at: bench.folder.url, withIntermediateDirectories: true)
        let url = bench.folder.url.appendingPathComponent("fallback.json")
        try file.write(to: url)
        await bench.cdn.setDown(true)

        let placement = try #require(await bench.loader(fallback: url).load("main", timeout: 0.1))

        #expect(placement.title == "packed")
        #expect(placement.source == .fallbackFile)
        guard case .flow(_, _, let fonts) = placement.content else { return }
        #expect(try Data(contentsOf: #require(fonts[hash])) == font)
    }

    @Test("Nothing anywhere: no placement, and no longer than the wait")
    func nothing() async {
        await bench.cdn.setDown(true)
        let started = ContinuousClock.now
        #expect(await bench.loader().load("main", timeout: 0.2) == nil)
        #expect(started.duration(to: .now) < .seconds(1))
    }

    @Test("The server's none is final, though the device has a flow", arguments: [
        "missing", "disabled", "no_audience", "unsupported"
    ])
    func none(reason: String) async throws {
        await bench.publish(
            Published.manifest(["main": Published.flowPlacement([Published.flowReference(bundle, minSdk: "0.1.0")])]),
            bundles: [bundle]
        )
        await bench.transport.route(path, [Published.noneDecision(reason)])
        let loader = bench.loader()
        await loader.start()
        await loader.manifestRefresh?.value

        #expect(await loader.load("main", timeout: nil)?.noneReason == reason)
    }

    @Test("A flow no released SDK draws is shown in the sandbox to an app that asks for such flows", arguments: [
        (true, WireEnvironment.sandbox, "9999.0.0", true), (false, .sandbox, "9999.0.0", false),
        (true, .production, "9999.0.0", false), (true, .sandbox, "9998.0.0", false)
    ])
    func unreleased(asked: Bool, environment: WireEnvironment, minSdk: String, isShown: Bool) async throws {
        let manifest = Published.manifest(["main": Published.flowPlacement([Published.flowReference(bundle, minSdk: minSdk)])])
        await bench.publish(manifest, bundles: [bundle])
        await bench.cdn.set(Published.json(manifest), at: "m/t/v1.json")
        await bench.transport.route(path, [Published.noneDecision("unsupported")])
        let loader = bench.loader(environment: environment, unreleased: asked)
        await loader.start()
        await loader.manifestRefresh?.value

        // The second one is the stored decision, still fresh.
        for _ in 1...2 {
            let placement = try #require(await loader.load("main", timeout: nil))
            #expect(placement.title == (isShown ? "decided" : nil))
            #expect(placement.noneReason == (isShown ? nil : "unsupported"))
            #expect(placement.source == (isShown ? .manifest : .server))
        }
    }

    @Test("Only the server's word that the SDK is too old gives way to such a flow", arguments: ["disabled", "no_audience"])
    func unreleasedButHidden(reason: String) async throws {
        await bench.publish(
            Published.manifest(["main": Published.flowPlacement([Published.flowReference(bundle, minSdk: "9999.0.0")])]),
            bundles: [bundle]
        )
        await bench.transport.route(path, [Published.noneDecision(reason)])
        let loader = bench.loader(unreleased: true)
        await loader.start()
        await loader.manifestRefresh?.value

        #expect(await loader.load("main", timeout: nil)?.noneReason == reason)
    }

    @Test("Offline, a placement switched off in the device's manifest shows nothing, a stored flow neither")
    func disabledOffline() async throws {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        let loader = bench.loader()
        _ = await loader.load("main", timeout: nil)
        await loader.manifestRefresh?.value

        await bench.publish(Published.manifest([
            "main": Published.flowPlacement([Published.flowReference(bundle, minSdk: "0.1.0")], enabled: false)
        ]))
        await loader.start()
        await loader.manifestRefresh?.value
        await loader.endFreshness()
        await bench.transport.route(path, [.network])

        #expect(await loader.load("main", timeout: 0.1)?.noneReason == "disabled")
    }

    @Test("Offline, an app whose manifest is gone from the CDN shows nothing")
    func flowsOff() async throws {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        let loader = bench.loader()
        _ = await loader.load("main", timeout: nil)
        await bench.cdn.set(nil, at: "m/t/v1.sandbox.json")
        await loader.start()
        await loader.manifestRefresh?.value
        await loader.endFreshness()
        await bench.transport.route(path, [.network])

        #expect(await loader.load("main", timeout: 0.1)?.noneReason == "missing")
        // The mark outlives the process.
        #expect(await bench.loader().load("main", timeout: 0.1)?.noneReason == "missing")
    }

    @Test("An unknown profile is registered, and the decision asked for again in the same wait")
    func unknownProfile() async throws {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        let unknown = Published.answer(["error": ["code": "profile_not_found", "message": "no"]], status: 404)
        await bench.transport.route(path, [unknown, Published.flowDecision(bundle)])

        #expect(await bench.loader().load("main", timeout: nil)?.title == "decided")
        #expect(bench.registered.withLock { $0 } == 1)
    }

    @Test("Any other answer is no answer", arguments: [404, 429, 500, 503])
    func otherAnswers(status: Int) async {
        await bench.cdn.setDown(true)
        await bench.transport.route(path, [Published.answer(["error": ["code": "internal", "message": "no"]], status: status)])
        #expect(await bench.loader().load("main", timeout: 0.3) == nil)
        #expect(await bench.transport.count(path) == 1)
    }

    @Test("A profile that could not be registered asks for nothing")
    func noRegistration() async {
        await bench.cdn.setDown(true)
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        #expect(await bench.loader(canRegister: false).load("main", timeout: 0.2) == nil)
        #expect(await bench.transport.requests.isEmpty)
    }

    @Test("A lost request is sent again while the wait lasts")
    func retried() async {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        await bench.transport.route(path, [.network, .network, Published.flowDecision(bundle)])
        #expect(await bench.loader().load("main", timeout: 1)?.title == "decided")
    }

    @Test("An answer after the wait is over is stored for the next showing")
    func late() async throws {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        await bench.transport.setDelay(0.3)
        let loader = bench.loader()

        #expect(await loader.load("main", timeout: 0.05)?.title == nil)
        try await Task.sleep(for: .seconds(0.5))
        #expect(await loader.load("main", timeout: 1)?.title == "decided")
        #expect(await bench.transport.count(path) == 1)
    }

    @Test("Two askers of one placement share one request")
    func shared() async {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        await bench.transport.setDelay(0.05)
        let loader = bench.loader()
        async let first = loader.load("main", timeout: 1)
        async let second = loader.load("main", timeout: 1)
        #expect(await [first?.title, second?.title] == ["decided", "decided"])
        #expect(await bench.transport.count(path) == 1)
    }

    @Test("A decision of another publication brings its manifest")
    func newPublication() async throws {
        await bench.publish(Published.manifest([:], publication: "old"), bundles: [bundle])
        let loader = bench.loader()
        await loader.start()
        await loader.manifestRefresh?.value
        await bench.publish(Published.manifest([:], productAccess: ["p.year": "premium"]))
        await bench.transport.route(path, [Published.flowDecision(bundle)])

        _ = await loader.load("main", timeout: nil)
        #expect(await loader.appleAccess() == ["p.year": "premium"])
    }

    @Test("A file whose bytes are not its hash is not used")
    func forged() async {
        await bench.publish(Published.manifest([:]))
        await bench.cdn.set(Published.bundle(title: "forged"), at: "b/\(FlowFiles.sha256(bundle)).json")
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        #expect(await bench.loader().load("main", timeout: 0.3) == nil)
    }

    @Test("Another profile's decisions are not this one's")
    func otherProfile() async {
        await bench.publish(Published.manifest([:]), bundles: [bundle])
        await bench.transport.route(path, [Published.flowDecision(bundle)])
        _ = await bench.loader().load("main", timeout: nil)
        await bench.cdn.setDown(true)
        await bench.transport.route(path, [.network])
        #expect(await bench.loader(profileId: "11111111-2222-4333-8444-555555555555").load("main", timeout: 0.1) == nil)
    }

    @Test("A custom paywall comes with its products and remote config, unread")
    func customPaywall() async throws {
        await bench.publish(Published.manifest([:]))
        await bench.transport.route(path, [Published.answer([
            "placement": "main", "kind": "custom_paywall", "publication_id": Published.publication,
            "products": ["p.week", "p.year"], "remote_config": ["title": "Hi", "count": 3, "on": true, "list": [1, 2.5]],
            "event_properties": ["rule_index": 0, "rule_id": "payers", "variant_id": "yearly_first"],
            "fresh_seconds": 300, "keep_seconds": 2_592_000
        ])])

        let placement = Apti.Placement(try #require(await bench.loader().load("main", timeout: nil)))

        #expect(placement.ruleId == "payers")
        #expect(placement.variantId == "yearly_first")
        guard case .customPaywall(let paywall) = placement.content else {
            Issue.record("not a custom paywall")
            return
        }
        #expect(paywall.productIds == ["p.week", "p.year"])
        #expect(placement.remoteConfig["title"] as? String == "Hi")
        #expect(placement.remoteConfig["count"] as? Int == 3)
        #expect(placement.context.properties["decision_source"] == .string("server"))
    }

    @Test("A flow's placement and a switched off one have their remote config too, as published")
    func remoteConfigOfFlow() async throws {
        struct Switches: Decodable { let showOnboarding: Bool }
        let bundle = Published.bundle(title: "A")
        var flow = Published.flowPlacement([Published.flowReference(bundle)])
        flow["remoteConfig"] = ["showOnboarding": false]
        await bench.publish(Published.manifest(["main": flow]), bundles: [bundle])

        await bench.transport.route(path, [Published.flowDecision(bundle)])
        let shown = Apti.Placement(try #require(await bench.loader().load("main", timeout: nil)))
        #expect(try shown.remoteConfig(as: Switches.self).showOnboarding == false)

        await bench.transport.route(path, [Published.noneDecision("disabled")])
        let off = Apti.Placement(try #require(await bench.loader(profileId: "11111111-2222-4333-8444-555555555555").load("main", timeout: nil)))
        guard case .none(.disabled) = off.content else {
            Issue.record("shown")
            return
        }
        #expect(off.remoteConfig["showOnboarding"] as? Bool == false)
    }

    @Test("Versions compare as the server compares them")
    func versions() throws {
        struct Pair: Decodable { let a: String; let b: String; let expected: Int }
        let pairs: [Pair] = try FlowFixtures.decode("versions")
        #expect(pairs.count > 5)
        for pair in pairs {
            #expect(VersionOrder.compare(pair.a, pair.b).rawValue == pair.expected, "\(pair.a) and \(pair.b)")
        }
    }

    @Test("The manifest's path is made from the key's middle part")
    func manifestPath() {
        #expect(HTTPCDN.manifestPath(apiKey: "pub_my_app_0123", environment: .production) == "m/my_app/v1.json")
        #expect(HTTPCDN.manifestPath(apiKey: "pub_app_0123", environment: .sandbox) == "m/app/v1.sandbox.json")
        #expect(HTTPCDN.manifestPath(apiKey: "nonsense", environment: .sandbox) == nil)
    }

    @Test("Files nobody opened for two months go")
    func eviction() throws {
        let files = bench.files
        let data = Data("x".utf8)
        let url = try #require(files.keep(data, .bundle, hash: FlowFiles.sha256(data)))
        files.evict(olderThan: 100, now: Date())
        #expect(FileManager.default.fileExists(atPath: url.path))
        files.evict(olderThan: 100, now: Date().addingTimeInterval(200))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
