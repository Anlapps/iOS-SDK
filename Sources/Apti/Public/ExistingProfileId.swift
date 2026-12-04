import Foundation
import Security

extension Apti {
    /// What an earlier integration knows about this install's profile id. The SDK
    /// asks every time it tries to read its identity, so an id that cannot be read
    /// yet (a locked device) is picked up later instead of being replaced.
    public enum ExistingProfileId: Sendable, Equatable {
        /// The earlier integration's id.
        case id(String)
        /// The earlier integration never stored one: the SDK makes a new id.
        case absent
        /// It may exist but cannot be read now (for example, before the first
        /// unlock): the SDK makes no id and tries again later.
        case unreadable

        /// Reads a generic-password Keychain item an earlier integration wrote.
        /// For KeychainSwift, `account` is its key and `service` is `nil`.
        public static func keychainItem(account: String, service: String? = nil) -> ExistingProfileId {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            if let service {
                query[kSecAttrService as String] = service
            }
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            return from(status: status, data: item as? Data)
        }
    }
}

extension Apti.ExistingProfileId {
    /// A Keychain read as an answer: found, not found, or not readable now.
    static func from(status: OSStatus, data: Data?) -> Apti.ExistingProfileId {
        switch status {
        case errSecSuccess:
            guard let data, let value = String(data: data, encoding: .utf8), !value.isEmpty else { return .absent }
            return .id(value)
        case errSecItemNotFound:
            return .absent
        default:
            return .unreadable
        }
    }
}
