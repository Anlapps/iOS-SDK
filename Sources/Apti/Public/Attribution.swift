import CryptoKit
import Foundation

extension Apti {
    /// What an attribution SDK reported about this install. Sent as the profile's
    /// `attribution`: `source`, `network`, `campaign` and `campaign_id` are the
    /// server's fixed keys, everything in `extra` is kept as sent.
    public struct Attribution: Sendable, Hashable {
        /// Who reported the attribution, e.g. `appsflyer`.
        public var source: String?
        /// The ad network.
        public var network: String?
        /// The campaign name.
        public var campaign: String?
        /// The campaign id in the network.
        public var campaignId: String?
        /// Any other scalar fields.
        public var extra: [String: AttributeValue]

        public init(
            source: String? = nil,
            network: String? = nil,
            campaign: String? = nil,
            campaignId: String? = nil,
            extra: [String: AttributeValue] = [:]
        ) {
            self.source = source
            self.network = network
            self.campaign = campaign
            self.campaignId = campaignId
            self.extra = extra
        }

        /// From AppsFlyer's `onConversionDataSuccess`. `media_source` becomes the
        /// network (`organic` for an organic install), `campaign` and `campaign_id`
        /// the campaign; every other scalar goes to `extra`. Nested objects,
        /// arrays, `NSNull` and dates are skipped.
        public init(appsFlyerConversionData data: [AnyHashable: Any]) {
            var scalars: [String: AttributeValue] = [:]
            for (key, value) in data {
                guard let name = key.base as? String, let scalar = Apti.AttributeValue(scalar: value) else { continue }
                scalars[name] = scalar
            }

            let isOrganic = scalars["af_status"].flatMap(Self.text)?.lowercased() == "organic"
            self.init(
                source: "appsflyer",
                network: isOrganic ? "organic" : scalars["media_source"].flatMap(Self.text),
                campaign: scalars["campaign"].flatMap(Self.text),
                campaignId: scalars["campaign_id"].flatMap(Self.text),
                extra: scalars.filter { !Self.appsFlyerMappedKeys.contains($0.key) }
            )
        }
    }
}

extension Apti.Attribution {
    /// The `attribution` object as the server takes it: fixed keys over `extra`,
    /// cut to 16 KB by dropping `extra` keys from the end of the alphabet.
    func wirePayload() -> [String: Apti.AttributeValue] {
        var payload = extra.filter { Self.isStorable($0.value) }
        let fixed: [(String, String?)] = [
            ("source", source), ("network", network), ("campaign", campaign), ("campaign_id", campaignId)
        ]
        for (key, value) in fixed {
            if let value, ProfileLimits.isStorable(value) {
                payload[key] = .string(value)
            } else {
                payload.removeValue(forKey: key)
            }
        }

        return Self.fitted(payload)
    }

    /// SHA-256 hex of the payload as sorted-key JSON: equal content, equal hash.
    func contentHash() -> String {
        Self.contentHash(of: wirePayload())
    }

    /// The server's fixed keys of the `attribution` object.
    static let fixedKeys: Set<String> = ["source", "network", "campaign", "campaign_id"]

    /// `payload` cut to 16 KB by dropping keys from the end of the alphabet,
    /// never a fixed key nor one `isKept` holds on to.
    static func fitted(
        _ payload: [String: Apti.AttributeValue],
        keeping isKept: (String) -> Bool = { _ in false }
    ) -> [String: Apti.AttributeValue] {
        var payload = payload
        var droppable = payload.keys
            .filter { !fixedKeys.contains($0) && !isKept($0) }
            .sorted(by: >)
        while encodedSize(payload) > ProfileLimits.maxAttributionBytes, !droppable.isEmpty {
            payload.removeValue(forKey: droppable.removeFirst())
        }
        return payload
    }

    /// SHA-256 hex of a payload as sorted-key JSON: equal content, equal hash.
    static func contentHash(of payload: [String: Apti.AttributeValue]) -> String {
        let data = sortedJSON(payload) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension Apti.Attribution {
    static func isStorable(_ value: Apti.AttributeValue) -> Bool {
        guard case .string(let string) = value else { return true }
        return ProfileLimits.isStorable(string)
    }

    static let appsFlyerMappedKeys: Set<String> = ["media_source", "campaign", "campaign_id"]

    static func text(_ value: Apti.AttributeValue) -> String? {
        switch value {
        case .string(let string):
            return string.isEmpty ? nil : string
        case .int(let int):
            return String(int)
        case .double(let double):
            return String(double)
        case .bool:
            return nil
        }
    }

    static func sortedJSON(_ payload: [String: Apti.AttributeValue]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(payload)
    }

    static func encodedSize(_ payload: [String: Apti.AttributeValue]) -> Int {
        sortedJSON(payload)?.count ?? 0
    }
}
