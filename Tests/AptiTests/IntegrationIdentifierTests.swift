import Foundation
import Testing
@testable import Apti

@Suite struct IntegrationIdentifierTests {
    let firebaseId = "0123456789abcdef0123456789abcdef"

    @Test func theKeysAreAdaptys() {
        let pairs: [(Apti.IntegrationIdentifier, String)] = [
            (.adjustDeviceId("v"), "adjust_device_id"),
            (.airbridgeDeviceId("v"), "airbridge_device_id"),
            (.amplitudeUserId("v"), "amplitude_user_id"),
            (.amplitudeDeviceId("v"), "amplitude_device_id"),
            (.appmetricaDeviceId("v"), "appmetrica_device_id"),
            (.appmetricaProfileId("v"), "appmetrica_profile_id"),
            (.appsflyerId("v"), "appsflyer_id"),
            (.branchId("v"), "branch_id"),
            (.facebookAnonymousId("v"), "facebook_anonymous_id"),
            (.firebaseAppInstanceId("v"), "firebase_app_instance_id"),
            (.mixpanelUserId("v"), "mixpanel_user_id"),
            (.oneSignalSubscriptionId("v"), "one_signal_subscription_id"),
            (.oneSignalPlayerId("v"), "one_signal_player_id"),
            (.posthogDistinctUserId("v"), "posthog_distinct_user_id"),
            (.pushwooshHWID("v"), "pushwoosh_hwid"),
            (.tenjinAnalyticsInstallationId("v"), "tenjin_analytics_installation_id")
        ]
        for (identifier, key) in pairs {
            #expect(identifier.key.rawValue == key)
            #expect(identifier.value == "v")
        }
        #expect(Set(pairs.map(\.1)).count == 16)
    }

    @Test func valuesAreTrimmedAndEmptyMeansNoId() {
        #expect(Apti.IntegrationIdentifier.appsflyerId(" af-1 \n").value == "af-1")
        #expect(Apti.IntegrationIdentifier.firebaseAppInstanceId("  ").value == nil)
        #expect(Apti.IntegrationIdentifier.firebaseAppInstanceId(nil).value == nil)
        #expect(Apti.IntegrationIdentifier(key: " my_sdk_id ", value: "x").key.rawValue == "my_sdk_id")
        #expect(Apti.IntegrationIdentifier(key: "my_sdk_id", value: "x").key == Apti.IntegrationIdentifier.Key(rawValue: "my_sdk_id"))
    }

    @Test func idsGoInTheRegistrationsCustomAttributesWithTheOtherKeys() async throws {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()

        await engine.updateProfile(Apti.ProfileParameters().with(customAttribute: "ad-1", forKey: "adapty_profile_id"))
        await engine.setIntegrationIdentifiers([.firebaseAppInstanceId(firebaseId), .appsflyerId("af-1")])
        await engine.waitUntilIdle()

        // The last word the server got about the map.
        let body = try #require(await transport.requests.last { json($0)["custom_attributes"] != nil }.map(json))
        #expect(body["custom_attributes"] as? [String: String] == [
            "adapty_profile_id": "ad-1", "firebase_app_instance_id": firebaseId, "appsflyer_id": "af-1"
        ])
        // A whole registration, never one with the ids alone.
        #expect(body["installed_at"] as? String == "2026-01-01T00:00:00Z")
        #expect(body["app_version"] as? String == "1.4.2")
        #expect(store.load().integrationKeys == ["appsflyer_id", "firebase_app_instance_id"])
        #expect(store.load().pending.customAttributesPending == false)
    }

    @Test func anUnchangedIdIsNotSentAgainInOneLaunch() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await engine.setIntegrationIdentifiers([.firebaseAppInstanceId(firebaseId)])
        await engine.waitUntilIdle()
        let count = await transport.requests.count

        await engine.setIntegrationIdentifiers([.firebaseAppInstanceId(firebaseId)])
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == count)
    }

    @Test func noIdRemovesTheKey() async throws {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        await engine.setIntegrationIdentifiers([.firebaseAppInstanceId(firebaseId), .appsflyerId("af-1")])
        await engine.waitUntilIdle()

        await engine.setIntegrationIdentifiers([.firebaseAppInstanceId(nil)])
        await engine.waitUntilIdle()

        #expect((try await lastBody(transport))["custom_attributes"] as? [String: String] == ["appsflyer_id": "af-1"])
        #expect(store.load().integrationKeys == ["appsflyer_id"])
    }

    @Test func noIdForAKeyNeverSetSendsNothing() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()
        let count = await transport.requests.count

        await engine.setIntegrationIdentifiers([.firebaseAppInstanceId(nil)])
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == count)
    }

    /// The protocol asks for the ids at every registration: the server may not have them any more.
    @Test func everyLaunchSendsTheIdsWithTheWholeMap() async throws {
        let store = MemoryStateStore()
        let engine = makeEngine(store: store)
        await engine.start()
        await engine.updateProfile(Apti.ProfileParameters().with(customAttribute: "ad-1", forKey: "adapty_profile_id"))
        await engine.setIntegrationIdentifiers([.firebaseAppInstanceId(firebaseId)])
        await engine.waitUntilIdle()

        let transport = FakeTransport()
        let next = makeEngine(store: store, transport: transport)
        await next.start()
        await next.waitUntilIdle()

        #expect((try await firstBody(transport))["custom_attributes"] as? [String: String] == [
            "adapty_profile_id": "ad-1", "firebase_app_instance_id": firebaseId
        ])
    }

    @Test func aFailedSendGoesAtTheNextLaunch() async throws {
        let store = MemoryStateStore()
        let failing = FakeTransport()
        let engine = makeEngine(store: store, transport: failing)
        await engine.start()
        await engine.waitUntilIdle()
        await failing.setScript(Array(repeating: .network, count: RetryPolicy.maxAttempts))
        await engine.setIntegrationIdentifiers([.firebaseAppInstanceId(firebaseId)])
        await engine.waitUntilIdle()
        #expect(store.load().pending.customAttributesPending)

        let transport = FakeTransport()
        let next = makeEngine(store: store, transport: transport)
        await next.start()
        await next.waitUntilIdle()

        #expect((try await firstBody(transport))["custom_attributes"] as? [String: String] == [
            "firebase_app_instance_id": firebaseId
        ])
    }

    @Test func invalidOnesAreDroppedAndTheRestGo() async throws {
        let transport = FakeTransport()
        let store = MemoryStateStore()
        let engine = makeEngine(store: store, transport: transport)
        await engine.start()
        await engine.waitUntilIdle()

        await engine.setIntegrationIdentifiers([
            .appsflyerId(String(repeating: "x", count: 2000)),
            Apti.IntegrationIdentifier(key: "", value: "x"),
            .branchId("b-1")
        ])
        await engine.waitUntilIdle()

        #expect((try await lastBody(transport))["custom_attributes"] as? [String: String] == ["branch_id": "b-1"])
        #expect(store.load().integrationKeys == ["branch_id"])
    }

    /// The server keeps such an id, it only cannot use it: the SDK warns and sends it.
    @Test func aFirebaseIdOfAnotherShapeIsStillSent() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport)
        await engine.start()
        await engine.waitUntilIdle()

        await engine.setIntegrationIdentifiers([.firebaseAppInstanceId("not-an-instance-id")])
        await engine.waitUntilIdle()

        #expect((try await lastBody(transport))["custom_attributes"] as? [String: String] == [
            "firebase_app_instance_id": "not-an-instance-id"
        ])
    }

    /// Ids of the install, not of a user: they go over to the next profile, the user's fields stay behind.
    @Test func idsGoOverToTheNextProfile() {
        var state = PersistedState.empty
        state.pending.customAttributes = ["plan": "gold", "appsflyer_id": "af-1", "firebase_app_instance_id": .string(firebaseId)]
        state.pending.customAttributesPending = false
        // Removed since with `removingCustomAttribute`: nothing of it goes over.
        state.integrationKeys = ["appsflyer_id", "branch_id", "firebase_app_instance_id"]

        state.move(to: StateOwner(profileId: "next", apiKey: "pub_t_0"), userId: nil, isLogout: true, leaving: [])

        #expect(state.pending.customAttributes == ["appsflyer_id": "af-1", "firebase_app_instance_id": .string(firebaseId)])
        #expect(state.pending.customAttributesPending)
        #expect(state.integrationKeys == ["appsflyer_id", "firebase_app_instance_id"])
    }

    @Test func aFileWithoutIntegrationKeysReads() throws {
        let old = #"{"formatVersion":1,"pending":{"customAttributes":{"appsflyer_id":"af-1"},"customAttributesPending":false},"asaTokenDelivered":true,"reports":[],"reportedTransactionIds":[]}"#
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(old.utf8))
        #expect(state.integrationKeys == nil)
        #expect(state.pending.customAttributes == ["appsflyer_id": "af-1"])
    }
}
