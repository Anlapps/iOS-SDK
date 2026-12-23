import Foundation

extension FlowDocument {
    /// Every locale some text of the flow is translated to.
    package var translatedLocales: Set<String> {
        translations.values.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
    }

    /// The locale the flow is shown in: the one asked for when some text has it, else its language,
    /// else the flow's default. The layout's direction, plurals and prices follow it.
    package func shownLocale(for locale: String) -> String {
        let translated = translatedLocales
        if translated.contains(locale) { return locale }
        let language = Self.language(of: locale)
        return !language.isEmpty && translated.contains(language) ? language : defaultLocale
    }

    /// The text under `key` in `locale`, its language or the default locale; empty when there is none.
    package func translation(_ key: String, locale: String) -> String {
        let texts = translations[key] ?? [:]
        return texts[locale] ?? texts[Self.language(of: locale)] ?? texts[defaultLocale] ?? ""
    }
}

private extension FlowDocument {
    static func language(of locale: String) -> String {
        locale.split(separator: "-", omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }
}

/// The texts of one flow in one locale, formatted. Parsed messages are kept: a screen draws the same ones often.
package final class FlowTexts {
    package let flow: FlowDocument
    /// The locale asked for.
    package let locale: String
    /// The locale shown.
    package let shownLocale: String
    var parsed: [String: MessageFormat?] = [:]

    package init(flow: FlowDocument, locale: String) {
        self.flow = flow
        self.locale = locale
        self.shownLocale = flow.shownLocale(for: locale)
    }

    package var isRightToLeft: Bool {
        LocaleTag.isRightToLeft(shownLocale)
    }

    /// The text under `key` with the variables and `product`'s facts filled in; empty for a message
    /// outside the subset.
    package func text(_ key: String, in scope: FlowScope, product: String?) -> String {
        guard let message = message(key) else { return "" }
        var arguments = scope.values
        if message.hasArguments, let facts = product.flatMap(scope.arguments(of:)) {
            arguments.merge(facts) { _, fact in fact }
        }
        return message.format(locale: shownLocale, arguments: arguments)
    }

    /// What a text element shows: the first case that holds, about its own product or else `tile`,
    /// the product of the tile around it.
    package func text(of element: FlowElement.Text, in scope: FlowScope, tile: String?) -> String {
        let key: String
        switch element.content {
        case .text(let text):
            key = text
        case .cases(let cases, let otherwise):
            key = cases.first { scope.holds($0.when) }?.text ?? otherwise
        }
        let product = element.product.map(scope.product) ?? tile
        return text(key, in: scope, product: product)
    }
}

private extension FlowTexts {
    func message(_ key: String) -> MessageFormat? {
        if let known = parsed[key] { return known }
        let message = MessageFormat(flow.translation(key, locale: locale))
        parsed[key] = message
        return message
    }
}
