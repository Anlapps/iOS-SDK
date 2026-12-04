import Foundation

/// `X-Apti-Environment`: the App Store environment of the install or of a transaction.
enum WireEnvironment: String, Codable, Sendable {
    case production
    case sandbox
}

/// `request_source` of `POST /v1/transactions`. Raw values are the server's.
enum RequestSource: String, Codable, Sendable {
    case purchase
    case restore
    case observer
}

/// Body of `POST /v1/profiles/{profile_id}`. A `nil` field is left out, so the
/// server keeps its stored value; `customerUserId == .clear` sends `null`.
struct ProfileBody: Encodable, Sendable {
    var installedAt: Date?
    var appVersion: String?
    var build: String?
    var osVersion: String?
    var locale: String?
    var timezone: String?
    var idfv: String?
    var deviceModel: String?
    var storeCountry: String?
    var customerUserId: PendingValue<String>?
    var attribution: [String: Apti.AttributeValue]?
    var customAttributes: [String: Apti.AttributeValue]?
    var asaToken: String?

    init() {}

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let installedAt {
            try container.encode(Self.formatter().string(from: installedAt), forKey: .installedAt)
        }
        try container.encodeIfPresent(appVersion, forKey: .appVersion)
        try container.encodeIfPresent(build, forKey: .build)
        try container.encodeIfPresent(osVersion, forKey: .osVersion)
        try container.encodeIfPresent(locale, forKey: .locale)
        try container.encodeIfPresent(timezone, forKey: .timezone)
        try container.encodeIfPresent(idfv, forKey: .idfv)
        try container.encodeIfPresent(deviceModel, forKey: .deviceModel)
        try container.encodeIfPresent(storeCountry, forKey: .storeCountry)
        switch customerUserId {
        case .set(let value):
            try container.encode(value, forKey: .customerUserId)
        case .clear:
            try container.encodeNil(forKey: .customerUserId)
        case nil:
            break
        }
        try container.encodeIfPresent(attribution, forKey: .attribution)
        try container.encodeIfPresent(customAttributes, forKey: .customAttributes)
        try container.encodeIfPresent(asaToken, forKey: .asaToken)
    }
}

/// One position of a transactions report: the transaction's signed JWS as StoreKit gave it.
struct JWSLine: Codable, Sendable, Equatable {
    let jws: String
}

/// Body of `POST /v1/transactions`.
struct TransactionsBody: Encodable, Sendable {
    let requestSource: RequestSource
    let transactions: [JWSLine]

    enum CodingKeys: String, CodingKey {
        case requestSource = "request_source"
        case transactions
    }
}

/// The part of the transactions answer the SDK reads: which transaction ids
/// the server took or refused. Missing arrays read as empty.
struct TransactionsReply: Decodable, Sendable {
    struct Rejection: Decodable, Sendable, Equatable {
        let transactionId: String?
        let code: String

        enum CodingKeys: String, CodingKey {
            case transactionId = "transaction_id"
            case code
        }
    }

    let accepted: [String]
    let rejected: [Rejection]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accepted = try container.decodeIfPresent([String].self, forKey: .accepted) ?? []
        rejected = try container.decodeIfPresent([Rejection].self, forKey: .rejected) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case accepted
        case rejected
    }
}

/// `{"error": {"code", "message"}}`.
struct ErrorEnvelope: Decodable {
    struct Body: Decodable {
        let code: String
    }

    let error: Body
}

private extension ProfileBody {
    enum CodingKeys: String, CodingKey {
        case installedAt = "installed_at"
        case appVersion = "app_version"
        case build
        case osVersion = "os_version"
        case locale
        case timezone
        case idfv
        case deviceModel = "device_model"
        case storeCountry = "store_country"
        case customerUserId = "customer_user_id"
        case attribution
        case customAttributes = "custom_attributes"
        case asaToken = "asa_token"
    }

    static func formatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }
}
