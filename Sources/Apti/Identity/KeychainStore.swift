import Foundation
import Security

/// What one Keychain read found. `unavailable` is any failure other than
/// "no such item" — for example a launch before the first unlock after a reboot.
enum KeychainReadResult: Equatable, Sendable {
    case found(String)
    case notFound
    case unavailable(OSStatus)
}

protocol KeychainStoring: Sendable {
    func read(account: String) -> KeychainReadResult
    func write(_ value: String, account: String) -> OSStatus
}

/// Where the SDK keeps its ids. A successor SDK reads the same items to keep
/// the same person, so these names and formats must never change.
///
/// - Item class: `kSecClassGenericPassword`, this app's default access group,
///   not synchronizable, `kSecAttrAccessibleAfterFirstUnlock`.
/// - `kSecAttrService`: `<bundle id>.apti` (`apti` without a bundle id).
/// - `profile-id`: the profile id, a lower-case UUID string, UTF-8.
/// - `first-seen`: the first launch with the SDK, ISO 8601 (`2026-01-02T03:04:05Z`), UTF-8.
enum KeychainContract {
    static let profileIdAccount = "profile-id"
    static let firstSeenAccount = "first-seen"

    static func service(bundleIdentifier: String?) -> String {
        bundleIdentifier.map { "\($0).apti" } ?? "apti"
    }
}

/// The Security framework behind `KeychainStoring`.
struct SystemKeychain: KeychainStoring {
    let service: String

    init(service: String) {
        self.service = service
    }

    func read(account: String) -> KeychainReadResult {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
                return .unavailable(errSecDecode)
            }
            return .found(value)
        case errSecItemNotFound:
            return .notFound
        default:
            return .unavailable(status)
        }
    }

    func write(_ value: String, account: String) -> OSStatus {
        let data = Data(value.utf8)
        var item = baseQuery(account: account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecDuplicateItem else { return status }

        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        return SecItemUpdate(baseQuery(account: account) as CFDictionary, changes as CFDictionary)
    }
}

private extension SystemKeychain {
    func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
