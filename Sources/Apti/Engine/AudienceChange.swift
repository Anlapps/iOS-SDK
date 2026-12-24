import Foundation

/// What an answer about the profile may have changed of what the placements' audiences read.
enum AudienceChange: Sendable, Equatable {
    /// Nothing they read: the attribution, the device's model, the token.
    case none
    /// These custom attributes, and nothing else they read.
    case custom(Set<String>)
    /// Anything: the store country, the locale, the sign-in, the access levels, or what is not known.
    case everything
}
