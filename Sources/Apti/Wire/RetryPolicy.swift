import Foundation

/// What to do with a request after one answer.
enum Disposition: Equatable, Sendable {
    /// `2xx`: done.
    case delivered
    /// Try again after `after` seconds (the server's `Retry-After`) or the next backoff step.
    case retry(after: TimeInterval?)
    /// Our server's final refusal (`400` or `409 idempotency_conflict` with a known
    /// code): never resend.
    case drop
    /// An answer that is not our server's final word — a proxy's or CDN's page, a
    /// wrong domain, an unknown code: keep the data, stop this pass, try at the next trigger.
    case retryLater
    /// `401` or `403`, whatever the body: nothing more is sent until the next launch.
    case unauthorized
    /// `404 profile_not_found`: register first, then resend with the same key.
    case profileNotFound
    /// `413 invalid_body`: split the batch.
    case tooLarge
}

/// The server's retry rules (protocol v1, "Errors"), with Adapty's backoff.
enum RetryPolicy {
    /// One try and four retries, as the server expects.
    static let maxAttempts = 5
    /// A `Retry-After` up to this long is waited out inside the pass; a longer one
    /// stops the pass, and nothing is sent before it ends.
    static let maxInPassWait: TimeInterval = 30
    /// After a pass stopped on a temporary failure, the next one runs this much later
    /// for as long as the process lives (Adapty's events: 20 s after an error).
    static let retryInterval: TimeInterval = 20

    static func disposition(status: Int, errorCode: String?, retryAfter: String?) -> Disposition {
        switch status {
        case 200...299:
            return .delivered
        case 401, 403:
            return .unauthorized
        case 400:
            return finalCodes.contains(errorCode ?? "") ? .drop : .retryLater
        case 404:
            return errorCode == "profile_not_found" ? .profileNotFound : .retryLater
        case 409:
            // With Retry-After the first request is still running; without it the
            // key belongs to another request and a retry would conflict forever.
            if let hint = serverHint(retryAfter) { return .retry(after: hint) }
            return errorCode == "idempotency_conflict" ? .drop : .retryLater
        case 413:
            return errorCode == "invalid_body" ? .tooLarge : .retryLater
        case 429, 500...599:
            return .retry(after: serverHint(retryAfter))
        default:
            return .retryLater
        }
    }

    /// The pause after the `attempt`-th failed try: the server's hint as is, or a
    /// `jitter` (0...1) share of `1 s × 2^attempt` held to 30 s, at least 0.5 s.
    static func delay(afterFailedAttempt attempt: Int, serverHint: TimeInterval?, jitter: Double) -> TimeInterval {
        if let serverHint { return serverHint }
        let exponent = min(max(attempt, 0), 16)
        let bound = min(baseDelay * Double(1 << exponent), maxDelay)
        return max(minDelay, bound * min(max(jitter, 0), 1))
    }
}

private extension RetryPolicy {
    static let finalCodes: Set<String> = ["invalid_body", "bundle_mismatch", "environment_mismatch"]
    static let baseDelay: TimeInterval = 1
    static let minDelay: TimeInterval = 0.5
    static let maxDelay: TimeInterval = 30
    static let maxServerHint: TimeInterval = 86_400

    /// `Retry-After` in seconds, held to 1 s...1 day.
    static func serverHint(_ value: String?) -> TimeInterval? {
        guard let value,
              let seconds = Double(value.trimmingCharacters(in: .whitespaces)),
              seconds.isFinite
        else { return nil }
        let clamped = min(max(seconds, 1), maxServerHint)
        return clamped.rounded(.up)
    }
}
