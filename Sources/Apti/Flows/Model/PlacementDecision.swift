import Foundation

/// The server's answer to `GET /v1/placements/{key}`: what this profile sees in a placement.
/// Keys this build does not know are ignored, and a kind it does not know is `none`.
struct PlacementDecision: Codable, Sendable, Equatable {
    enum Content: Sendable, Equatable {
        case flow(bundle: String, version: String?)
        case customPaywall(products: [String], remoteConfig: JSONValue?)
        case nothing(reason: String)
    }

    let placement: String
    let publicationId: String?
    let content: Content
    /// Copied into every event about the placement, key by key and unread.
    let eventProperties: [String: Apti.AttributeValue]
    /// For how long the decision is shown without asking again.
    let freshSeconds: TimeInterval
    /// For how long it may be shown when the server does not answer.
    let keepSeconds: TimeInterval

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        placement = try container.decode(String.self, forKey: .placement)
        publicationId = try container.decodeIfPresent(String.self, forKey: .publicationId)
        eventProperties = try container.decodeIfPresent([String: Apti.AttributeValue].self, forKey: .eventProperties) ?? [:]
        freshSeconds = try container.decodeIfPresent(Double.self, forKey: .freshSeconds) ?? 0
        keepSeconds = try container.decodeIfPresent(Double.self, forKey: .keepSeconds) ?? 0
        switch try container.decode(String.self, forKey: .kind) {
        case "flow":
            let flow = try container.decode(FlowName.self, forKey: .flow)
            content = .flow(bundle: flow.bundle, version: flow.version)
        case "custom_paywall":
            content = .customPaywall(
                products: try container.decodeIfPresent([String].self, forKey: .products) ?? [],
                remoteConfig: try container.decodeIfPresent(JSONValue.self, forKey: .remoteConfig)
            )
        default:
            content = .nothing(reason: try container.decodeIfPresent(String.self, forKey: .reason) ?? "unsupported")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(placement, forKey: .placement)
        try container.encodeIfPresent(publicationId, forKey: .publicationId)
        try container.encode(eventProperties, forKey: .eventProperties)
        try container.encode(freshSeconds, forKey: .freshSeconds)
        try container.encode(keepSeconds, forKey: .keepSeconds)
        switch content {
        case .flow(let bundle, let version):
            try container.encode("flow", forKey: .kind)
            try container.encode(FlowName(bundle: bundle, version: version), forKey: .flow)
        case .customPaywall(let products, let remoteConfig):
            try container.encode("custom_paywall", forKey: .kind)
            try container.encode(products, forKey: .products)
            try container.encodeIfPresent(remoteConfig, forKey: .remoteConfig)
        case .nothing(let reason):
            try container.encode("none", forKey: .kind)
            try container.encode(reason, forKey: .reason)
        }
    }

    private struct FlowName: Codable {
        let bundle: String
        let version: String?

        enum CodingKeys: String, CodingKey {
            case bundle
            case version = "flow_version"
        }
    }

    private enum Key: String, CodingKey {
        case placement, kind, flow, products, reason
        case publicationId = "publication_id"
        case remoteConfig = "remote_config"
        case eventProperties = "event_properties"
        case freshSeconds = "fresh_seconds"
        case keepSeconds = "keep_seconds"
    }
}

/// Which step gave what is shown: the `decision_source` of every event about it.
enum DecisionSource: String, Codable, Sendable {
    /// The server's answer, just now or a stored one still fresh.
    case server
    /// An older answer: the server did not answer in time.
    case stored
    /// The manifest on the device.
    case manifest
    /// The file built into the app.
    case fallbackFile = "fallback_file"
}
