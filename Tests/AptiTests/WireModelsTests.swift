import Foundation
import Testing
@testable import Apti

func encodeSorted<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

@Suite struct WireModelsTests {
    @Test func absentVersusNull() throws {
        var body = ProfileBody()
        body.appVersion = "1.4.2"
        body.customerUserId = .clear
        #expect(try encodeSorted(body) == #"{"app_version":"1.4.2","customer_user_id":null}"#)
    }

    @Test func emptyBodyIsEmptyObject() throws {
        #expect(try encodeSorted(ProfileBody()) == "{}")
    }

    @Test func allFieldNames() throws {
        var body = ProfileBody()
        body.installedAt = Date(timeIntervalSince1970: 0)
        body.appVersion = "a"
        body.build = "b"
        body.osVersion = "c"
        body.locale = "d"
        body.timezone = "e"
        body.idfv = "f"
        body.deviceModel = "g"
        body.storeCountry = "h"
        body.customerUserId = .set("i")
        body.attribution = ["source": "j"]
        body.customAttributes = ["k": 1]
        body.asaToken = "l"

        let json = try encodeSorted(body)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(Set(object.keys) == [
            "installed_at", "app_version", "build", "os_version", "locale", "timezone", "idfv",
            "device_model", "store_country", "customer_user_id", "attribution", "custom_attributes", "asa_token"
        ])
        #expect(object["customer_user_id"] as? String == "i")
    }

    @Test func installedAtFormat() throws {
        var body = ProfileBody()
        body.installedAt = Date(timeIntervalSince1970: 1_758_528_780)
        #expect(try encodeSorted(body) == #"{"installed_at":"2025-09-22T08:13:00Z"}"#)
    }

    @Test func transactionsBody() throws {
        let body = TransactionsBody(requestSource: .purchase, transactions: [JWSLine(jws: "a.b.c")])
        #expect(try encodeSorted(body) == #"{"request_source":"purchase","transactions":[{"jws":"a.b.c"}]}"#)
    }

    @Test func replyLenient() throws {
        let reply = try JSONDecoder().decode(TransactionsReply.self, from: Data(#"{"profile":{},"accepted":["1"]}"#.utf8))
        #expect(reply.accepted == ["1"])
        #expect(reply.rejected.isEmpty)

        let full = try JSONDecoder().decode(
            TransactionsReply.self,
            from: Data(#"{"accepted":[],"rejected":[{"transaction_id":"2","code":"invalid_signature"},{"code":"invalid_jws"}]}"#.utf8)
        )
        #expect(full.rejected == [
            TransactionsReply.Rejection(transactionId: "2", code: "invalid_signature"),
            TransactionsReply.Rejection(transactionId: nil, code: "invalid_jws")
        ])
    }

    @Test func errorEnvelope() throws {
        let envelope = try JSONDecoder().decode(
            ErrorEnvelope.self,
            from: Data(#"{"error":{"code":"profile_not_found","message":"x"}}"#.utf8)
        )
        #expect(envelope.error.code == "profile_not_found")
    }
}
