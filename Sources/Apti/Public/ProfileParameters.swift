import Foundation

extension Apti {
    /// Changes to the profile fields only the app knows. Built like
    /// `AdaptyProfileParameters`: every call returns a changed copy.
    public struct ProfileParameters: Sendable {
        /// `nil`: not touched; `.clear`: send `null`.
        var customerUserId: PendingValue<String>?
        /// A `nil` value removes the key.
        var attributeChanges: [String: AttributeValue?]

        public init() {
            self.customerUserId = nil
            self.attributeChanges = [:]
        }

        /// The app's own user id, 1 to 256 characters; `nil` clears it on the server.
        public func with(customerUserId: String?) -> ProfileParameters {
            var copy = self
            copy.customerUserId = customerUserId.map { .set($0) } ?? .clear
            return copy
        }

        /// Sets one custom attribute. At most 30 keys of 1 to 128 characters;
        /// a string value is at most 1,024 characters.
        public func with(customAttribute value: AttributeValue, forKey key: String) -> ProfileParameters {
            var copy = self
            copy.attributeChanges[key] = .some(value)
            return copy
        }

        /// Removes one custom attribute.
        public func removingCustomAttribute(forKey key: String) -> ProfileParameters {
            var copy = self
            copy.attributeChanges[key] = .some(nil)
            return copy
        }
    }
}

/// A profile field the app changed: a new value, or an explicit `null`.
enum PendingValue<T: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    case set(T)
    case clear
}

/// The server's limits on the fields the app sets (protocol v1). Lengths
/// are UTF-16 code units, as the server counts them; a NUL makes the server refuse
/// the whole body, so a string with one is never sent.
enum ProfileLimits {
    static let maxCustomAttributes = 30
    static let maxKeyLength = 128
    static let maxStringLength = 1024
    static let maxCustomerUserIdLength = 256
    static let maxAttributionBytes = 16_384

    static func isValidKey(_ key: String) -> Bool {
        isStorable(key) && (1...maxKeyLength).contains(key.utf16.count)
    }

    static func isValidValue(_ value: Apti.AttributeValue) -> Bool {
        switch value {
        case .string(let string):
            return isStorable(string) && string.utf16.count <= maxStringLength
        case .double(let double):
            return double.isFinite
        case .int, .bool:
            return true
        }
    }

    static func isValidCustomerUserId(_ id: String) -> Bool {
        isStorable(id) && (1...maxCustomerUserIdLength).contains(id.utf16.count)
    }

    static func isStorable(_ text: String) -> Bool {
        !text.unicodeScalars.contains("\u{0}")
    }
}
