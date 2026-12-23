import Foundation

extension Apti {
    /// A length of time a subscription is paid for: a week, three months.
    public struct SubscriptionPeriod: Sendable, Equatable, Codable {
        public enum Unit: String, Sendable, Codable, CaseIterable {
            case day, week, month, year
        }

        public let unit: Unit
        public let count: Int

        public init(unit: Unit, count: Int) {
            self.unit = unit
            self.count = count
        }
    }

    /// What a subscription costs at first.
    public struct IntroductoryOffer: Sendable, Equatable, Codable {
        public enum Kind: String, Sendable, Codable {
            case freeTrial = "free_trial"
            /// A lower price for the first periods, paid each period.
            case payAsYouGo = "pay_as_you_go"
            /// A lower price for the whole offer, paid at once.
            case payUpFront = "pay_up_front"
        }

        public let kind: Kind
        /// The price of one period, as the App Store writes it.
        public let displayPrice: String
        public let period: SubscriptionPeriod
        /// How many periods it lasts.
        public let periods: Int

        public init(kind: Kind, displayPrice: String, period: SubscriptionPeriod, periods: Int) {
            self.kind = kind
            self.displayPrice = displayPrice
            self.period = period
            self.periods = periods
        }
    }
}

/// What a flow's texts and conditions read of a store product.
package struct ProductFacts: Sendable, Equatable {
    package typealias Unit = Apti.SubscriptionPeriod.Unit
    package typealias Period = Apti.SubscriptionPeriod
    package typealias Offer = Apti.IntroductoryOffer

    package let name: String
    package let price: Decimal
    package let displayPrice: String
    /// ISO 4217.
    package let currency: String
    package let fractionDigits: Int
    /// `nil` for a one-time purchase.
    package let period: Period?
    /// `nil` when there is none or the user cannot take it.
    package let offer: Offer?

    package init(
        name: String, price: Decimal, displayPrice: String, currency: String,
        fractionDigits: Int, period: Period?, offer: Offer?
    ) {
        self.name = name
        self.price = price
        self.displayPrice = displayPrice
        self.currency = currency
        self.fractionDigits = fractionDigits
        self.period = period
        self.offer = offer
    }
}

extension ProductFacts {
    /// The price per `unit`, through the year and rounded down to the currency's smallest unit, in
    /// exact arithmetic: $59.99 a year is $1.15 a week. `nil` for a one-time purchase.
    package func price(per unit: Unit) -> Decimal? {
        guard let period, period.count > 0, price >= 0 else { return nil }
        let own = Self.perYear[period.unit] ?? (1, 1)
        let target = Self.perYear[unit] ?? (1, 1)
        let minor = Self.power(of: fractionDigits)
        let numerator = price * own.numerator * target.denominator * minor
        let denominator = own.denominator * Decimal(period.count) * target.numerator
        return Self.floor(numerator, over: denominator) / minor
    }

    /// Every fact by the name a text or a condition gives it.
    package func arguments(format: (Decimal) -> String) -> [String: FlowValue] {
        func per(_ unit: Unit) -> FlowValue {
            .string(price(per: unit).map(format) ?? "")
        }
        return [
            "name": .string(name),
            "price": .string(displayPrice),
            "currency": .string(currency),
            "period": .string(period?.unit.rawValue ?? "none"),
            "period_count": .number(Double(period?.count ?? 0)),
            "price_per_day": per(.day),
            "price_per_week": per(.week),
            "price_per_month": per(.month),
            "price_per_year": per(.year),
            "offer": .string(offer?.kind.rawValue ?? "none"),
            "offer_price": .string(offer?.displayPrice ?? ""),
            "offer_period": .string(offer?.period.unit.rawValue ?? "none"),
            "offer_period_count": .number(Double(offer?.period.count ?? 0)),
            "offer_periods": .number(Double(offer?.periods ?? 0))
        ]
    }

    /// `amount` in the product's currency, written as `locale` writes it.
    package func formatted(_ amount: Decimal, locale: String) -> String {
        amount.formatted(
            .currency(code: currency)
                .precision(.fractionLength(fractionDigits))
                .locale(LocaleTag.formatting(locale))
        )
    }
}

private extension ProductFacts {
    /// Units in a year: 365 days, 365/7 weeks, 12 months.
    static let perYear: [Unit: (numerator: Decimal, denominator: Decimal)] = [
        .day: (365, 1), .week: (365, 7), .month: (12, 1), .year: (1, 1)
    ]

    static func power(of digits: Int) -> Decimal {
        (0..<max(digits, 0)).reduce(Decimal(1)) { power, _ in power * 10 }
    }

    /// The whole quotient. `Decimal` division rounds, so the result is checked against the exact product.
    static func floor(_ numerator: Decimal, over denominator: Decimal) -> Decimal {
        var quotient = numerator / denominator
        var whole = Decimal()
        NSDecimalRound(&whole, &quotient, 0, .down)
        if whole * denominator > numerator { whole -= 1 }
        if (whole + 1) * denominator <= numerator { whole += 1 }
        return whole
    }
}
