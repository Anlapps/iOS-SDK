import Foundation
import os
import Testing
@testable import Apti

/// Answers every request from a handler and records what was sent.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Captured: Sendable {
        let request: URLRequest
        let body: Data
    }

    enum Reply: Sendable {
        case http(status: Int, headers: [String: String], body: Data)
        case failure(URLError)
    }

    /// Shared between the test and URLSession's loading thread, behind a lock.
    struct State: Sendable {
        var reply: Reply = .http(status: 200, headers: [:], body: Data("{}".utf8))
        var captured: [Captured] = []
    }

    static let state = OSAllocatedUnfairLock(initialState: State())

    static func reset(_ reply: Reply) {
        state.withLock { $0 = State(reply: reply) }
    }

    static func lastCaptured() -> Captured? {
        state.withLock { $0.captured.last }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let captured = Captured(request: request, body: Self.readBody(request))
        let reply = Self.state.withLock { state in
            state.captured.append(captured)
            return state.reply
        }

        switch reply {
        case .http(let status, let headers, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func readBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

@Suite(.serialized) struct TransportTests {
    let profileId = "0f8b7a1c-2e44-4c6e-9b32-6f5d2a1e77c0"

    func makeTransport() -> HTTPTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let apti = Apti.Configuration(apiKey: "pub_test_0123").with(serverURL: URL(string: "https://example.test/v1")!)
        return HTTPTransport(configuration: apti, appVersion: "1.4.2", session: URLSession(configuration: configuration))
    }

    @Test func headersAndURL() async throws {
        StubURLProtocol.reset(.http(status: 200, headers: [:], body: Data("{}".utf8)))
        let body = Data(#"{"a":1}"#.utf8)
        let result = await makeTransport().send(TransportRequest(
            path: "profiles/\(profileId)", body: body, profileId: profileId, environment: .sandbox, idempotencyKey: "tx-1"
        ))
        #expect(result == .http(status: 200, body: Data("{}".utf8), retryAfter: nil))

        let captured = try #require(StubURLProtocol.lastCaptured())
        let request = captured.request
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://example.test/v1/profiles/\(profileId)")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Api-Key pub_test_0123")
        #expect(request.value(forHTTPHeaderField: "X-Apti-Profile-Id") == profileId)
        #expect(request.value(forHTTPHeaderField: "X-Apti-Sdk-Version") == "0.2.0")
        #expect(request.value(forHTTPHeaderField: "X-Apti-App-Version") == "1.4.2")
        #expect(request.value(forHTTPHeaderField: "X-Apti-Platform") == "ios")
        #expect(request.value(forHTTPHeaderField: "X-Apti-Environment") == "sandbox")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == "tx-1")
        #expect(captured.body == body)
    }

    @Test func noIdempotencyHeaderWhenNil() async throws {
        StubURLProtocol.reset(.http(status: 200, headers: [:], body: Data()))
        _ = await makeTransport().send(TransportRequest(
            path: "transactions", body: Data("{}".utf8), profileId: profileId, environment: .production, idempotencyKey: nil
        ))
        let request = try #require(StubURLProtocol.lastCaptured()).request
        #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == nil)
        #expect(request.value(forHTTPHeaderField: "X-Apti-Environment") == "production")
        #expect(request.url?.absoluteString == "https://example.test/v1/transactions")
    }

    @Test func returnsStatusBodyAndRetryAfter() async {
        let body = Data(#"{"error":{"code":"idempotency_conflict","message":"x"}}"#.utf8)
        StubURLProtocol.reset(.http(status: 409, headers: ["Retry-After": "1"], body: body))
        let result = await makeTransport().send(TransportRequest(
            path: "transactions", body: Data("{}".utf8), profileId: profileId, environment: .sandbox, idempotencyKey: "k"
        ))
        #expect(result == .http(status: 409, body: body, retryAfter: "1"))
    }

    @Test func networkErrorMapsToNetwork() async {
        StubURLProtocol.reset(.failure(URLError(.notConnectedToInternet)))
        let result = await makeTransport().send(TransportRequest(
            path: "transactions", body: Data("{}".utf8), profileId: profileId, environment: .sandbox, idempotencyKey: nil
        ))
        #expect(result == .network)
    }

    @Test func dispositionReadsErrorCode() {
        let notFound = TransportResult.http(
            status: 404, body: Data(#"{"error":{"code":"profile_not_found","message":"x"}}"#.utf8), retryAfter: nil
        )
        #expect(RetryPolicy.disposition(for: notFound) == .profileNotFound)
        #expect(RetryPolicy.disposition(for: .network) == .retry(after: nil))
        #expect(RetryPolicy.disposition(for: .http(status: 404, body: Data("oops".utf8), retryAfter: nil)) == .retryLater)
        #expect(RetryPolicy.disposition(for: .http(status: 403, body: Data("<html>".utf8), retryAfter: nil)) == .unauthorized)
    }

    /// Item 5: one session of our own per process — no cookies, no cache, 30 s.
    @Test func defaultSessionIsOwnAndCookieless() {
        let first = HTTPTransport(configuration: Apti.Configuration(apiKey: "k"), appVersion: "1")
        let second = HTTPTransport(configuration: Apti.Configuration(apiKey: "k"), appVersion: "1")
        #expect(first.session !== URLSession.shared)
        #expect(first.session === second.session)
        let configuration = first.session.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.timeoutIntervalForRequest == 30)
    }

    @Test func requestTimeoutIsThirtySeconds() async throws {
        StubURLProtocol.reset(.http(status: 200, headers: [:], body: Data("{}".utf8)))
        _ = await makeTransport().send(TransportRequest(
            path: "transactions", body: Data("{}".utf8), profileId: profileId, environment: .sandbox, idempotencyKey: nil
        ))
        let request = try #require(StubURLProtocol.lastCaptured()).request
        #expect(request.timeoutInterval == 30)
    }

    /// A 2xx that is not our JSON (a landing page after a redirect, a CDN page) is
    /// not a delivery.
    @Test func successNeedsAJSONObject() {
        #expect(RetryPolicy.disposition(for: .http(status: 200, body: Data("<html>Welcome</html>".utf8), retryAfter: nil)) == .retryLater)
        #expect(RetryPolicy.disposition(for: .http(status: 200, body: Data("[]".utf8), retryAfter: nil)) == .retryLater)
        #expect(RetryPolicy.disposition(for: .http(status: 200, body: Data(), retryAfter: nil)) == .retryLater)
        #expect(RetryPolicy.disposition(for: .http(status: 200, body: Data("{}".utf8), retryAfter: nil)) == .delivered)
    }

    /// A redirect is never followed: the POST would become a GET to someone else's page.
    @Test func sharedSessionRefusesRedirects() async throws {
        let delegate = try #require(HTTPTransport.sharedSession.delegate as? RedirectRefusal)
        let url = try #require(URL(string: "https://example.test/v1/transactions"))
        let task = URLSession(configuration: .ephemeral).dataTask(with: url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": "https://example.test/"]))
        let next = await delegate.urlSession(
            HTTPTransport.sharedSession, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: url)
        )
        #expect(next == nil)
    }
}
