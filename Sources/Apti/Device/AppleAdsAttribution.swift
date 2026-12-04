import Foundation

/// What Apple's attribution API answered for one AdServices token.
enum AppleAdsAnswer: Sendable, Equatable {
    /// `200`: Apple's record as `asa_*` fields; `asa_attribution` is `false`
    /// when the install did not come from Apple Ads.
    case record([String: Apti.AttributeValue])
    /// `404`: no record yet (asked too soon after the token) or the token is past its 24 hours.
    case notFound
    /// `400`: Apple refused the token.
    case invalidToken
    /// `5xx`, another status, no answer, or a body that is not Apple's record.
    case unavailable
}

/// Exchanges an AdServices token for its Apple Ads attribution record.
protocol AppleAdsAttributionFetching: Sendable {
    func attribution(for token: String) async -> AppleAdsAnswer
}

/// `POST https://api-adservices.apple.com/api/v1/` with the bare token, as
/// Apple documents it. Needs no key: the token is the credential.
struct AppleAdsAttributionAPI: AppleAdsAttributionFetching {
    let session: URLSession

    init(session: URLSession = HTTPTransport.sharedSession) {
        self.session = session
    }

    func attribution(for token: String) async -> AppleAdsAnswer {
        do {
            let (data, response) = try await session.data(for: Self.makeRequest(token: token))
            guard let http = response as? HTTPURLResponse else { return .unavailable }
            return Self.answer(status: http.statusCode, body: data)
        } catch {
            return .unavailable
        }
    }

    static func makeRequest(token: String) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(token.utf8)
        return request
    }

    /// A `200` counts only with Apple's record: a JSON object with a boolean `attribution`.
    static func answer(status: Int, body: Data) -> AppleAdsAnswer {
        switch status {
        case 200:
            guard let record = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  record["attribution"] is Bool
            else { return .unavailable }
            return .record(AppleAdsAttribution.fields(of: record))
        case 400:
            return .invalidToken
        case 404:
            return .notFound
        default:
            return .unavailable
        }
    }
}

/// How Apple's record goes into the profile's `attribution` object.
enum AppleAdsAttribution {
    /// The record's scalar fields, each named `asa_` plus its snake-case name:
    /// `campaignId` becomes `asa_campaign_id`. Objects, arrays and `null` are skipped.
    static func fields(of record: [String: Any]) -> [String: Apti.AttributeValue] {
        var fields: [String: Apti.AttributeValue] = [:]
        for (key, value) in record {
            guard let scalar = Apti.AttributeValue(scalar: value), ProfileLimits.isValidValue(scalar) else { continue }
            let name = "asa_" + snakeCase(key)
            guard ProfileLimits.isValidKey(name) else { continue }
            fields[name] = scalar
        }
        return fields
    }

    /// The `attribution` object to send: the app's own payload with Apple's
    /// fields added. Without an app payload, an Apple Ads install names
    /// `apple_search_ads` as its source. Over 16 KB, the app's extra keys go first.
    static func compose(
        app: [String: Apti.AttributeValue]?,
        appleAds: [String: Apti.AttributeValue]?
    ) -> [String: Apti.AttributeValue] {
        guard let appleAds else { return app ?? [:] }
        var payload = app ?? [:]
        if app == nil, appleAds[attributedKey] == .bool(true) {
            payload["source"] = .string(source)
            payload["network"] = .string(network)
            if let campaignId = appleAds[campaignIdKey].flatMap(text) {
                payload["campaign_id"] = .string(campaignId)
            }
        }
        payload.merge(appleAds) { $1 }
        return Apti.Attribution.fitted(payload) { appleAds[$0] != nil }
    }
}

private extension AppleAdsAttributionAPI {
    static let timeout: TimeInterval = 30

    static let endpoint: URL = {
        guard let url = URL(string: "https://api-adservices.apple.com/api/v1/") else {
            preconditionFailure("Apple's attribution URL is a constant and always parses")
        }
        return url
    }()
}

private extension AppleAdsAttribution {
    static let attributedKey = "asa_attribution"
    static let campaignIdKey = "asa_campaign_id"
    static let source = "apple_search_ads"
    /// The name AppsFlyer gives the same network.
    static let network = "Apple Search Ads"

    /// `countryOrRegion` → `country_or_region`.
    static func snakeCase(_ name: String) -> String {
        var result = ""
        for character in name {
            if character.isUppercase {
                if !result.isEmpty { result.append("_") }
                result.append(contentsOf: character.lowercased())
            } else {
                result.append(character)
            }
        }
        return result
    }

    static func text(_ value: Apti.AttributeValue) -> String? {
        switch value {
        case .string(let string):
            return string.isEmpty ? nil : string
        case .int(let int):
            return String(int)
        case .double, .bool:
            return nil
        }
    }
}
