import Foundation
import Testing
@testable import Apti

@Suite struct PublicValuesTests {
    @Test func configurationDefaults() {
        let configuration = Apti.Configuration(apiKey: "pub_x_0")
        #expect(configuration.apiKey == "pub_x_0")
        #expect(configuration.serverURL.absoluteString == "https://apti.work/v1")
        #expect(configuration.cdnURL.absoluteString == "https://cdn.apti.work")
        #expect(configuration.collectsAppleSearchAdsToken)
        #expect(configuration.logLevel == .warning)
        #expect(!configuration.showsUnreleasedFlows)
        #expect(configuration.with(unreleasedFlows: true).showsUnreleasedFlows)
        #expect(configuration.existingProfileId == nil)
        #expect(configuration.installDate == nil)
        #expect(Apti.sdkVersion == "0.3.0")
    }

    @Test("What products open: the console comes first, the app fills in the rest")
    func productAccess() {
        let plain = Apti.Configuration(apiKey: "pub_x_0")
        #expect(plain.productAccess(published: nil) == nil)
        #expect(plain.productAccess(published: ["a": "pro"]) == ["a": "pro"])
        let named = plain.with(productAccess: ["a": "basic", "b": "extra"])
        #expect(named.productAccess(published: nil) == ["a": "basic", "b": "extra"])
        #expect(named.productAccess(published: ["a": "pro"]) == ["a": "pro", "b": "extra"])
    }

    @Test func configurationWithReturnsCopies() throws {
        let original = Apti.Configuration(apiKey: "pub_x_0")
        let other = try #require(URL(string: "https://example.test/v1"))
        let date = Date(timeIntervalSince1970: 1_000)
        let changed = original
            .with(serverURL: other)
            .with(existingProfileId: { .id("0f8b7a1c-2e44-4c6e-9b32-6f5d2a1e77c0") })
            .with(installDate: date)
            .with(appleSearchAdsTokenCollection: false)
            .with(logLevel: .debug)

        #expect(original.serverURL.absoluteString == "https://apti.work/v1")
        #expect(changed.serverURL == other)
        #expect(changed.existingProfileId?() == .id("0f8b7a1c-2e44-4c6e-9b32-6f5d2a1e77c0"))
        #expect(changed.installDate == date)
        #expect(changed.collectsAppleSearchAdsToken == false)
        #expect(changed.logLevel == .debug)
    }

    @Test func attributeValueEncodesBareScalars() throws {
        let values: [String: Apti.AttributeValue] = ["a": .string("x"), "b": 3, "c": 2.5, "d": true]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(values), as: UTF8.self)
        #expect(json == #"{"a":"x","b":3,"c":2.5,"d":true}"#)

        let decoded = try JSONDecoder().decode([String: Apti.AttributeValue].self, from: Data(json.utf8))
        #expect(decoded == values)
    }

    @Test func profileParametersRecordsChanges() {
        #expect(Apti.ProfileParameters().with(customerUserId: "u1").customerUserId == .set("u1"))
        #expect(Apti.ProfileParameters().with(customerUserId: nil).customerUserId == .clear)
        #expect(Apti.ProfileParameters().customerUserId == nil)

        let parameters = Apti.ProfileParameters()
            .with(customAttribute: 1, forKey: "k")
            .removingCustomAttribute(forKey: "k")
            .with(customAttribute: "v", forKey: "s")
        #expect(parameters.attributeChanges["k"] == .some(nil))
        #expect(parameters.attributeChanges["s"] == .some(.string("v")))
    }

    @Test func limits() {
        #expect(ProfileLimits.isValidKey("") == false)
        #expect(ProfileLimits.isValidKey(String(repeating: "a", count: 128)))
        #expect(ProfileLimits.isValidKey(String(repeating: "a", count: 129)) == false)
        #expect(ProfileLimits.isValidValue(.string(String(repeating: "a", count: 1024))))
        #expect(ProfileLimits.isValidValue(.string(String(repeating: "a", count: 1025))) == false)
        #expect(ProfileLimits.isValidValue(.double(.infinity)) == false)
        #expect(ProfileLimits.isValidValue(.int(5)))
        #expect(ProfileLimits.isValidCustomerUserId("") == false)
        #expect(ProfileLimits.isValidCustomerUserId(String(repeating: "a", count: 256)))
        #expect(ProfileLimits.isValidCustomerUserId(String(repeating: "a", count: 257)) == false)
    }
}

@Suite struct ServerLimitTests {
    @Test func limitsCountUTF16() {
        #expect(ProfileLimits.isValidKey(String(repeating: "👨‍👩‍👧‍👦", count: 20)) == false)
        #expect(ProfileLimits.isValidValue(.string(String(repeating: "👍", count: 600))) == false)
        #expect(ProfileLimits.isValidCustomerUserId(String(repeating: "😀", count: 200)) == false)
        #expect(ProfileLimits.isValidValue(.string(String(repeating: "👍", count: 500))))
    }

    @Test func nulRejected() {
        #expect(ProfileLimits.isValidKey("k\u{0}") == false)
        #expect(ProfileLimits.isValidValue(.string("a\u{0}b")) == false)
        #expect(ProfileLimits.isValidCustomerUserId("a\u{0}") == false)
    }
}
