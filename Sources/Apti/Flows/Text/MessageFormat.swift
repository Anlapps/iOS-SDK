import Foundation

/// A flow's text: ICU MessageFormat in a small subset. Plain text with ICU's apostrophe quoting,
/// `{name}`, `{name, select, … other {…}}` and `{name, plural, =n {…} one {…} … other {…}}` with
/// `#`. Anything else is refused, as the reference refuses it, so every renderer reads a text alike.
package struct MessageFormat: Sendable, Equatable {
    package indirect enum Part: Sendable, Equatable {
        case text(String)
        case argument(String)
        case select(String, [String: [Part]])
        case plural(String, [String: [Part]])
        /// `#`: the number of the plural around it.
        case pound
    }

    package let parts: [Part]

    /// `nil` when `text` is not a message of the subset.
    package init?(_ text: String) {
        // ICU and the reference read an apostrophe before a tag differently.
        guard !text.contains("'<"), !text.contains("'>") else { return nil }
        var parser = MessageParser(text)
        guard let parts = parser.parse() else { return nil }
        self.parts = parts
    }

    /// The message with `arguments` filled in, its plurals by the rules of `locale`. A missing
    /// argument is empty; a plural whose value is no number takes `other`.
    package func format(locale: String, arguments: [String: FlowValue]) -> String {
        Self.format(parts, locale: locale, arguments: arguments, pound: "")
    }

    /// Whether the message names any argument.
    package var hasArguments: Bool {
        parts.contains { part in
            if case .text = part { return false }
            return true
        }
    }
}

private extension MessageFormat {
    static func format(
        _ parts: [Part], locale: String, arguments: [String: FlowValue], pound: String
    ) -> String {
        parts.map { part -> String in
            switch part {
            case .text(let value):
                return value
            case .argument(let name):
                return arguments[name]?.text ?? ""
            case .pound:
                return pound
            case .select(let name, let options):
                let branch = options[arguments[name]?.text ?? ""] ?? options["other"] ?? []
                return format(branch, locale: locale, arguments: arguments, pound: pound)
            case .plural(let name, let options):
                guard case .number(let value) = arguments[name], value.isFinite else {
                    return format(options["other"] ?? [], locale: locale, arguments: arguments, pound: "")
                }
                let text = FlowValue.text(of: value)
                let branch = options["=\(text)"]
                    ?? options[PluralRules.category(of: value, locale: locale).rawValue]
                    ?? options["other"] ?? []
                return format(branch, locale: locale, arguments: arguments, pound: text)
            }
        }.joined()
    }
}

/// Reads a message character by character, as the reference's parser does.
private struct MessageParser {
    enum Holder {
        case none, select, plural
    }

    let characters: [Unicode.Scalar]
    var position = 0

    init(_ text: String) {
        characters = Array(text.unicodeScalars)
    }

    mutating func parse() -> [MessageFormat.Part]? {
        guard let parts = message(depth: 0, in: .none), position == characters.count else { return nil }
        return parts
    }

    var current: Unicode.Scalar? {
        position < characters.count ? characters[position] : nil
    }

    var following: Unicode.Scalar? {
        position + 1 < characters.count ? characters[position + 1] : nil
    }

    mutating func message(depth: Int, in holder: Holder) -> [MessageFormat.Part]? {
        guard depth <= Self.maxDepth else { return nil }
        var parts: [MessageFormat.Part] = []
        var text = String.UnicodeScalarView()
        func flushed(_ text: inout String.UnicodeScalarView, into parts: inout [MessageFormat.Part]) {
            guard !text.isEmpty else { return }
            parts.append(.text(String(text)))
            text = String.UnicodeScalarView()
        }
        while let character = current {
            if character == "{" {
                flushed(&text, into: &parts)
                guard let argument = argument(depth: depth) else { return nil }
                parts.append(argument)
            } else if character == "}", depth > 0 {
                break
            } else if character == "#", holder == .plural {
                flushed(&text, into: &parts)
                parts.append(.pound)
                position += 1
            } else if character == "'" {
                text.append(contentsOf: apostrophe(in: holder))
            } else {
                text.append(character)
                position += 1
            }
        }
        flushed(&text, into: &parts)
        return parts
    }

    /// `''` is an apostrophe; one before `{`, `}` (or `#` in a plural) quotes up to the next one.
    mutating func apostrophe(in holder: Holder) -> [Unicode.Scalar] {
        position += 1
        guard let next = current else { return ["'"] }
        if next == "'" {
            position += 1
            return ["'"]
        }
        guard next == "{" || next == "}" || (next == "#" && holder == .plural) else { return ["'"] }
        var quoted: [Unicode.Scalar] = [next]
        position += 1
        while let character = current {
            if character == "'" {
                guard following == "'" else {
                    position += 1
                    break
                }
                quoted.append("'")
                position += 2
            } else {
                quoted.append(character)
                position += 1
            }
        }
        return quoted
    }

    mutating func argument(depth: Int) -> MessageFormat.Part? {
        position += 1
        skipSpace()
        let name = identifier()
        guard !name.isEmpty else { return nil }
        skipSpace()
        if current == "}" {
            position += 1
            return .argument(name)
        }
        guard take(",") else { return nil }
        skipSpace()
        let kind = identifier()
        guard kind == "select" || kind == "plural" else { return nil }
        skipSpace()
        guard take(",") else { return nil }
        skipSpace()
        guard let options = options(isPlural: kind == "plural", depth: depth), take("}") else { return nil }
        return kind == "plural" ? .plural(name, options) : .select(name, options)
    }

    mutating func options(isPlural: Bool, depth: Int) -> [String: [MessageFormat.Part]]? {
        var options: [String: [MessageFormat.Part]] = [:]
        while true {
            var key = identifier()
            if key.isEmpty {
                guard isPlural, take("=") else { break }
                guard let digits = wholeNumber() else { return nil }
                key = "=\(digits)"
            } else if isPlural, !Self.categories.contains(key) {
                return nil
            }
            skipSpace()
            guard options[key] == nil, take("{"),
                  let branch = message(depth: depth + 1, in: isPlural ? .plural : .select),
                  take("}")
            else { return nil }
            options[key] = branch
            skipSpace()
        }
        return options["other"] == nil ? nil : options
    }

    /// Digits without a leading zero.
    mutating func wholeNumber() -> String? {
        var digits = ""
        while let character = current, ("0"..."9").contains(character) {
            digits.unicodeScalars.append(character)
            position += 1
        }
        guard !digits.isEmpty, digits == "0" || !digits.hasPrefix("0") else { return nil }
        return digits
    }

    mutating func identifier() -> String {
        var name = String.UnicodeScalarView()
        while let character = current, !character.properties.isWhitespace, !Self.isSyntax(character) {
            name.append(character)
            position += 1
        }
        return String(name)
    }

    mutating func skipSpace() {
        while let character = current, character.properties.isPatternWhitespace { position += 1 }
    }

    mutating func take(_ expected: Unicode.Scalar) -> Bool {
        guard current == expected else { return false }
        position += 1
        return true
    }

    static let maxDepth = 64
    static let categories: Set<String> = ["zero", "one", "two", "few", "many", "other"]

    /// Unicode's Pattern_Syntax, which is fixed for good.
    static func isSyntax(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x21...0x2F, 0x3A...0x40, 0x5B...0x5E, 0x60, 0x7B...0x7E,
             0xA1...0xA7, 0xA9, 0xAB, 0xAC, 0xAE, 0xB0, 0xB1, 0xB6, 0xBB, 0xBF, 0xD7, 0xF7,
             0x2010...0x2027, 0x2030...0x203E, 0x2041...0x2053, 0x2055...0x205E, 0x2190...0x245F,
             0x2500...0x2775, 0x2794...0x2BFF, 0x2E00...0x2E7F, 0x3001...0x3003, 0x3008...0x3020,
             0x3030, 0xFD3E, 0xFD3F, 0xFE45, 0xFE46:
            return true
        default:
            return false
        }
    }
}
