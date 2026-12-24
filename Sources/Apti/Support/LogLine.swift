import Foundation

/// The words of the log's lines about what went through. They name what the developer set up in
/// the app and the console (placement keys, products, events, access levels, custom attribute
/// keys) and never the key, a profile id, a user id, a transaction, a token or an attribute's value.
enum LogLine {
    static func activated(_ mode: Apti.PurchaseMode) -> String {
        "Activated: SDK \(Apti.sdkVersion); "
            + (mode == .sdk ? "the SDK buys and restores" : "the app buys, and hands its purchases to the SDK")
    }

    /// The registration's answer, with what it carried by name.
    static func profileTaken(_ sent: PendingProfile, tokenSent: Bool) -> String {
        var parts: [String] = []
        if sent.customerUserId != nil { parts.append("its customer user id") }
        if sent.customAttributesPending {
            let keys = sent.customAttributes.keys.sorted()
            parts.append(keys.isEmpty ? "no custom attributes" : "custom attributes: " + keys.joined(separator: ", "))
        }
        if sent.attribution != nil { parts.append("attribution") }
        if tokenSent { parts.append("the Apple Ads token") }
        return parts.isEmpty ? "The server took the profile" : "The server took the profile with " + parts.joined(separator: "; ")
    }

    static let profileUnchanged = "Nothing new for the profile since its last registration; none was sent"
    static let profileWaits = "The profile could not be sent (no network, or the server is busy); it is sent again later"
    static let reportsWait = "Purchases could not be sent (no network, or the server is busy); they are sent again later"

    static func reportTaken(_ count: Int, of source: RequestSource) -> String {
        let what: String
        switch source {
        case .purchase: what = "a purchase"
        case .restore: what = "a restore"
        case .observer: what = "the device's purchase history"
        case .unfinished: what = "a purchase that ended later"
        }
        return "The server took \(count) \(count == 1 ? "transaction" : "transactions") of \(what)"
    }

    static func reportRefused(_ codes: [String]) -> String {
        "The server refused \(codes.count) \(codes.count == 1 ? "transaction" : "transactions"): "
            + Set(codes).sorted().joined(separator: ", ")
    }

    // MARK: Placements

    static func placement(_ placement: Apti.Placement, _ loaded: LoadedPlacement) -> String {
        var parts: [String] = []
        switch placement.content {
        case .flow:
            parts.append(placement.context.flowVersion.map { "a flow, version \($0)" } ?? "a flow")
        case .customPaywall(let paywall):
            let count = paywall.productIds.count
            parts.append("the app's own paywall with \(count) \(count == 1 ? "product" : "products")")
        case .none(let reason):
            parts.append("nothing of ours (\(reason.rawValue))")
        }
        if let variant = placement.variantId { parts.append("variant \(variant)") }
        switch loaded.source {
        case .server:
            // A fresh answer kept on the device is the server's too, and needs no wait.
            parts.append(loaded.waitMilliseconds > 0 ? "from the server in \(loaded.waitMilliseconds) ms" : "from the server's recent answer")
        case .stored: parts.append("from a stored answer: the server did not answer in time")
        case .manifest: parts.append("from the published state on the device")
        case .fallbackFile: parts.append("from the fallback file")
        }
        return "Placement \(placement.key): " + parts.joined(separator: ", ")
    }

    static func placementUnavailable(_ key: String) -> String {
        "Placement \(key): no answer in time, and nothing on the device; the app shows its own screen"
    }

    static func invalidPlacement(_ key: String) -> String {
        "Placement \"\(key.prefix(80))\": a key is a-z, 0-9 and _, 1 to 64 characters"
    }

    static func missingProducts(_ missing: [String], of count: Int) -> String {
        "The App Store did not return \(missing.count) of \(count) products: " + missing.joined(separator: ", ")
    }

    static func productsCame(_ count: Int, of asked: Int) -> String {
        "The App Store returned \(count) of the \(asked) missing products when asked again; they are drawn"
    }

    static func manifestRead(_ manifest: FlowManifest, _ environment: WireEnvironment) -> String {
        "The flows' manifest for \(environment.rawValue) was read: \(manifest.placements.count) placements"
    }

    static func noManifest(_ environment: WireEnvironment) -> String {
        "The CDN has no flows for this app in \(environment.rawValue): nothing is published there, or flows are switched off"
    }

    // MARK: Events

    static func eventQueued(_ event: SDKEvent) -> String {
        "Event \(event.name)" + (event.placement.map { " in \($0)" } ?? "")
            + (event.screen.map { ", screen \($0)" } ?? "") + " is queued"
    }

    /// The events by name and placement, in the order they first came.
    static func eventsTaken(_ events: [SDKEvent]) -> String {
        var groups: [(name: String, placement: String?, count: Int)] = []
        for event in events {
            if let index = groups.firstIndex(where: { $0.name == event.name && $0.placement == event.placement }) {
                groups[index].count += 1
            } else {
                groups.append((event.name, event.placement, 1))
            }
        }
        let names = groups.map { group in
            group.name + (group.count > 1 ? " ×\(group.count)" : "") + (group.placement.map { " in \($0)" } ?? "")
        }
        return "The server took \(events.count) \(events.count == 1 ? "event" : "events"): " + names.joined(separator: ", ")
    }

    static func eventsWait(_ count: Int) -> String {
        "\(count) \(count == 1 ? "event" : "events") could not be sent (no network, or the server is busy); sent again later"
    }

    // MARK: Purchases and access

    static func purchase(of product: String, _ outcome: Apti.PurchaseOutcome) -> String {
        let ending: String
        switch outcome {
        case .purchased: ending = "purchased"
        case .cancelled: ending = "cancelled"
        case .pending: ending = "pending: waiting for approval or for the bank"
        case .failed(let error): ending = "failed: \(error.localizedDescription)"
        }
        return "Purchase of \(product): \(ending)"
    }

    static func restore(_ outcome: Apti.RestoreOutcome) -> String {
        switch outcome {
        case .restored: return "Restore: restored"
        case .nothingToRestore: return "Restore: nothing to restore"
        case .cancelled: return "Restore: cancelled"
        case .failed(let error): return "Restore: failed: \(error.localizedDescription)"
        }
    }

    static func access(_ levels: [Apti.AccessLevel]) -> String {
        let active = levels.filter(\.isActive).sorted { $0.id < $1.id }
        guard !active.isEmpty else { return "Access: no active level" }
        return "Access: " + active.map { level in
            level.id + (level.expiresAt.map { " until \($0.formatted(.iso8601))" } ?? " with no end")
        }.joined(separator: ", ")
    }
}
