import Foundation

/// The CLDR category of a number in a language, for the plurals of a flow's texts. Foundation has no
/// public call for it. The rules are CLDR's cardinal ones, checked against the reference renderer's.
package enum PluralCategory: String, Sendable {
    case zero, one, two, few, many, other
}

package enum PluralRules {
    /// The category in the locale's language, or by English rules in a language not known here.
    package static func category(of number: Double, locale: String) -> PluralCategory {
        guard number.isFinite else { return .other }
        let parts = LocaleTag.parts(locale)
        let language = parts.first?.lowercased() ?? "en"
        if language == "pt", parts.dropFirst().contains(where: { $0.uppercased() == "PT" }) {
            return millions(Operands(number), one: { $0.i == 1 && $0.v == 0 })
        }
        return (rules[language] ?? english)(Operands(number))
    }
}

/// CLDR's operands of a number written without trailing zeros, at most three fraction digits.
private struct Operands {
    /// The absolute value.
    let n: Double
    /// Its whole part.
    let i: Int
    /// How many fraction digits it shows.
    let v: Int
    /// Those digits as a number.
    let f: Int

    init(_ number: Double) {
        let thousandths = (abs(number) * 1_000).rounded()
        guard thousandths < 9e15 else {
            n = abs(number)
            i = Int(exactly: abs(number).rounded(.towardZero)) ?? 0
            v = 0
            f = 0
            return
        }
        let scaled = Int(thousandths)
        n = Double(scaled) / 1_000
        i = scaled / 1_000
        var digits = scaled % 1_000
        var count = digits == 0 ? 0 : 3
        while count > 0, digits % 10 == 0 {
            digits /= 10
            count -= 1
        }
        v = count
        f = digits
    }

    var isWhole: Bool { v == 0 }

    /// The whole number's last two digits; `nil` for a fraction, which no such rule matches.
    var hundredth: Int? { isWhole ? i % 100 : nil }
    var tenth: Int? { isWhole ? i % 10 : nil }

    func isWhole(in range: ClosedRange<Int>) -> Bool {
        isWhole && range.contains(i)
    }
}

private extension PluralRules {
    typealias Rule = @Sendable (Operands) -> PluralCategory

    static let english: Rule = { $0.i == 1 && $0.v == 0 ? .one : .other }

    /// Languages with a `many` for whole millions.
    static func millions(_ x: Operands, one: (Operands) -> Bool) -> PluralCategory {
        if one(x) { return .one }
        if x.i != 0, x.i % 1_000_000 == 0, x.isWhole { return .many }
        return .other
    }

    static func ends(_ digit: Int?, in range: ClosedRange<Int>, exceptHundreds: ClosedRange<Int>, of hundredth: Int?) -> Bool {
        guard let digit, let hundredth else { return false }
        return range.contains(digit) && !exceptHundreds.contains(hundredth)
    }

    static let rules: [String: Rule] = {
        var table: [String: Rule] = [:]
        func add(_ languages: String, _ rule: @escaping Rule) {
            for language in languages.split(separator: " ") { table[String(language)] = rule }
        }

        add("af az bg de el en et eu fi fo gl hu ka kk ks ky ml mn mr nb ne nl nn no ps sd sq sv sw ta te tk tr ug ur uz ku lb") { english($0) }
        add("id in ja jv km ko lo ms my th vi yue zh") { _ in .other }
        add("am as bn fa gu hi kn zu") { $0.i == 0 || $0.n == 1 ? .one : .other }
        add("pa ti ln mg") { $0.isWhole(in: 0...1) ? .one : .other }
        add("hy") { $0.i <= 1 ? .one : .other }
        add("si") { $0.isWhole(in: 0...1) || ($0.i == 0 && $0.f == 1) ? .one : .other }
        add("fr pt") { millions($0, one: { $0.i <= 1 }) }
        add("ca es it") { millions($0, one: { $0.i == 1 && $0.v == 0 }) }
        add("da") { $0.n == 1 || ($0.f != 0 && $0.i <= 1) ? .one : .other }
        add("is") { x in
            let whole = x.isWhole && x.i % 10 == 1 && x.i % 100 != 11
            return whole || (x.f % 10 == 1 && x.f % 100 != 11) ? .one : .other
        }
        add("mk") { x in
            let whole = x.isWhole && x.i % 10 == 1 && x.i % 100 != 11
            return whole || (x.f % 10 == 1 && x.f % 100 != 11) ? .one : .other
        }
        add("ceb fil tl") { x in
            let digit = x.isWhole ? x.i % 10 : x.f % 10
            if x.isWhole, (1...3).contains(x.i) { return .one }
            return [4, 6, 9].contains(digit) ? .other : .one
        }
        add("ar") { x in
            guard let hundredth = x.hundredth else { return .other }
            switch x.i {
            case 0: return .zero
            case 1: return .one
            case 2: return .two
            default:
                if (3...10).contains(hundredth) { return .few }
                return hundredth >= 11 ? .many : .other
            }
        }
        add("he iw") { x in
            if (x.i == 1 && x.isWhole) || (x.i == 0 && !x.isWhole) { return .one }
            return x.i == 2 && x.isWhole ? .two : .other
        }
        add("be ru uk") { x in
            guard x.isWhole else { return .other }
            if ends(x.tenth, in: 1...1, exceptHundreds: 11...11, of: x.hundredth) { return .one }
            if ends(x.tenth, in: 2...4, exceptHundreds: 12...14, of: x.hundredth) { return .few }
            return .many
        }
        add("pl") { x in
            guard x.isWhole else { return .other }
            if x.i == 1 { return .one }
            return ends(x.tenth, in: 2...4, exceptHundreds: 12...14, of: x.hundredth) ? .few : .many
        }
        add("cs sk") { x in
            guard x.isWhole else { return .many }
            if x.i == 1 { return .one }
            return (2...4).contains(x.i) ? .few : .other
        }
        add("bs hr sh sr") { x in
            let digits = x.isWhole ? x.i : x.f
            if digits % 10 == 1, digits % 100 != 11 { return .one }
            return (2...4).contains(digits % 10) && !(12...14).contains(digits % 100) ? .few : .other
        }
        add("sl") { x in
            guard let hundredth = x.hundredth else { return .few }
            switch hundredth {
            case 1: return .one
            case 2: return .two
            case 3, 4: return .few
            default: return .other
            }
        }
        add("hsb dsb") { x in
            switch (x.isWhole ? x.i : x.f) % 100 {
            case 1: return .one
            case 2: return .two
            case 3, 4: return .few
            default: return .other
            }
        }
        add("ro mo") { x in
            if x.i == 1, x.isWhole { return .one }
            if !x.isWhole || x.i == 0 { return .few }
            return (1...19).contains(x.i % 100) ? .few : .other
        }
        add("lt") { x in
            guard x.isWhole else { return .many }
            if ends(x.tenth, in: 1...1, exceptHundreds: 11...19, of: x.hundredth) { return .one }
            return ends(x.tenth, in: 2...9, exceptHundreds: 11...19, of: x.hundredth) ? .few : .other
        }
        add("lv") { x in
            if x.isWhole {
                if x.i % 10 == 0 || (11...19).contains(x.i % 100) { return .zero }
                return x.i % 10 == 1 ? .one : .other
            }
            if x.v == 2, (11...19).contains(x.f % 100) { return .zero }
            return x.f % 10 == 1 ? .one : .other
        }
        add("mt") { x in
            guard let hundredth = x.hundredth else { return .other }
            if x.i == 1 { return .one }
            if x.i == 2 { return .two }
            if x.i == 0 || (3...10).contains(hundredth) { return .few }
            return (11...19).contains(hundredth) ? .many : .other
        }
        add("cy") { x in
            guard x.isWhole else { return .other }
            switch x.i {
            case 0: return .zero
            case 1: return .one
            case 2: return .two
            case 3: return .few
            case 6: return .many
            default: return .other
            }
        }
        add("ga") { x in
            guard x.isWhole else { return .other }
            switch x.i {
            case 1: return .one
            case 2: return .two
            case 3...6: return .few
            case 7...10: return .many
            default: return .other
            }
        }
        add("gd") { x in
            guard x.isWhole else { return .other }
            switch x.i {
            case 1, 11: return .one
            case 2, 12: return .two
            case 3...10, 13...19: return .few
            default: return .other
            }
        }
        add("se") { x in
            guard x.isWhole else { return .other }
            return x.i == 1 ? .one : x.i == 2 ? .two : .other
        }
        return table
    }()
}
