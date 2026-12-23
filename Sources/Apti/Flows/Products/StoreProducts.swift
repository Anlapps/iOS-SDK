import Foundation
import StoreKit

extension Apti {
    /// A product as the App Store sells it to this user.
    public struct Product: Sendable, Identifiable, Equatable {
        /// The App Store's product id.
        public let id: String
        /// `nil` only for a product made for a preview or a test.
        public let storeKitProduct: StoreKit.Product?
        package let facts: ProductFacts
        /// The offer the App Store's page promised with a promoted purchase.
        let promotedOffer: StoreKit.Product.SubscriptionOffer?

        package init(id: String, facts: ProductFacts, storeKitProduct: StoreKit.Product? = nil) {
            self.init(id: id, facts: facts, storeKitProduct: storeKitProduct, promotedOffer: nil)
        }

        init(
            id: String, facts: ProductFacts, storeKitProduct: StoreKit.Product?,
            promotedOffer: StoreKit.Product.SubscriptionOffer?
        ) {
            self.id = id
            self.facts = facts
            self.storeKitProduct = storeKitProduct
            self.promotedOffer = promotedOffer
        }

        /// A product without a store, for tests and previews of the app's own screens. It cannot
        /// be bought.
        public init(
            id: String, displayName: String, price: Decimal, displayPrice: String, currencyCode: String,
            subscriptionPeriod: SubscriptionPeriod? = nil, introductoryOffer: IntroductoryOffer? = nil
        ) {
            self.init(id: id, facts: ProductFacts(
                name: displayName, price: price, displayPrice: displayPrice, currency: currencyCode,
                fractionDigits: 2, period: subscriptionPeriod, offer: introductoryOffer
            ))
        }

        public var displayName: String { facts.name }
        public var price: Decimal { facts.price }
        /// The price as the App Store writes it.
        public var displayPrice: String { facts.displayPrice }
        public var currencyCode: String { facts.currency }
        /// `nil` for a purchase that does not renew.
        public var subscriptionPeriod: SubscriptionPeriod? { facts.period }
        /// The introductory offer; `nil` when there is none or this user has used it up.
        public var introductoryOffer: IntroductoryOffer? { facts.offer }

        /// The price for a day, a week, a month or a year, rounded down; `nil` for a purchase that
        /// does not renew.
        public func price(per unit: SubscriptionPeriod.Unit) -> Decimal? {
            facts.price(per: unit)
        }

        /// The same price written as the App Store writes this product's.
        public func displayPrice(per unit: SubscriptionPeriod.Unit) -> String? {
            guard let amount = price(per: unit) else { return nil }
            if let storeKitProduct { return amount.formatted(storeKitProduct.priceFormatStyle) }
            return facts.formatted(amount, locale: Locale.current.identifier)
        }

        public static func == (lhs: Product, rhs: Product) -> Bool {
            lhs.id == rhs.id && lhs.facts == rhs.facts
        }
    }
}

/// Where the products of a flow come from.
protocol ProductSource: Sendable {
    /// The products the store returned, by id.
    func products(_ ids: [String]) async -> [String: Apti.Product]
    /// A product the App Store itself handed over, with the offer it promised.
    func promoted(_ product: StoreKit.Product, offer: StoreKit.Product.SubscriptionOffer?) async -> Apti.Product
}

/// StoreKit 2. The products are kept for the process; whether the user can take the introductory
/// offer is asked every time, since a purchase changes it.
actor StoreKitProducts: ProductSource {
    var known: [String: StoreKit.Product] = [:]

    func products(_ ids: [String]) async -> [String: Apti.Product] {
        let missing = Set(ids).subtracting(known.keys)
        if !missing.isEmpty, let loaded = try? await StoreKit.Product.products(for: missing) {
            for product in loaded { known[product.id] = product }
        }
        var products: [String: Apti.Product] = [:]
        for id in ids {
            guard let product = known[id] else { continue }
            products[id] = Apti.Product(id: id, facts: await Self.facts(of: product), storeKitProduct: product)
        }
        return products
    }

    func promoted(_ product: StoreKit.Product, offer: StoreKit.Product.SubscriptionOffer?) async -> Apti.Product {
        known[product.id] = product
        return Apti.Product(
            id: product.id, facts: await Self.facts(of: product), storeKitProduct: product, promotedOffer: offer
        )
    }
}

private extension StoreKitProducts {
    static func facts(of product: StoreKit.Product) async -> ProductFacts {
        let style = product.priceFormatStyle
        var offer: ProductFacts.Offer?
        if let subscription = product.subscription, let introductory = subscription.introductoryOffer,
           await subscription.isEligibleForIntroOffer {
            offer = ProductFacts.Offer(introductory)
        }
        return ProductFacts(
            name: product.displayName,
            price: product.price,
            displayPrice: product.displayPrice,
            currency: style.currencyCode,
            fractionDigits: fractionDigits(currency: style.currencyCode, locale: style.locale),
            period: product.subscription.flatMap { ProductFacts.Period($0.subscriptionPeriod) },
            offer: offer
        )
    }

    static func fractionDigits(currency: String, locale: Locale) -> Int {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = locale
        formatter.currencyCode = currency
        return formatter.maximumFractionDigits
    }
}

extension ProductFacts.Period {
    /// The App Store gives a week as seven days in some places; a text reads it as a week.
    init?(_ period: StoreKit.Product.SubscriptionPeriod) {
        self.init(unit: period.unit, value: period.value)
    }

    init?(unit: StoreKit.Product.SubscriptionPeriod.Unit, value: Int) {
        switch unit {
        case .day where value > 0 && value % 7 == 0:
            self.init(unit: .week, count: value / 7)
        case .day:
            self.init(unit: .day, count: value)
        case .week:
            self.init(unit: .week, count: value)
        case .month:
            self.init(unit: .month, count: value)
        case .year:
            self.init(unit: .year, count: value)
        @unknown default:
            return nil
        }
    }
}

private extension ProductFacts.Offer {
    init?(_ offer: StoreKit.Product.SubscriptionOffer) {
        guard let period = ProductFacts.Period(offer.period) else { return nil }
        let kind: Kind
        switch offer.paymentMode {
        case .freeTrial:
            kind = .freeTrial
        case .payAsYouGo:
            kind = .payAsYouGo
        case .payUpFront:
            kind = .payUpFront
        default:
            return nil
        }
        self.init(kind: kind, displayPrice: offer.displayPrice, period: period, periods: offer.periodCount)
    }
}
