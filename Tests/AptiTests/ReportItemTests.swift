import Foundation
import Testing
@testable import Apti

/// A JWS whose payload is `payload`; header and signature are placeholders.
func fakeJWS(_ payload: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: payload)
    let base64url = data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return "e30.\(base64url).c2ln"
}

@Suite struct ReportItemTests {
    @Test func decodesJWS() {
        let jws = fakeJWS(["transactionId": "2000000123", "environment": "Sandbox", "productId": "p"])
        #expect(JWSPayload.reportItem(fromJWS: jws) == ReportItem(jws: jws, transactionId: "2000000123", environment: .sandbox))
    }

    @Test func numericTransactionId() {
        let jws = fakeJWS(["transactionId": 2000000123, "environment": "Production"])
        #expect(JWSPayload.reportItem(fromJWS: jws)?.transactionId == "2000000123")
        #expect(JWSPayload.reportItem(fromJWS: jws)?.environment == .production)
    }

    @Test func xcodeAndGarbageRejected() {
        #expect(JWSPayload.reportItem(fromJWS: fakeJWS(["transactionId": "1", "environment": "Xcode"])) == nil)
        #expect(JWSPayload.reportItem(fromJWS: fakeJWS(["environment": "Sandbox"])) == nil)
        #expect(JWSPayload.reportItem(fromJWS: "not-a-jws") == nil)
        #expect(JWSPayload.reportItem(fromJWS: "a.%%%.c") == nil)
    }

    @Test func storeEnvironmentMapping() {
        #expect(StoreEnvironmentMapping.wire(fromStoreKit: "Production") == .production)
        #expect(StoreEnvironmentMapping.wire(fromStoreKit: "Sandbox") == .sandbox)
        #expect(StoreEnvironmentMapping.wire(fromStoreKit: "Xcode") == nil)
        #expect(StoreEnvironmentMapping.wire(fromStoreKit: "xcode") == nil)
    }
}
