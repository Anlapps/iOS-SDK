import Foundation

/// What the CDN answered.
enum CDNAnswer: Sendable, Equatable {
    case file(Data)
    /// `404`: there is no such file.
    case missing
    /// No answer, or one that says nothing.
    case failed
}

/// The published files: the manifests, the bundles and what they draw with. No key, no profile.
protocol CDNFetching: Sendable {
    func fetch(_ path: String) async -> CDNAnswer
}

struct HTTPCDN: CDNFetching {
    let base: URL
    let session: URLSession

    init(base: URL, session: URLSession = HTTPCDN.sharedSession) {
        self.base = base
        self.session = session
    }

    func fetch(_ path: String) async -> CDNAnswer {
        guard let (data, response) = try? await session.data(from: base.appendingPathComponent(path)),
              let http = response as? HTTPURLResponse
        else { return .failed }
        switch http.statusCode {
        case 200:
            return .file(data)
        case 404:
            return .missing
        default:
            return .failed
        }
    }
}

extension HTTPCDN {
    /// As the API's session: no cookies, no cache of its own. A video may take minutes.
    static let sharedSession: URLSession = {
        let configuration = HTTPTransport.makeSessionConfiguration()
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration, delegate: RedirectRefusal(), delegateQueue: nil)
    }()

    /// The path of an app's manifest. Its id is the middle part of the publishable key.
    static func manifestPath(apiKey: String, environment: WireEnvironment) -> String? {
        let parts = apiKey.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts.first == "pub" else { return nil }
        let id = parts.dropFirst().dropLast().joined(separator: "_")
        guard !id.isEmpty else { return nil }
        return "m/\(id)/\(environment == .sandbox ? "v1.sandbox.json" : "v1.json")"
    }
}
