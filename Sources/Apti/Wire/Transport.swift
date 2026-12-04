import Foundation

/// One `POST` to the `/v1` API.
struct TransportRequest: Sendable, Equatable {
    /// Relative to the configured server URL: `profiles/<id>` or `transactions`.
    let path: String
    let body: Data
    let profileId: String
    let environment: WireEnvironment
    let idempotencyKey: String?
}

/// What came back: an HTTP answer, or no answer at all.
enum TransportResult: Sendable, Equatable {
    case http(status: Int, body: Data, retryAfter: String?)
    case network

    /// The HTTP status, if there was an answer.
    var status: Int? {
        guard case .http(let status, _, _) = self else { return nil }
        return status
    }
}

protocol Transporting: Sendable {
    func send(_ request: TransportRequest) async -> TransportResult
}

/// HTTP to the apti server: the wire headers and nothing else. Retries live in `Engine`.
struct HTTPTransport: Transporting {
    let configuration: Apti.Configuration
    let appVersion: String
    let session: URLSession

    init(configuration: Apti.Configuration, appVersion: String, session: URLSession = HTTPTransport.sharedSession) {
        self.configuration = configuration
        self.appVersion = appVersion
        self.session = session
    }

    func send(_ request: TransportRequest) async -> TransportResult {
        let urlRequest = makeURLRequest(request)
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else { return .network }
            return .http(status: http.statusCode, body: data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        } catch {
            return .network
        }
    }
}

/// Refuses every redirect. Followed, a redirect turns the POST into a GET to
/// someone else's page, whose `200` would count as a delivery.
final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

extension HTTPTransport {
    /// The SDK's own session, one per process: ephemeral, no cookies (a CDN's cookies
    /// stay out of the app's store), no cache, 30 s per request — as Adapty's.
    static let sharedSession = URLSession(
        configuration: makeSessionConfiguration(),
        delegate: RedirectRefusal(),
        delegateQueue: nil
    )

    static func makeSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        return configuration
    }
}

extension RetryPolicy {
    /// The disposition of a transport result; the error code comes from the
    /// `{"error": {"code"}}` body. A `2xx` counts only with a JSON object, as our
    /// server answers: a landing or CDN page is not a delivery.
    static func disposition(for result: TransportResult) -> Disposition {
        switch result {
        case .network:
            return .retry(after: nil)
        case .http(let status, let body, _) where (200...299).contains(status) && !isJSONObject(body):
            return .retryLater
        case .http(let status, let body, let retryAfter):
            let code = (try? JSONDecoder().decode(ErrorEnvelope.self, from: body))?.error.code
            return disposition(status: status, errorCode: code, retryAfter: retryAfter)
        }
    }
}

private extension RetryPolicy {
    static func isJSONObject(_ body: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: body)) is [String: Any]
    }
}

private extension HTTPTransport {
    static let timeout: TimeInterval = 30

    func makeURLRequest(_ request: TransportRequest) -> URLRequest {
        var urlRequest = URLRequest(url: configuration.serverURL.appendingPathComponent(request.path))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = Self.timeout
        urlRequest.httpBody = request.body
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Api-Key \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue(request.profileId, forHTTPHeaderField: "X-Apti-Profile-Id")
        urlRequest.setValue(Apti.sdkVersion, forHTTPHeaderField: "X-Apti-Sdk-Version")
        urlRequest.setValue(appVersion, forHTTPHeaderField: "X-Apti-App-Version")
        urlRequest.setValue("ios", forHTTPHeaderField: "X-Apti-Platform")
        urlRequest.setValue(request.environment.rawValue, forHTTPHeaderField: "X-Apti-Environment")
        if let key = request.idempotencyKey {
            urlRequest.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        }
        return urlRequest
    }
}
