import CryptoKit
import Foundation

/// Whom the markers in `state.json` belong to: a profile and an API key (its
/// SHA-256, never the key itself).
struct StateOwner: Codable, Sendable, Equatable {
    let profileId: String
    let apiKeyHash: String

    init(profileId: String, apiKey: String) {
        self.profileId = profileId
        self.apiKeyHash = SHA256.hash(data: Data(apiKey.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Profile fields the app set that the server has not accepted yet.
struct PendingProfile: Codable, Sendable, Equatable {
    /// `nil`: nothing to send.
    var customerUserId: PendingValue<String>?
    /// The whole custom attribute map: the server replaces it whole.
    var customAttributes: [String: Apti.AttributeValue]
    /// Whether `customAttributes` still has to be sent.
    var customAttributesPending: Bool
    /// `nil`: nothing to send.
    var attribution: [String: Apti.AttributeValue]?
    /// The hash of `attribution`, recorded as delivered on a `2xx`.
    var attributionHash: String?

    static let empty = PendingProfile(
        customerUserId: nil,
        customAttributes: [:],
        customAttributesPending: false,
        attribution: nil,
        attributionHash: nil
    )
}

/// What Apple's attribution API answered for this install.
struct AppleAdsState: Codable, Sendable, Equatable {
    /// Apple's record as `asa_*` fields; `nil` until Apple answers `200`.
    var fields: [String: Apti.AttributeValue]?
    /// Lookups Apple ended with `404` or `400`. The SDK stops asking at `AppleAdsLookup.maxFailedLookups`.
    var failedLookups: Int
}

/// Everything the SDK keeps on disk between launches. A successor SDK may read
/// this file (`state.json`), so its format is versioned by `formatVersion`.
struct PersistedState: Codable, Sendable, Equatable {
    static let currentFormatVersion = 1

    static let empty = PersistedState(
        formatVersion: currentFormatVersion,
        owner: nil,
        pending: .empty,
        deliveredAttributionHash: nil,
        asaTokenDelivered: false,
        reports: [],
        reportedTransactionIds: []
    )

    var formatVersion: Int
    /// `nil` in a file written before owners existed: taken over as is.
    var owner: StateOwner?
    var pending: PendingProfile
    var deliveredAttributionHash: String?
    var asaTokenDelivered: Bool
    var reports: [OutboxReport]
    /// Transaction ids the server answered for in this install, oldest first.
    var reportedTransactionIds: [String]
    /// The app's latest attribution as sent, without Apple's fields. Absent in a
    /// file written before Apple Ads lookups existed.
    var appAttribution: [String: Apti.AttributeValue]?
    /// Absent until Apple's attribution API answered once.
    var appleAds: AppleAdsState?
    /// The app's user this profile belongs to, once they signed in.
    var signedInUserId: String?
    /// The profile was started by a sign-out: it is no new install.
    var isMadeByLogout: Bool?
    /// The first transactions of the chains that belong to a user who left this device.
    var othersChains: [String]?
    /// Custom attribute keys set by `setIntegrationIdentifier`, sorted: ids of the install, not
    /// of a user, so they go over to the device's next profile.
    var integrationKeys: [String]?
    /// The owner whose profile the server took. Its install date and environment were fixed then,
    /// so its registrations wait for no `AppTransaction`. Absent in a file of an earlier SDK.
    var registeredOwner: StateOwner?

    /// Whether the custom attributes hold one of the install's integration ids.
    var holdsIntegrationIds: Bool {
        (integrationKeys ?? []).contains { pending.customAttributes[$0] != nil }
    }

    /// Drops reports older than 30 days, keeps the 100 newest, and the last 5,000 reported ids.
    mutating func evict(now: Date) {
        let oldest = now.addingTimeInterval(-Self.maxReportAge)
        reports.removeAll { $0.createdAt < oldest }
        if reports.count > Self.maxReports {
            let keep = Set(reports.sorted { $0.createdAt > $1.createdAt }.prefix(Self.maxReports).map(\.id))
            reports.removeAll { !keep.contains($0.id) }
        }
        trimReportedIds()
    }

    /// Makes `owner` the owner. A file without one is taken over as is; a file of
    /// another profile or API key (a backup restored without the Keychain, a new
    /// key) forgets what that owner had delivered, so the new one gets it all
    /// again. Queued reports stay: each goes under its own profile id.
    /// Returns whether the file belonged to another owner.
    @discardableResult
    mutating func claim(by owner: StateOwner) -> Bool {
        defer { self.owner = owner }
        guard let previous = self.owner, previous != owner else { return false }
        deliveredAttributionHash = nil
        asaTokenDelivered = false
        reportedTransactionIds = []
        pending.customAttributesPending = !pending.customAttributes.isEmpty
        signedInUserId = nil
        isMadeByLogout = nil
        return true
    }

    /// The device goes over to another profile: a user signed in or out. What the app told about
    /// the previous one stays with them, and so does the install's attribution; the install's
    /// integration ids go on to the next one. Transactions already reported are not reported
    /// again: each stays with the profile that reported it.
    mutating func move(to owner: StateOwner, userId: String?, isLogout: Bool, leaving chains: [String]) {
        self.owner = owner
        let keys = Set(integrationKeys ?? [])
        let installIds = pending.customAttributes.filter { keys.contains($0.key) }
        pending = .empty
        pending.customAttributes = installIds
        pending.customAttributesPending = !installIds.isEmpty
        integrationKeys = installIds.isEmpty ? nil : installIds.keys.sorted()
        asaTokenDelivered = true
        signedInUserId = userId
        isMadeByLogout = isLogout ? true : nil
        othersChains = Array(Set(othersChains ?? []).union(chains)).sorted()
    }

    /// Adds ids the server answered for, without repeats, keeping their order.
    mutating func markReported(_ ids: [String]) {
        var known = Set(reportedTransactionIds)
        for id in ids where known.insert(id).inserted {
            reportedTransactionIds.append(id)
        }
        trimReportedIds()
    }
}

private extension PersistedState {
    static let maxReportAge: TimeInterval = 30 * 86_400
    static let maxReports = 100
    static let maxReportedIds = 5_000

    mutating func trimReportedIds() {
        if reportedTransactionIds.count > Self.maxReportedIds {
            reportedTransactionIds.removeFirst(reportedTransactionIds.count - Self.maxReportedIds)
        }
    }
}
