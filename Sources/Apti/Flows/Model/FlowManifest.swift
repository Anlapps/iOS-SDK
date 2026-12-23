import Foundation

/// The published state of an app's flows in one environment, from the CDN or the fallback file.
/// The SDK matches no audiences in it: it is read when the server does not answer.
struct FlowManifest: Decodable, Sendable, Equatable {
    struct Placement: Decodable, Sendable, Equatable {
        let type: String
        let enabled: Bool
        let remoteConfig: JSONValue?
        let rules: [Rule]
    }

    struct Rule: Decodable, Sendable, Equatable {
        let id: String?
        let variants: [Variant]
    }

    struct Variant: Decodable, Sendable, Equatable {
        let id: String?
        let flow: FlowReference?
        let products: [String]?
    }

    struct FlowReference: Decodable, Sendable, Equatable {
        struct Fallback: Decodable, Sendable, Equatable {
            let bundle: String
            let minSdk: String
            let flowVersionId: String?
        }

        let bundle: String
        let minSdk: String
        let flowVersionId: String?
        /// The version an SDK too old for this one shows.
        let fallback: Fallback?
    }

    static let defaultFetchTimeout: TimeInterval = 3
    /// The `minSdk` of a flow no released SDK draws.
    static let unreleasedSDK = "9999.0.0"

    let publicationId: String
    let fetchTimeoutMs: Double?
    let placements: [String: Placement]
    /// Store → product id → the access level it gives. A manifest may have none.
    let productAccess: [String: [String: String]]?

    var fetchTimeout: TimeInterval {
        guard let fetchTimeoutMs, fetchTimeoutMs > 0 else { return Self.defaultFetchTimeout }
        return fetchTimeoutMs / 1_000
    }

    /// The access levels of the App Store's products; `nil` when the manifest names none.
    var appleAccess: [String: String]? {
        productAccess.map { $0["apple"] ?? [:] }
    }
}

extension FlowManifest {
    /// What a placement shows without the server: its last rule, the one for everyone, and that
    /// rule's first variant, if this SDK can draw it. `nil`: nothing it can show. `unreleased`: a
    /// flow no released SDK draws counts as one this SDK can.
    func decision(for key: String, sdkVersion: String, unreleased: Bool = false) -> PlacementDecision.Offline? {
        guard let placement = placements[key], placement.enabled,
              let ruleIndex = placement.rules.indices.last,
              let variant = placement.rules[ruleIndex].variants.first
        else { return nil }

        var properties: [String: Apti.AttributeValue] = [
            "publication_id": .string(publicationId),
            "rule_index": .int(ruleIndex),
            "variant_index": .int(0)
        ]
        properties["rule_id"] = placement.rules[ruleIndex].id.map { .string($0) }
        properties["variant_id"] = variant.id.map { .string($0) }

        let content: PlacementDecision.Content
        if placement.type == "custom_paywall" {
            content = .customPaywall(products: variant.products ?? [], remoteConfig: placement.remoteConfig)
        } else if let flow = variant.flow {
            if VersionOrder.compare(sdkVersion, flow.minSdk) != .orderedAscending || (unreleased && flow.minSdk == Self.unreleasedSDK) {
                content = .flow(bundle: flow.bundle, version: flow.flowVersionId)
            } else if let fallback = flow.fallback,
                      VersionOrder.compare(sdkVersion, fallback.minSdk) != .orderedAscending {
                content = .flow(bundle: fallback.bundle, version: fallback.flowVersionId)
            } else {
                return nil
            }
        } else {
            return nil
        }
        return PlacementDecision.Offline(content: content, eventProperties: properties)
    }
}

extension PlacementDecision {
    /// What a manifest gives without the server.
    struct Offline: Sendable, Equatable {
        let content: Content
        let eventProperties: [String: Apti.AttributeValue]
    }
}

/// Versions as dot-separated whole numbers: a suffix is ignored and a missing part is 0.
enum VersionOrder {
    static func compare(_ left: String, _ right: String) -> ComparisonResult {
        let left = parts(left)
        let right = parts(right)
        for index in 0..<max(left.count, right.count) {
            let one = index < left.count ? left[index] : 0
            let other = index < right.count ? right[index] : 0
            if one != other { return one < other ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}

private extension VersionOrder {
    static func parts(_ version: String) -> [Int] {
        version.prefix { $0 == "." || ("0"..."9").contains($0) }
            .split(separator: ".", omittingEmptySubsequences: false)
            .map { Int($0) ?? 0 }
    }
}

/// A published flow and the files it draws with.
package struct FlowBundle: Decodable, Sendable, Equatable {
    package struct Asset: Decodable, Sendable, Equatable {
        package let kind: String
        /// Where the CDN keeps the file; taken as is, never built from the hash.
        package let path: String?
    }

    package let flow: FlowDocument
    package let assets: [String: Asset]

    package init(flow: FlowDocument, assets: [String: Asset]) {
        self.flow = flow
        self.assets = assets
    }
}

/// The file built into the app for a first launch without a network: the production flows with
/// their images and fonts inside (a video is its poster only).
struct FallbackFile: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let kind: String
        let base64: String
    }

    let manifest: FlowManifest
    let bundles: [String: FlowBundle]
    let assets: [String: Asset]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        manifest = try container.decode(FlowManifest.self, forKey: .manifest)
        assets = try container.decodeIfPresent([String: Asset].self, forKey: .assets) ?? [:]
        // A bundle of a schema this build does not draw is left out.
        bundles = try container.decode([String: Attempt].self, forKey: .bundles).compactMapValues(\.bundle)
    }

    private struct Attempt: Decodable {
        let bundle: FlowBundle?

        init(from decoder: Decoder) throws {
            bundle = try? FlowBundle(from: decoder)
        }
    }

    private enum Key: String, CodingKey {
        case manifest, bundles, assets
    }
}
