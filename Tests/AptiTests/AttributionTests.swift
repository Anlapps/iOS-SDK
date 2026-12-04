import Foundation
import Testing
@testable import Apti

@Suite struct AttributionTests {
    @Test func appsFlyerNonOrganic() {
        let data: [AnyHashable: Any] = [
            "af_status": "Non-organic",
            "media_source": "Facebook Ads",
            "campaign": "autumn",
            "campaign_id": "123",
            "af_adset": "set1",
            "is_first_launch": NSNumber(value: true),
            "cost_cents_USD": NSNumber(value: 0),
            "nested": ["a": 1],
            "gone": NSNull()
        ]
        let attribution = Apti.Attribution(appsFlyerConversionData: data)

        #expect(attribution.source == "appsflyer")
        #expect(attribution.network == "Facebook Ads")
        #expect(attribution.campaign == "autumn")
        #expect(attribution.campaignId == "123")
        #expect(attribution.extra["af_status"] == .string("Non-organic"))
        #expect(attribution.extra["af_adset"] == .string("set1"))
        #expect(attribution.extra["is_first_launch"] == .bool(true))
        #expect(attribution.extra["cost_cents_USD"] == .int(0))
        #expect(attribution.extra["nested"] == nil)
        #expect(attribution.extra["gone"] == nil)
        #expect(attribution.extra["media_source"] == nil)
        #expect(attribution.extra["campaign"] == nil)
        #expect(attribution.extra["campaign_id"] == nil)
    }

    @Test func appsFlyerOrganic() {
        let attribution = Apti.Attribution(appsFlyerConversionData: [
            "af_status": "Organic",
            "is_first_launch": NSNumber(value: false)
        ])
        #expect(attribution.source == "appsflyer")
        #expect(attribution.network == "organic")
        #expect(attribution.campaign == nil)
        #expect(attribution.extra["is_first_launch"] == .bool(false))
    }

    @Test func appsFlyerFractionalNumber() {
        let attribution = Apti.Attribution(appsFlyerConversionData: ["cost": NSNumber(value: 1.5)])
        #expect(attribution.extra["cost"] == .double(1.5))
    }

    @Test func wirePayloadUsesSnakeCaseFixedKeys() {
        let attribution = Apti.Attribution(source: "s", campaignId: "9", extra: ["campaign_id": "x", "k": 1])
        let payload = attribution.wirePayload()
        #expect(payload["campaign_id"] == .string("9"))
        #expect(payload["source"] == .string("s"))
        #expect(payload["k"] == .int(1))
        #expect(payload["campaignId"] == nil)
        #expect(payload["network"] == nil)
    }

    @Test func wirePayloadFitsSixteenKilobytes() throws {
        var extra: [String: Apti.AttributeValue] = [:]
        for index in 0..<100 {
            extra[String(format: "k%03d", index)] = .string(String(repeating: "x", count: 300))
        }
        let attribution = Apti.Attribution(source: "appsflyer", network: "n", campaign: "c", campaignId: "1", extra: extra)
        let payload = attribution.wirePayload()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let bytes = try encoder.encode(payload).count

        #expect(bytes <= 16_384)
        #expect(payload["source"] == .string("appsflyer"))
        #expect(payload["network"] == .string("n"))
        #expect(payload["campaign"] == .string("c"))
        #expect(payload["campaign_id"] == .string("1"))
        #expect(payload["k000"] != nil)
    }

    @Test func contentHashStableAndSensitive() {
        let first = Apti.Attribution(appsFlyerConversionData: [
            "af_status": "Non-organic", "media_source": "m", "is_first_launch": NSNumber(value: true)
        ])
        let sameDifferentOrder = Apti.Attribution(appsFlyerConversionData: [
            "is_first_launch": NSNumber(value: true), "media_source": "m", "af_status": "Non-organic"
        ])
        let changed = Apti.Attribution(appsFlyerConversionData: [
            "af_status": "Non-organic", "media_source": "m", "is_first_launch": NSNumber(value: false)
        ])
        #expect(first.contentHash() == sameDifferentOrder.contentHash())
        #expect(first.contentHash() != changed.contentHash())
        #expect(first.contentHash().count == 64)
    }
}

@Suite struct AttributionNulTests {
    @Test func wirePayloadDropsNulStrings() {
        let attribution = Apti.Attribution(source: "s", campaign: "c\u{0}", extra: ["bad": "x\u{0}y", "ok": "v"])
        let payload = attribution.wirePayload()
        #expect(payload["bad"] == nil)
        #expect(payload["campaign"] == nil)
        #expect(payload["ok"] == .string("v"))
        #expect(payload["source"] == .string("s"))
    }
}
