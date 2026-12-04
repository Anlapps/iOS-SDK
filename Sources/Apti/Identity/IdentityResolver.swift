import Foundation
import Security

/// This install's profile id and the first launch with the SDK.
struct ProfileIdentity: Sendable, Equatable {
    let profileId: String
    let firstSeen: Date
}

enum IdentityResolution: Equatable, Sendable {
    case resolved(ProfileIdentity)
    /// The Keychain could not be read or written: no id this time. A new id is
    /// never made then, or one person would become two profiles.
    case unavailable
}

/// Reads the profile id from the Keychain or makes it once.
///
/// Order: an id the SDK already stored wins; otherwise a valid id from an
/// earlier integration is adopted; otherwise a new one is made. Only a clean
/// "no such item" (or a stored value that is not a UUID) leads to a write, and
/// an earlier id that cannot be read yet stops the resolution instead.
struct IdentityResolver {
    let keychain: KeychainStoring
    let now: @Sendable () -> Date
    let makeId: @Sendable () -> String

    init(
        keychain: KeychainStoring,
        now: @escaping @Sendable () -> Date,
        makeId: @escaping @Sendable () -> String
    ) {
        self.keychain = keychain
        self.now = now
        self.makeId = makeId
    }

    func resolve(existingProfileId: (@Sendable () -> Apti.ExistingProfileId)?) -> IdentityResolution {
        guard let profileId = resolveProfileId(existingProfileId: existingProfileId),
              let firstSeen = resolveFirstSeen()
        else { return .unavailable }
        return .resolved(ProfileIdentity(profileId: profileId, firstSeen: firstSeen))
    }
}

private extension IdentityResolver {
    static func makeFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }

    static func normalized(_ candidate: String?) -> String? {
        guard let candidate, UUID(uuidString: candidate) != nil else { return nil }
        return candidate.lowercased()
    }

    func resolveProfileId(existingProfileId: (@Sendable () -> Apti.ExistingProfileId)?) -> String? {
        switch keychain.read(account: KeychainContract.profileIdAccount) {
        case .found(let stored):
            if let valid = Self.normalized(stored) { return valid }
        case .notFound:
            break
        case .unavailable:
            return nil
        }

        let chosen: String
        switch existingProfileId?() ?? .absent {
        case .id(let existing):
            chosen = Self.normalized(existing) ?? makeId().lowercased()
        case .absent:
            chosen = makeId().lowercased()
        case .unreadable:
            return nil
        }
        guard keychain.write(chosen, account: KeychainContract.profileIdAccount) == errSecSuccess else { return nil }
        return chosen
    }

    func resolveFirstSeen() -> Date? {
        let formatter = Self.makeFormatter()
        switch keychain.read(account: KeychainContract.firstSeenAccount) {
        case .found(let stored):
            if let date = formatter.date(from: stored) { return date }
        case .notFound:
            break
        case .unavailable:
            return nil
        }

        let date = now()
        guard keychain.write(formatter.string(from: date), account: KeychainContract.firstSeenAccount) == errSecSuccess
        else { return nil }
        return date
    }
}
