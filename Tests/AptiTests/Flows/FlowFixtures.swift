import Foundation
import Testing
@testable import Apti

/// The fixtures every renderer of flows is checked with, copied from the server's repository.
enum FlowFixtures {
    static let importedNames = ["onboarding", "onboarding-video", "paywall-carousel", "free-badge", "warmup"]

    static func data(_ path: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return try Data(contentsOf: url.appendingPathComponent("flows/\(path).json"))
    }

    static func decode<Value: Decodable>(_ path: String, as type: Value.Type = Value.self) throws -> Value {
        try JSONDecoder().decode(type, from: try data(path))
    }

    static func flow(_ path: String) throws -> FlowDocument {
        try decode("v2/\(path)")
    }
}

/// A product's facts as the fixtures write them.
struct FactsFixture: Decodable {
    let name: String
    let price: String
    let displayPrice: String
    let currency: String
    let fractionDigits: Int
    let period: ProductFacts.Period?
    let offer: ProductFacts.Offer?

    var facts: ProductFacts {
        ProductFacts(
            name: name,
            price: Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")) ?? 0,
            displayPrice: displayPrice,
            currency: currency,
            fractionDigits: fractionDigits,
            period: period,
            offer: offer
        )
    }
}

extension ProductFacts {
    static func sample(
        price: Decimal = 59.99, unit: Unit? = .year, offer: Offer? = nil, name: String = "Yearly"
    ) -> ProductFacts {
        ProductFacts(
            name: name, price: price, displayPrice: "$\(price)", currency: "USD", fractionDigits: 2,
            period: unit.map { Period(unit: $0, count: 1) }, offer: offer
        )
    }
}
