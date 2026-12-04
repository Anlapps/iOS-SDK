import Foundation
import Testing
@testable import Apti

@Suite struct RetryPolicyTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let status: Int
        let code: String?
        let retryAfter: String?
        let expected: Disposition
        var testDescription: String { "\(status) \(code ?? "-") \(retryAfter ?? "-")" }
    }

    static let rows: [Row] = [
        Row(status: 200, code: nil, retryAfter: nil, expected: .delivered),
        Row(status: 204, code: nil, retryAfter: nil, expected: .delivered),
        // A final verdict only from our server: a known code.
        Row(status: 400, code: "invalid_body", retryAfter: nil, expected: .drop),
        Row(status: 400, code: "environment_mismatch", retryAfter: nil, expected: .drop),
        Row(status: 400, code: "bundle_mismatch", retryAfter: nil, expected: .drop),
        Row(status: 409, code: "idempotency_conflict", retryAfter: nil, expected: .drop),
        // Not our server's verdict, or not a final one: keep and try later.
        Row(status: 400, code: nil, retryAfter: nil, expected: .retryLater),
        Row(status: 400, code: "something_new", retryAfter: nil, expected: .retryLater),
        Row(status: 404, code: nil, retryAfter: nil, expected: .retryLater),
        Row(status: 404, code: "not_found", retryAfter: nil, expected: .retryLater),
        Row(status: 409, code: nil, retryAfter: nil, expected: .retryLater),
        Row(status: 418, code: nil, retryAfter: nil, expected: .retryLater),
        Row(status: 302, code: nil, retryAfter: nil, expected: .retryLater),
        // 401 and 403 stop the network until the next launch, whatever the body (as Adapty).
        Row(status: 401, code: "invalid_api_key", retryAfter: nil, expected: .unauthorized),
        Row(status: 401, code: nil, retryAfter: nil, expected: .unauthorized),
        Row(status: 403, code: nil, retryAfter: nil, expected: .unauthorized),
        Row(status: 404, code: "profile_not_found", retryAfter: nil, expected: .profileNotFound),
        Row(status: 409, code: "idempotency_conflict", retryAfter: "1", expected: .retry(after: 1)),
        Row(status: 413, code: "invalid_body", retryAfter: nil, expected: .tooLarge),
        Row(status: 413, code: nil, retryAfter: nil, expected: .retryLater),
        // Retry-After is honoured in full, from 1 s up to a day.
        Row(status: 429, code: "rate_limited", retryAfter: "120", expected: .retry(after: 120)),
        Row(status: 429, code: "rate_limited", retryAfter: "0", expected: .retry(after: 1)),
        Row(status: 429, code: "rate_limited", retryAfter: "999999999999", expected: .retry(after: 86_400)),
        Row(status: 500, code: "internal", retryAfter: nil, expected: .retry(after: nil)),
        Row(status: 503, code: nil, retryAfter: "abc", expected: .retry(after: nil))
    ]

    @Test(arguments: rows)
    func disposition(row: Row) {
        #expect(RetryPolicy.disposition(status: row.status, errorCode: row.code, retryAfter: row.retryAfter) == row.expected)
    }

    /// Adapty's backoff: the bound is 1 s × 2^attempt, at most 30 s; the pause is a
    /// random share of it, at least 0.5 s. A server hint wins as is.
    @Test func backoffWithJitter() {
        #expect(RetryPolicy.maxAttempts == 5)
        #expect(RetryPolicy.delay(afterFailedAttempt: 1, serverHint: nil, jitter: 1) == 2)
        #expect(RetryPolicy.delay(afterFailedAttempt: 2, serverHint: nil, jitter: 1) == 4)
        #expect(RetryPolicy.delay(afterFailedAttempt: 4, serverHint: nil, jitter: 1) == 16)
        #expect(RetryPolicy.delay(afterFailedAttempt: 5, serverHint: nil, jitter: 1) == 30)
        #expect(RetryPolicy.delay(afterFailedAttempt: 3, serverHint: nil, jitter: 0.5) == 4)
        #expect(RetryPolicy.delay(afterFailedAttempt: 1, serverHint: nil, jitter: 0) == 0.5)
        #expect(RetryPolicy.delay(afterFailedAttempt: 2, serverHint: 7, jitter: 0.1) == 7)
    }

    @Test func waitThresholds() {
        #expect(RetryPolicy.maxInPassWait == 30)
        #expect(RetryPolicy.retryInterval == 20)
    }
}
