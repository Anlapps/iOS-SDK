import Foundation

/// A value a flow keeps or compares: a variable, a group's selection, a typed text.
/// Compared as JSON is: a number equals a number, never a string of the same digits.
package enum FlowValue: Sendable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)

    /// As the reference runner writes it into a text: `6`, `2.5`, `true`.
    package var text: String {
        switch self {
        case .string(let value):
            return value
        case .number(let value):
            return Self.text(of: value)
        case .bool(let value):
            return value ? "true" : "false"
        }
    }

    package var string: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    /// The value for an event's properties and for the app.
    package var attribute: Apti.AttributeValue {
        switch self {
        case .string(let value):
            return .string(value)
        case .number(let value):
            return Int(exactly: value).map { .int($0) } ?? .double(value)
        case .bool(let value):
            return .bool(value)
        }
    }

    static func text(of number: Double) -> String {
        if let whole = Int(exactly: number) { return String(whole) }
        return "\(number)"
    }
}

extension FlowValue: Codable {
    package init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        }
    }
}

/// An array that skips the members it cannot read, so one new kind of element, action or fill does
/// not lose the whole flow.
struct Lenient<Member: Decodable & Sendable>: Decodable, Sendable {
    let members: [Member]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var members: [Member] = []
        while !container.isAtEnd {
            if let slot = try? container.decode(Slot.self) {
                if let member = slot.member { members.append(member) }
            } else {
                break
            }
        }
        self.members = members
    }

    /// Always decodes, so the container moves on past a member it cannot read.
    private struct Slot: Decodable {
        let member: Member?

        init(from decoder: Decoder) throws {
            member = try? Member(from: decoder)
        }
    }
}
