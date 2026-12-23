import Foundation

/// One event of `POST /v1/events`.
struct SDKEvent: Codable, Sendable, Equatable {
    /// The event's own idempotency key: a batch sent again stores nothing twice.
    let id: UUID
    let occurredAt: String
    let name: String
    var placement: String?
    var flowVersion: String?
    var screen: String?
    var properties: [String: Apti.AttributeValue]

    enum CodingKeys: String, CodingKey {
        case id = "event_id"
        case occurredAt = "occurred_at"
        case name, placement, screen, properties
        case flowVersion = "flow_version"
    }

    init(
        id: UUID, occurredAt: Date, name: String, placement: String? = nil, flowVersion: String? = nil,
        screen: String? = nil, properties: [String: Apti.AttributeValue]
    ) {
        self.id = id
        self.occurredAt = Self.timestamp(occurredAt)
        self.name = name
        self.placement = placement
        self.flowVersion = flowVersion
        self.screen = screen
        self.properties = Self.withinLimits(properties)
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func date(_ timestamp: String) -> Date? {
        try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp)
    }
}

extension SDKEvent {
    static let maxProperties = 50
    static let maxPropertyBytes = 4_096

    /// The server refuses an event over its limits whole. The answers are what can grow, so the
    /// last of them are left out until the rest fits: the end of a flow is worth more than one answer.
    static func withinLimits(_ properties: [String: Apti.AttributeValue]) -> [String: Apti.AttributeValue] {
        var kept = properties
        var answers = properties.keys.filter { $0.hasPrefix("var.") }.sorted()
        while kept.count > maxProperties || bytes(of: kept) > maxPropertyBytes, let last = answers.popLast() {
            kept[last] = nil
        }
        return kept
    }
}

/// An event waiting to be sent, with what the server reads from the headers: the profile, the
/// environment and the versions of the moment it happened.
struct QueuedEvent: Codable, Sendable, Equatable {
    struct Origin: Codable, Sendable, Hashable {
        let profileId: String
        let environment: WireEnvironment
        let sender: TransportRequest.Sender
    }

    let event: SDKEvent
    let origin: Origin
}

struct EventsBody: Encodable {
    let events: [SDKEvent]
}

/// Refused events are not sent again.
struct EventsReply: Decodable {
    struct Rejection: Decodable {
        let index: Int
        let reason: String
    }

    let rejected: [Rejection]?
}

private extension SDKEvent {
    static func bytes(of properties: [String: Apti.AttributeValue]) -> Int {
        let encoder = JSONEncoder()
        // The server measures the text with its slashes as they are.
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(properties).count) ?? 0
    }
}
