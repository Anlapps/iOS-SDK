import Foundation
import Testing
@testable import Apti

/// Apple's record for a tap-through install, as `asa_*` fields.
let appleAdsAttributed: [String: Apti.AttributeValue] = [
    "asa_attribution": true,
    "asa_org_id": 40_669_820,
    "asa_campaign_id": 542_370_539,
    "asa_ad_group_id": 542_317_095,
    "asa_keyword_id": 87_675_432,
    "asa_ad_id": 542_317_136,
    "asa_country_or_region": "US",
    "asa_conversion_type": "Download",
    "asa_claim_type": "Click"
]

/// Apple's attribution API: the request and how its answers read.
@Suite struct AppleAdsAPITests {
    @Test func requestPostsTheBareToken() throws {
        let request = AppleAdsAttributionAPI.makeRequest(token: "tok-1")
        #expect(request.url?.absoluteString == "https://api-adservices.apple.com/api/v1/")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "text/plain")
        #expect(request.httpBody == Data("tok-1".utf8))
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func attributedRecordBecomesAsaFields() {
        let body = #"""
        {"attribution":true,"orgId":40669820,"campaignId":542370539,"conversionType":"Download",
         "clickDate":"2020-04-08T17:17Z","claimType":"Click","adGroupId":542317095,"countryOrRegion":"US",
         "keywordId":87675432,"adId":542317136,"supplyPlacement":"APPSTORE_SEARCH_RESULTS",
         "nested":{"a":1},"gone":null}
        """#
        let answer = AppleAdsAttributionAPI.answer(status: 200, body: Data(body.utf8))
        var expected = appleAdsAttributed
        expected["asa_click_date"] = "2020-04-08T17:17Z"
        expected["asa_supply_placement"] = "APPSTORE_SEARCH_RESULTS"
        #expect(answer == .record(expected))
    }

    @Test func installNotFromAppleAds() {
        let answer = AppleAdsAttributionAPI.answer(status: 200, body: Data(#"{"attribution":false}"#.utf8))
        #expect(answer == .record(["asa_attribution": false]))
    }

    @Test(arguments: [
        (400, "{}", AppleAdsAnswer.invalidToken),
        (404, "{}", AppleAdsAnswer.notFound),
        (500, "{}", AppleAdsAnswer.unavailable),
        (503, "", AppleAdsAnswer.unavailable),
        (200, "<html></html>", AppleAdsAnswer.unavailable),
        (200, #"{"orgId":1}"#, AppleAdsAnswer.unavailable)
    ])
    func otherAnswers(status: Int, body: String, expected: AppleAdsAnswer) {
        #expect(AppleAdsAttributionAPI.answer(status: status, body: Data(body.utf8)) == expected)
    }
}

/// The `attribution` object: the app's own fields plus Apple's.
@Suite struct AppleAdsComposeTests {
    let appsFlyer: [String: Apti.AttributeValue] = [
        "source": "appsflyer", "network": "Facebook Ads", "campaign_id": "af-9", "af_status": "Non-organic"
    ]

    @Test func appleAdsAloneNamesItsSource() {
        let payload = AppleAdsAttribution.compose(app: nil, appleAds: appleAdsAttributed)
        var expected = appleAdsAttributed
        expected["source"] = "apple_search_ads"
        expected["network"] = "Apple Search Ads"
        expected["campaign_id"] = "542370539"
        #expect(payload == expected)
    }

    @Test func appsFlyerKeepsItsFieldsAndGetsAppleAds() {
        let payload = AppleAdsAttribution.compose(app: appsFlyer, appleAds: appleAdsAttributed)
        #expect(payload == appsFlyer.merging(appleAdsAttributed) { $1 })
    }

    @Test func notAttributedAddsOnlyTheMarker() {
        #expect(AppleAdsAttribution.compose(app: nil, appleAds: ["asa_attribution": false]) == ["asa_attribution": false])
        #expect(AppleAdsAttribution.compose(app: appsFlyer, appleAds: ["asa_attribution": false])
            == appsFlyer.merging(["asa_attribution": false]) { $1 })
    }

    /// Before Apple answers, the app's payload goes exactly as it is.
    @Test func withoutAppleAdsTheAppPayloadIsUnchanged() {
        #expect(AppleAdsAttribution.compose(app: appsFlyer, appleAds: nil) == appsFlyer)
    }

    @Test func overLimitDropsTheAppsExtraKeysFirst() throws {
        var big: [String: Apti.AttributeValue] = ["source": "appsflyer", "network": "m"]
        for index in 0..<16 {
            big[String(format: "k%02d", index)] = .string(String(repeating: "x", count: 1_000))
        }
        let app = Apti.Attribution(source: "appsflyer", network: "m", extra: big).wirePayload()
        let payload = AppleAdsAttribution.compose(app: app, appleAds: appleAdsAttributed)

        let size = try JSONEncoder().encode(payload).count
        #expect(size <= ProfileLimits.maxAttributionBytes)
        #expect(payload["source"] == "appsflyer")
        #expect(payload["k00"] != nil)
        #expect(payload["k15"] == nil)
        for (key, value) in appleAdsAttributed {
            #expect(payload[key] == value)
        }
    }
}

/// The SDK asks Apple itself and sends the answer in the profile's `attribution`.
@Suite struct EngineAppleAdsTests {
    func attribution(_ request: TransportRequest) -> [String: Any]? {
        json(request)["attribution"] as? [String: Any]
    }

    @Test func resolvedRecordIsSent() async throws {
        let appleAds = FakeAppleAds([.record(appleAdsAttributed)])
        let store = MemoryStateStore()
        let transport = FakeTransport()
        let engine = makeEngine(store: store, transport: transport, appleAds: appleAds)
        await engine.start()
        await engine.waitUntilIdle()

        #expect(await appleAds.tokens == ["asa-1"])
        let sent = try #require(await transport.requests.compactMap(attribution).last)
        #expect(sent["source"] as? String == "apple_search_ads")
        #expect(sent["network"] as? String == "Apple Search Ads")
        #expect(sent["campaign_id"] as? String == "542370539")
        #expect(sent["asa_attribution"] as? Bool == true)
        #expect(sent["asa_campaign_id"] as? Int == 542_370_539)
        #expect(sent["asa_keyword_id"] as? Int == 87_675_432)
        #expect(store.load().appleAds?.fields == appleAdsAttributed)
        #expect(store.load().pending.attribution == nil)
    }

    /// The token is read once a launch: the lookup and the registration share it.
    @Test func tokenReadOncePerLaunch() async {
        let adServices = FakeAdServices()
        let engine = makeEngine(adServices: adServices, appleAds: FakeAppleAds([.record(appleAdsAttributed)]))
        await engine.start()
        await engine.waitUntilIdle()
        #expect(adServices.calls == 1)
    }

    /// AppsFlyer's attribution went out on an earlier launch, before Apple answered.
    @Test func appsFlyerFirstThenAppleAds() async throws {
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, appleAds: FakeAppleAds([.unavailable]))
        await engine.start()
        await engine.updateAttribution(Apti.Attribution(source: "appsflyer", network: "Facebook Ads"))
        await engine.waitUntilIdle()
        #expect(store.load().deliveredAttributionHash != nil)

        let transport = FakeTransport()
        let relaunched = makeEngine(store: store, transport: transport, appleAds: FakeAppleAds([.record(appleAdsAttributed)]))
        await relaunched.start()
        await relaunched.waitUntilIdle()

        let sent = try #require(await transport.requests.compactMap(attribution).last)
        #expect(sent["source"] as? String == "appsflyer")
        #expect(sent["network"] as? String == "Facebook Ads")
        #expect(sent["asa_campaign_id"] as? Int == 542_370_539)
    }

    @Test func appleAdsFirstThenAppsFlyer() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport, appleAds: FakeAppleAds([.record(appleAdsAttributed)]))
        await engine.start()
        await engine.waitUntilIdle()
        await engine.updateAttribution(Apti.Attribution(source: "appsflyer", network: "Apple Search Ads", campaign: "spring"))
        await engine.waitUntilIdle()

        let sent = try #require(await transport.requests.compactMap(attribution).last)
        #expect(sent["source"] as? String == "appsflyer")
        #expect(sent["campaign"] as? String == "spring")
        #expect(sent["asa_ad_group_id"] as? Int == 542_317_095)

        let count = await transport.requests.count
        await engine.updateAttribution(Apti.Attribution(source: "appsflyer", network: "Apple Search Ads", campaign: "spring"))
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == count)
    }

    /// Asked too soon after the token: Apple's guidance, three tries five seconds apart.
    @Test func notFoundIsAskedAgainFiveSecondsLater() async throws {
        let clock = TestClock()
        let appleAds = FakeAppleAds([.notFound, .notFound, .record(["asa_attribution": false])])
        let store = MemoryStateStore()
        let transport = FakeTransport()
        let engine = makeEngine(store: store, transport: transport, clock: clock, appleAds: appleAds)
        await engine.start()
        await engine.waitUntilIdle()

        #expect(await appleAds.tokens.count == 3)
        #expect(clock.sleeps == [5, 5])
        #expect(store.load().appleAds?.fields == ["asa_attribution": false])
        let sent = try #require(await transport.requests.compactMap(attribution).last)
        #expect(sent["asa_attribution"] as? Bool == false)
        #expect(sent["source"] == nil)
    }

    @Test func threeNotFoundsCountAsOneFailedLookup() async {
        let appleAds = FakeAppleAds([.notFound, .notFound, .notFound, .notFound])
        let store = MemoryStateStore()
        let transport = FakeTransport()
        let engine = makeEngine(store: store, transport: transport, appleAds: appleAds)
        await engine.start()
        await engine.waitUntilIdle()

        #expect(await appleAds.tokens.count == 3)
        #expect(store.load().appleAds == AppleAdsState(fields: nil, failedLookups: 1))
        #expect(await transport.requests.allSatisfy { json($0)["attribution"] == nil })
    }

    @Test func invalidTokenCountsAsAFailedLookup() async {
        let appleAds = FakeAppleAds([.invalidToken])
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, appleAds: appleAds)
        await engine.start()
        await engine.waitUntilIdle()

        #expect(await appleAds.tokens.count == 1)
        #expect(store.load().appleAds == AppleAdsState(fields: nil, failedLookups: 1))
    }

    /// No answer from Apple is not Apple's word: the next launch asks again.
    @Test func unavailableIsAskedAgainNextLaunch() async {
        let store = MemoryStateStore()
        let first = FakeAppleAds([.unavailable])
        let engine = makeEngine(store: store, appleAds: first)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await first.tokens.count == 1)
        #expect(store.load().appleAds == nil)

        let second = FakeAppleAds([.record(appleAdsAttributed)])
        let relaunched = makeEngine(store: store, appleAds: second)
        await relaunched.start()
        await relaunched.waitUntilIdle()
        #expect(await second.tokens.count == 1)
        #expect(store.load().appleAds?.fields == appleAdsAttributed)
    }

    @Test func givesUpAfterFiveFailedLookups() async {
        var state = PersistedState.empty
        state.appleAds = AppleAdsState(fields: nil, failedLookups: 5)
        let appleAds = FakeAppleAds()
        let engine = makeEngine(store: MemoryStateStore(state), appleAds: appleAds)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await appleAds.tokens.isEmpty)
    }

    /// Apple answered once: later launches neither ask nor send it again.
    @Test func answeredRecordIsNotAskedOrSentAgain() async {
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, appleAds: FakeAppleAds([.record(appleAdsAttributed)]))
        await engine.start()
        await engine.waitUntilIdle()

        let appleAds = FakeAppleAds()
        let transport = FakeTransport()
        let relaunched = makeEngine(store: store, transport: transport, appleAds: appleAds)
        await relaunched.start()
        await relaunched.waitUntilIdle()
        #expect(await appleAds.tokens.isEmpty)
        #expect(await transport.requests.allSatisfy { json($0)["attribution"] == nil })
    }

    @Test func noTokenNoLookup() async {
        let appleAds = FakeAppleAds()
        let engine = makeEngine(adServices: FakeAdServices(token: nil), appleAds: appleAds)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await appleAds.tokens.isEmpty)
    }

    @Test func disabledNeverAsksApple() async {
        let appleAds = FakeAppleAds([.record(appleAdsAttributed)])
        let engine = makeEngine(
            configuration: Apti.Configuration(apiKey: "k").with(appleSearchAdsTokenCollection: false),
            appleAds: appleAds
        )
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await appleAds.tokens.isEmpty)
    }

    /// Turned off after Apple answered: the kept answer is not sent any more.
    @Test func disabledLeavesTheKeptAnswerOut() async throws {
        var state = PersistedState.empty
        state.appleAds = AppleAdsState(fields: appleAdsAttributed, failedLookups: 0)
        let transport = FakeTransport()
        let engine = makeEngine(
            configuration: Apti.Configuration(apiKey: "pub_t_0").with(appleSearchAdsTokenCollection: false),
            store: MemoryStateStore(state),
            transport: transport
        )
        await engine.start()
        await engine.updateAttribution(Apti.Attribution(source: "appsflyer", network: "m"))
        await engine.waitUntilIdle()

        let sent = try #require(await transport.requests.compactMap(attribution).last)
        #expect(sent["source"] as? String == "appsflyer")
        #expect(sent["asa_attribution"] == nil)
    }

    /// An earlier SDK delivered the app's attribution without keeping it. Sent
    /// alone, Apple's fields would replace it on the server, so they wait for the
    /// app's next `updateAttribution` (AppsFlyer calls it on every launch).
    @Test func waitsForTheAppsAttributionAnEarlierSDKDelivered() async throws {
        var state = PersistedState.empty
        state.owner = StateOwner(profileId: testProfileId, apiKey: "pub_t_0")
        state.deliveredAttributionHash = "h-old"
        let store = MemoryStateStore(state)
        let transport = FakeTransport()
        let engine = makeEngine(store: store, transport: transport, appleAds: FakeAppleAds([.record(appleAdsAttributed)]))
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await transport.requests.allSatisfy { json($0)["attribution"] == nil })
        #expect(store.load().appleAds?.fields == appleAdsAttributed)

        await engine.updateAttribution(Apti.Attribution(source: "appsflyer", network: "m"))
        await engine.waitUntilIdle()
        let sent = try #require(await transport.requests.compactMap(attribution).last)
        #expect(sent["source"] as? String == "appsflyer")
        #expect(sent["asa_campaign_id"] as? Int == 542_370_539)
    }

    /// A new profile on the same install gets Apple's answer without asking again.
    @Test func newOwnerGetsAppleAdsAgain() async throws {
        var state = PersistedState.empty
        state.owner = StateOwner(profileId: "11111111-2222-4333-8444-555555555555", apiKey: "pub_t_0")
        state.deliveredAttributionHash = "h-old"
        state.appAttribution = ["source": "appsflyer", "network": "m"]
        state.appleAds = AppleAdsState(fields: appleAdsAttributed, failedLookups: 0)
        let appleAds = FakeAppleAds()
        let transport = FakeTransport()
        let engine = makeEngine(store: MemoryStateStore(state), transport: transport, appleAds: appleAds)
        await engine.start()
        await engine.waitUntilIdle()

        let first = try #require(await transport.requests.first)
        let sent = try #require(attribution(first))
        #expect(sent["source"] as? String == "appsflyer")
        #expect(sent["asa_campaign_id"] as? Int == 542_370_539)
        #expect(await appleAds.tokens.isEmpty)
    }

    @Test func stateWithAppleAdsRoundTripsThroughTheFile() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("apti-tests-\(UUID().uuidString)")
        let store = FileStateStore(directory: directory)
        var state = PersistedState.empty
        state.appAttribution = ["source": "appsflyer"]
        state.appleAds = AppleAdsState(fields: appleAdsAttributed, failedLookups: 2)
        store.save(state)
        #expect(store.load() == state)
    }

    /// A state.json written before Apple Ads lookups existed still loads.
    @Test func fileWithoutAppleAdsDecodes() throws {
        let old = #"{"formatVersion":1,"pending":{"customAttributes":{},"customAttributesPending":false},"asaTokenDelivered":true,"reports":[],"reportedTransactionIds":[]}"#
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(old.utf8))
        #expect(state.appleAds == nil)
        #expect(state.appAttribution == nil)
        #expect(state.asaTokenDelivered)
    }
}
