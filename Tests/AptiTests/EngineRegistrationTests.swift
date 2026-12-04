import Foundation
import Testing
@testable import Apti

@Suite struct EngineRegistrationTests {
    @Test func startRegistersWithDeviceFields() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()

        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.path == "profiles/\(testProfileId)")
        #expect(request.profileId == testProfileId)
        #expect(request.environment == .sandbox)
        #expect(request.idempotencyKey == nil)

        let body = json(request)
        #expect(body["app_version"] as? String == "1.4.2")
        #expect(body["build"] as? String == "142")
        #expect(body["os_version"] as? String == "18.6")
        #expect(body["device_model"] as? String == "iPhone16,1")
        #expect(body["locale"] as? String == "en_US")
        #expect(body["timezone"] as? String == "Europe/Moscow")
        #expect(body["idfv"] as? String == "IDFV-1")
        #expect(body["store_country"] as? String == "USA")
        #expect(body["installed_at"] as? String == "2026-01-01T00:00:00Z")
        #expect(body["asa_token"] as? String == "asa-1")
        #expect(body["customer_user_id"] == nil)
        #expect(body["custom_attributes"] == nil)
        #expect(body["attribution"] == nil)
    }

    @Test func installDateOverrideAndFallback() async throws {
        let overrideTransport = FakeTransport()
        let overridden = makeEngine(
            configuration: Apti.Configuration(apiKey: "k").with(installDate: Date(timeIntervalSince1970: 1_600_000_000)),
            transport: overrideTransport
        )
        await overridden.start()
        await overridden.waitUntilIdle()
        #expect((try await firstBody(overrideTransport))["installed_at"] as? String == "2020-09-13T12:26:40Z")

        let fallbackTransport = FakeTransport()
        let fallback = makeEngine(transport: fallbackTransport, install: FixedInstallFacts(originalPurchaseDate: nil))
        await fallback.start()
        await fallback.waitUntilIdle()
        #expect((try await firstBody(fallbackTransport))["installed_at"] as? String == "2023-11-14T22:13:20Z")
    }

    @Test func customerUserIdSentUntilAccepted() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await engine.updateProfile(Apti.ProfileParameters().with(customerUserId: "u1"))
        await engine.waitUntilIdle()
        await engine.updateProfile(Apti.ProfileParameters().with(customAttribute: 1, forKey: "k"))
        await engine.waitUntilIdle()

        let requests = await transport.requests
        #expect(requests.count == 3)
        #expect(json(requests[1])["customer_user_id"] as? String == "u1")
        #expect(json(requests[2])["customer_user_id"] == nil)
    }

    @Test func customerUserIdClearSendsNull() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await engine.updateProfile(Apti.ProfileParameters().with(customerUserId: nil))
        await engine.waitUntilIdle()

        let last = try #require(await transport.requests.last)
        #expect(json(last)["customer_user_id"] is NSNull)
    }

    @Test func customAttributesWholeMap() async throws {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()

        await engine.updateProfile(Apti.ProfileParameters().with(customAttribute: 1, forKey: "a"))
        await engine.waitUntilIdle()
        #expect((try await lastBody(transport))["custom_attributes"] as? [String: Int] == ["a": 1])

        await engine.updateProfile(Apti.ProfileParameters().removingCustomAttribute(forKey: "a"))
        await engine.waitUntilIdle()
        #expect(((try await lastBody(transport))["custom_attributes"] as? [String: Any])?.isEmpty == true)

        var many = Apti.ProfileParameters()
        for index in 0...30 {
            many = many.with(customAttribute: "v", forKey: String(format: "k%02d", index))
        }
        await engine.updateProfile(many)
        await engine.waitUntilIdle()
        let map = try #require((try await lastBody(transport))["custom_attributes"] as? [String: Any])
        #expect(map.count == 30)
        #expect(map["k30"] == nil)
        #expect(store.load().pending.customAttributesPending == false)
    }

    @Test func invalidValuesDropped() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await engine.updateProfile(Apti.ProfileParameters()
            .with(customerUserId: String(repeating: "x", count: 300))
            .with(customAttribute: .string(String(repeating: "x", count: 2000)), forKey: "long")
            .with(customAttribute: "ok", forKey: "fine"))
        await engine.waitUntilIdle()

        let body = (try await lastBody(transport))
        #expect(body["customer_user_id"] == nil)
        #expect(body["custom_attributes"] as? [String: String] == ["fine": "ok"])
    }

    @Test func attributionOnceAndOnChange() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()

        let first = Apti.Attribution(appsFlyerConversionData: ["media_source": "m", "is_first_launch": NSNumber(value: true)])
        let changed = Apti.Attribution(appsFlyerConversionData: ["media_source": "m", "is_first_launch": NSNumber(value: false)])

        await engine.updateAttribution(first)
        await engine.waitUntilIdle()
        await engine.updateAttribution(first)
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == 2)
        let sent = try #require((try await lastBody(transport))["attribution"] as? [String: Any])
        #expect(sent["network"] as? String == "m")
        #expect(sent["source"] as? String == "appsflyer")

        await engine.updateAttribution(changed)
        await engine.waitUntilIdle()
        let requests = await transport.requests
        #expect(requests.count == 3)
        #expect((json(requests[2])["attribution"] as? [String: Any])?["is_first_launch"] as? Bool == false)
    }

    @Test func asaTokenUntilDelivered() async throws {
        let transport = FakeTransport(script: Array(repeating: .network, count: 5))
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == 5)
        #expect(store.load().asaTokenDelivered == false)

        await engine.flush()
        await engine.waitUntilIdle()
        #expect(store.load().asaTokenDelivered)
        #expect((try await lastBody(transport))["asa_token"] as? String == "asa-1")

        await engine.updateProfile(Apti.ProfileParameters().with(customerUserId: "u"))
        await engine.waitUntilIdle()
        #expect((try await lastBody(transport))["asa_token"] == nil)
    }

    @Test func asaDisabledNeverFetched() async throws {
        let adServices = FakeAdServices()
        let transport = FakeTransport()
        let engine = makeEngine(
            configuration: Apti.Configuration(apiKey: "k").with(appleSearchAdsTokenCollection: false),
            transport: transport,
            adServices: adServices
        )
        await engine.start()
        await engine.waitUntilIdle()
        #expect(adServices.calls == 0)
        #expect((try await firstBody(transport))["asa_token"] == nil)
    }

    @Test func unauthorizedStopsNetwork() async {
        let transport = FakeTransport(script: [http(401, code: "invalid_api_key")])
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        #expect(await engine.isNetworkDisabled)
        await engine.updateProfile(Apti.ProfileParameters().with(customerUserId: "u"))
        await engine.flush()
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == 1)
    }

    @Test func pendingSurvivesRestart() async throws {
        let store = MemoryStateStore()
        let failing = FakeTransport(script: Array(repeating: .network, count: 10))
        let first = makeEngine(store: store, transport: failing)
        await first.start()
        await first.waitUntilIdle()
        await first.updateProfile(Apti.ProfileParameters().with(customerUserId: "u1"))
        await first.waitUntilIdle()
        #expect(await failing.requests.count == 10)

        let transport = FakeTransport()
        let second = makeEngine(store: store, transport: transport)
        await second.start()
        await second.waitUntilIdle()
        #expect((try await firstBody(transport))["customer_user_id"] as? String == "u1")
        #expect(store.load().pending.customerUserId == nil)
    }

    @Test func changeDuringFlightIsKept() async throws {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await transport.setOnFirstSend { _ in
            await engine.updateProfile(Apti.ProfileParameters().with(customerUserId: "u2"))
        }
        await engine.start()
        await engine.waitUntilIdle()

        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(json(requests[0])["customer_user_id"] == nil)
        #expect(json(requests[1])["customer_user_id"] as? String == "u2")
        #expect(store.load().pending.customerUserId == nil)
    }
}

@Suite struct EngineRegistrationFixTests {
    @Test func refusedRegistrationKeepsAttributionUndelivered() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        let attribution = Apti.Attribution(source: "appsflyer", network: "m")

        await transport.setScript([http(400, code: "invalid_body")])
        await engine.updateAttribution(attribution)
        await engine.waitUntilIdle()
        await engine.updateAttribution(attribution)
        await engine.waitUntilIdle()

        let withAttribution = await transport.requests.filter { json($0)["attribution"] != nil }
        #expect(withAttribution.count == 2)
    }

    @Test func unchangedAttributeIsNotResent() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await engine.updateProfile(Apti.ProfileParameters().with(customAttribute: "id-1", forKey: "adapty_profile_id"))
        await engine.waitUntilIdle()
        let count = await transport.requests.count

        await engine.updateProfile(Apti.ProfileParameters().with(customAttribute: "id-1", forKey: "adapty_profile_id"))
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == count)
    }
}
