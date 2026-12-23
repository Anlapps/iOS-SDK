import Foundation
import StoreKit

/// One transaction to report: its signed JWS, its id and its App Store environment.
struct ReportItem: Codable, Sendable, Equatable {
    let jws: String
    let transactionId: String
    let environment: WireEnvironment
    /// The first transaction of its chain.
    var originalId: String?
}

/// StoreKit's environment names to the wire's. Xcode transactions are never
/// reported: their signature does not verify on the server and would refuse the whole request.
enum StoreEnvironmentMapping {
    static func wire(fromStoreKit raw: String) -> WireEnvironment? {
        switch raw {
        case "Production":
            return .production
        case "Sandbox":
            return .sandbox
        default:
            return nil
        }
    }
}

/// Reads the id and environment out of a JWS without verifying it — the server verifies.
enum JWSPayload {
    static func reportItem(fromJWS jws: String) -> ReportItem? {
        let parts = jws.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let data = base64URLDecoded(String(parts[1])),
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let transactionId = transactionId(payload["transactionId"]),
              let rawEnvironment = payload["environment"] as? String,
              let environment = StoreEnvironmentMapping.wire(fromStoreKit: rawEnvironment)
        else { return nil }
        return ReportItem(
            jws: jws, transactionId: transactionId, environment: environment,
            originalId: self.transactionId(payload["originalTransactionId"])
        )
    }
}

/// A StoreKit 2 verification result as a report item: verified, non-Xcode only.
enum StoreKitItem {
    static func reportItem(from result: VerificationResult<Transaction>) -> ReportItem? {
        guard case .verified(let transaction) = result,
              let environment = environment(of: transaction)
        else { return nil }
        return ReportItem(
            jws: result.jwsRepresentation, transactionId: String(transaction.id), environment: environment,
            originalId: String(transaction.originalID)
        )
    }

    static func environment(of transaction: Transaction) -> WireEnvironment? {
        StoreEnvironmentMapping.wire(fromStoreKit: transaction.environment.rawValue)
    }
}

private extension JWSPayload {
    static func base64URLDecoded(_ text: String) -> Data? {
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }

    static func transactionId(_ value: Any?) -> String? {
        if let string = value as? String, !string.isEmpty {
            return string
        }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.stringValue
        }
        return nil
    }
}
