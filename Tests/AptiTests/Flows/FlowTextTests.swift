import Foundation
import Testing
@testable import Apti

@Suite struct FlowTextTests {
    struct Messages: Decodable {
        struct Case: Decodable {
            let name: String
            let locale: String
            let message: String
            let args: [String: FlowValue]
            let expected: String
        }

        struct Refusal: Decodable {
            let name: String?
            let message: String
        }

        let format: [Case]
        let refuse: [Refusal]
    }

    @Test func formatsMessagesAsTheReferenceDoes() throws {
        let messages: Messages = try FlowFixtures.decode("messages")
        #expect(messages.format.count > 20)
        for vector in messages.format {
            let message = try #require(MessageFormat(vector.message), "\(vector.name)")
            #expect(message.format(locale: vector.locale, arguments: vector.args) == vector.expected, "\(vector.name)")
        }
    }

    @Test func refusesWhatTheReferenceRefuses() throws {
        let messages: Messages = try FlowFixtures.decode("messages")
        #expect(messages.refuse.count > 5)
        for vector in messages.refuse {
            #expect(MessageFormat(vector.message) == nil, "\(vector.message)")
        }
    }

    @Test func pluralCategoriesMatchTheReference() throws {
        struct Language: Decodable {
            struct Entry: Decodable {
                let number: Double
                let category: String

                init(from decoder: Decoder) throws {
                    var container = try decoder.unkeyedContainer()
                    number = try container.decode(Double.self)
                    category = try container.decode(String.self)
                }
            }

            let runs: [Entry]
            let rest: [Entry]
        }
        let languages: [String: Language] = try FlowFixtures.decode("plurals")
        #expect(languages.count > 80)
        for (locale, language) in languages {
            for (index, run) in language.runs.enumerated() {
                let end = index + 1 < language.runs.count ? Int(language.runs[index + 1].number) : 251
                for number in Int(run.number)..<end {
                    #expect(
                        PluralRules.category(of: Double(number), locale: locale).rawValue == run.category,
                        "\(locale) \(number)"
                    )
                }
            }
            for entry in language.rest {
                #expect(
                    PluralRules.category(of: entry.number, locale: locale).rawValue == entry.category,
                    "\(locale) \(entry.number)"
                )
            }
        }
    }

    @Test func pricesPerPeriodMatchTheReference() throws {
        struct Vector: Decodable {
            let name: String
            let price: String
            let fractionDigits: Int
            let period: ProductFacts.Period
            let expected: [String: String]
        }
        let vectors: [Vector] = try FlowFixtures.decode("prices")
        #expect(vectors.count == 10)
        for vector in vectors {
            let facts = ProductFacts(
                name: "", price: try #require(Decimal(string: vector.price)), displayPrice: "", currency: "USD",
                fractionDigits: vector.fractionDigits, period: vector.period, offer: nil
            )
            for unit in ProductFacts.Unit.allCases {
                let expected = try #require(Decimal(string: vector.expected[unit.rawValue] ?? ""))
                #expect(facts.price(per: unit) == expected, "\(vector.name) per \(unit)")
            }
        }
    }

    @Test func aOneTimePurchaseHasNoPricePerPeriod() {
        let arguments = ProductFacts.sample(unit: nil).arguments { "\($0)" }
        #expect(arguments["period"] == .string("none"))
        #expect(arguments["period_count"] == .number(0))
        #expect(arguments["price_per_week"] == .string(""))
        #expect(arguments["offer"] == .string("none"))
    }

    @Test func pricesAreWrittenInTheShownLocale() {
        let facts = ProductFacts.sample()
        #expect(facts.formatted(1.15, locale: "en") == "$1.15")
        #expect(facts.formatted(1.15, locale: "de").contains("1,15"))
        // No region: the language alone; no such language: English, never the device's.
        #expect(facts.formatted(1.15, locale: "pt-BRA").contains("1,15"))
        #expect(facts.formatted(1.15, locale: "xx") == "$1.15")
    }

    @Test func theShownLocaleIsTheAskedOneItsLanguageOrTheDefault() throws {
        let flow = try FlowFixtures.flow("imported/onboarding")
        #expect(flow.shownLocale(for: "ru") == "ru")
        #expect(flow.shownLocale(for: "ru-RU") == "ru")
        #expect(flow.shownLocale(for: "fr-FR") == "en")
        #expect(FlowTexts(flow: flow, locale: "ar-EG").isRightToLeft)
        // Hebrew is not in this flow: it is shown in English, left to right.
        #expect(!FlowTexts(flow: flow, locale: "he").isRightToLeft)
    }

    @Test func theDevicesLanguageIsNamedAsTheFlowNamesIt() {
        #expect(LocaleTag.device(preferred: ["pt_BR"], offered: []) == "pt-BR")
        #expect(LocaleTag.device(preferred: ["zh-Hans-CN", "en"], offered: ["zh-Hans", "en"]) == "zh-Hans")
        #expect(LocaleTag.device(preferred: ["zh-Hant-TW"], offered: ["zh-TW"]) == "zh-TW")
        #expect(LocaleTag.device(preferred: ["zh-Hans-CN"], offered: ["en"]) == "zh-Hans-CN")
        #expect(LocaleTag.device(preferred: [], offered: ["en"]) == "en")
    }
}
