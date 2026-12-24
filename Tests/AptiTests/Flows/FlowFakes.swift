import Foundation
import os
@testable import Apti

/// A CDN of files by path. A path without a file is `404`, unless the CDN is down.
actor FakeCDN: CDNFetching {
    var files: [String: Data]
    var isDown = false
    var delay: TimeInterval = 0
    var fetched: [String] = []

    init(_ files: [String: Data] = [:]) {
        self.files = files
    }

    func fetch(_ path: String) async -> CDNAnswer {
        fetched.append(path)
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        if isDown { return .failed }
        return files[path].map(CDNAnswer.file) ?? .missing
    }

    func set(_ data: Data?, at path: String) { files[path] = data }
    func setDown(_ value: Bool) { isDown = value }
    func setDelay(_ value: TimeInterval) { delay = value }
}

/// Answers by path, and repeats the last answer of a path's script.
actor RoutedTransport: Transporting {
    var routes: [String: [TransportResult]]
    var requests: [TransportRequest] = []
    var delay: TimeInterval = 0
    var hooks: [String: @Sendable () async -> Void] = [:]

    init(_ routes: [String: [TransportResult]] = [:]) {
        self.routes = routes
    }

    func send(_ request: TransportRequest) async -> TransportResult {
        requests.append(request)
        await hooks[request.path]?()
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        guard var script = routes[request.path], let answer = script.first else { return .network }
        if script.count > 1 {
            script.removeFirst()
            routes[request.path] = script
        }
        return answer
    }

    func route(_ path: String, _ results: [TransportResult]) { routes[path] = results }
    func setDelay(_ value: TimeInterval) { delay = value }
    /// Runs before each answer at `path`.
    func onSend(_ path: String, _ hook: @escaping @Sendable () async -> Void) { hooks[path] = hook }
    func count(_ path: String) -> Int { requests.filter { $0.path == path }.count }
}

/// Small published things for the loader's tests.
enum Published {
    static let publication = "0b0f6f1e-6d0c-4f0e-9a51-2f0c1d7a9c11"
    static let version = "5d0a4c0e-2f6b-4d0a-8a43-0e5b6c1d2a90"

    /// A bundle with one screen that says `title`.
    static func bundle(title: String, fontHash: String? = nil) -> Data {
        var styles: [String: Any] = ["colors": [], "text": []]
        var assets: [String: Any] = [:]
        if let fontHash {
            styles["fonts"] = [["id": "brand", "source": "apti", "asset": fontHash, "family": "Brand", "weight": 700]]
            assets[fontHash] = ["kind": "font", "contentType": "font/ttf", "path": "a/\(fontHash).ttf"]
        }
        let flow: [String: Any] = [
            "schemaVersion": 2, "start": "s1", "locales": ["default": "en", "list": ["en"]],
            "translations": ["t": ["en": title]], "variables": [:], "groups": [], "icons": [:], "styles": styles,
            "screens": [[
                "id": "s1", "layout": ["direction": "vertical", "gap": 0, "alignH": "start", "alignV": "start"],
                "children": [[
                    "id": "e1", "type": "text", "width": "fill", "height": "hug", "content": ["text": "t"],
                    "font": ["size": 17, "weight": 400]
                ]]
            ]]
        ]
        return json(["schemaVersion": 2, "flow": flow, "assets": assets])
    }

    static func manifest(
        _ placements: [String: Any], publication: String = publication, fetchTimeoutMs: Int = 3_000,
        productAccess: [String: String]? = nil
    ) -> [String: Any] {
        var manifest: [String: Any] = [
            "schemaVersion": 1, "manifestId": "t", "environment": "sandbox", "publicationId": publication,
            "publishedAt": "2026-12-01T00:00:00Z", "fetchTimeoutMs": fetchTimeoutMs, "theme": [:], "assets": [:],
            "placements": placements
        ]
        manifest["productAccess"] = productAccess.map { ["apple": $0] }
        return manifest
    }

    static func flowPlacement(_ flows: [[String: Any]], enabled: Bool = true, audience: Any = NSNull()) -> [String: Any] {
        [
            "type": "flow", "enabled": enabled, "salt": "s",
            "rules": flows.enumerated().map { index, flow in
                ["id": "r\(index)", "audience": audience, "variants": [["id": "v0", "weight": 10_000, "flow": flow]]] as [String: Any]
            }
        ]
    }

    static func flowReference(_ bundle: Data, minSdk: String = "0.3.0", fallback: [String: Any]? = nil) -> [String: Any] {
        var reference: [String: Any] = [
            "bundle": FlowFiles.sha256(bundle), "minSdk": minSdk, "components": ["text"], "flowVersionId": version
        ]
        reference["fallback"] = fallback
        return reference
    }

    static func flowDecision(
        _ bundle: Data, placement: String = "main", publication: String = publication, fresh: Int = 300
    ) -> TransportResult {
        answer([
            "placement": placement, "kind": "flow", "publication_id": publication,
            "flow": ["bundle": FlowFiles.sha256(bundle), "flow_version": version],
            "event_properties": ["publication_id": publication, "rule_index": 0, "rule_id": "r0"],
            "fresh_seconds": fresh, "keep_seconds": 2_592_000
        ])
    }

    static func noneDecision(_ reason: String) -> TransportResult {
        answer([
            "placement": "main", "kind": "none", "reason": reason, "event_properties": [:],
            "fresh_seconds": 300, "keep_seconds": 2_592_000
        ])
    }

    static func answer(_ body: [String: Any], status: Int = 200) -> TransportResult {
        .http(status: status, body: json(body), retryAfter: nil)
    }

    static func json(_ value: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: .sortedKeys)) ?? Data()
    }
}

/// A folder of its own for each test, removed with it.
final class TemporaryFolder: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("apti-\(UUID().uuidString)", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

/// The loader with everything around it replaced.
struct LoaderBench {
    let folder: TemporaryFolder
    let transport: RoutedTransport
    let cdn: FakeCDN
    let clock: TestClock
    let registered: OSAllocatedUnfairLock<Int>

    init(
        folder: TemporaryFolder = TemporaryFolder(), transport: RoutedTransport = RoutedTransport(),
        cdn: FakeCDN = FakeCDN(), clock: TestClock = TestClock()
    ) {
        self.folder = folder
        self.transport = transport
        self.cdn = cdn
        self.clock = clock
        registered = OSAllocatedUnfairLock(initialState: 0)
    }

    var files: FlowFiles { FlowFiles(directory: folder.url) }

    func loader(
        profileId: String = testProfileId, canRegister: Bool = true, fallback: URL? = nil,
        environment: WireEnvironment = .sandbox, unreleased: Bool = false, log: Log = Log(level: .none)
    ) -> PlacementLoader {
        PlacementLoader(
            transport: transport, cdn: cdn, files: files,
            context: LoaderEnvironment(
                profileId: profileId, apiKey: "pub_t_0", environment: { environment },
                awaitRegistration: { canRegister },
                registerAgain: { [registered] in
                    registered.withLock { $0 += 1 }
                    return true
                },
                fallbackURL: { fallback },
                showsUnreleasedFlows: unreleased
            ),
            now: { [clock] in clock.now }, log: log, retryPause: 0.02
        )
    }

    func publish(_ manifest: [String: Any], bundles: [Data] = []) async {
        await cdn.set(Published.json(manifest), at: "m/t/v1.sandbox.json")
        for bundle in bundles {
            await cdn.set(bundle, at: "b/\(FlowFiles.sha256(bundle)).json")
        }
    }
}

extension LoadedPlacement {
    /// The first text of the start screen: tells one published flow from another.
    var title: String? {
        guard case .flow(let bundle, _, _) = content else { return nil }
        return bundle.flow.translation("t", locale: "en")
    }

    var noneReason: String? {
        guard case .nothing(let reason) = content else { return nil }
        return reason
    }
}
