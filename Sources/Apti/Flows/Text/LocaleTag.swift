import Foundation

/// The language tags of a flow and of a device.
package enum LocaleTag {
    /// A tag's parts, the language first, without a device form's keywords (`en_US@calendar=…`).
    package static func parts(_ locale: String) -> [String] {
        let tag = locale.prefix { $0 != "@" && $0 != "." }
        return tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
    }

    package static func language(_ locale: String) -> String {
        parts(locale).first ?? ""
    }

    /// Whether the locale is written right to left: Arabic, Hebrew, Persian, Urdu.
    package static func isRightToLeft(_ locale: String) -> Bool {
        ["ar", "he", "fa", "ur"].contains(language(locale).lowercased())
    }

    /// The device's language as a flow's texts name theirs: hyphens, and of the forms a tag with a
    /// script and a region has (`zh-Hans-CN`), the first the flow has texts in.
    package static func device(preferred: [String], offered: Set<String>) -> String {
        guard let first = preferred.first else { return "en" }
        let parts = parts(first)
        let whole = parts.joined(separator: "-")
        guard parts.count > 2, let language = parts.first, let region = parts.last else { return whole }
        let forms = [whole, "\(language)-\(parts[1])", "\(language)-\(region)"]
        return forms.first(where: offered.contains) ?? whole
    }

    /// A locale to format numbers with: the tag's own language and region, or English when the
    /// platform has no data for it — never the device's language.
    package static func formatting(_ locale: String) -> Locale {
        let parts = parts(locale)
        guard let language = parts.first, known.contains(language.lowercased()) else {
            return Locale(identifier: "en")
        }
        // A region is two letters or three digits; any other part is not one (`pt-BRA`).
        let rest = parts.dropFirst().filter { part in
            part.count == 2 || part.count == 4 || (part.count == 3 && part.allSatisfy(\.isNumber))
        }
        return Locale(identifier: ([language] + rest).joined(separator: "_"))
    }
}

private extension LocaleTag {
    static let known: Set<String> = Set(Locale.availableIdentifiers.map { language($0).lowercased() })
}
