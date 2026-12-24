import Foundation

/// What a placement shows, with everything needed to show it in hand.
struct LoadedPlacement: Sendable {
    enum Content: Sendable {
        case flow(FlowBundle, version: String?, fonts: [String: URL])
        case customPaywall(products: [String], remoteConfig: JSONValue?)
        case nothing(reason: String)
    }

    let key: String
    let content: Content
    let eventProperties: [String: Apti.AttributeValue]
    let source: DecisionSource
    /// From the app's request to the decision in hand; 0 for a stored one still fresh.
    let waitMilliseconds: Int
    /// The placement's own settings, whatever it shows.
    var remoteConfig: JSONValue?
}

/// What the loader needs of the engine: the profile's registration comes before any decision.
struct LoaderEnvironment: Sendable {
    let profileId: String
    let apiKey: String
    let environment: @Sendable () async -> WireEnvironment
    /// Returns once this launch's registration was answered; `false` when it will not be.
    let awaitRegistration: @Sendable () async -> Bool
    /// Registers again after `404 profile_not_found`.
    let registerAgain: @Sendable () async -> Bool
    /// The file built into the app, once the app named it.
    var fallbackURL: @Sendable () -> URL? = { nil }
    /// The app asked for flows no released SDK draws; they are shown in the sandbox only.
    var showsUnreleasedFlows = false
}

/// Decides what a placement shows and gets its files. The server decides; without its answer in
/// time come, in order, the last stored decision, the manifest on the device and the file built
/// into the app.
actor PlacementLoader {
    let transport: Transporting
    let cdn: CDNFetching
    let files: FlowFiles
    let context: LoaderEnvironment
    let now: @Sendable () -> Date
    let log: Log
    /// Between two tries of one request while its wait lasts.
    let retryPause: TimeInterval

    lazy var decisions: StoredDecisions = loadDecisions()
    var manifests: [WireEnvironment: ManifestState] = [:]
    var requests: [String: Task<PlacementDecision?, Never>] = [:]
    var downloads: [String: Task<URL?, Never>] = [:]
    var bundles: [String: FlowBundle] = [:]
    /// The file last read, with its content; `nil` content: it could not be read.
    var fallbackFile: (url: URL, content: FallbackFile?)?
    var manifestRefresh: Task<Void, Never>?
    /// When the CDN last answered for each environment's manifest.
    var manifestReadAt: [WireEnvironment: Date] = [:]
    /// The profile was replaced: nothing is stored any more.
    var isStopped = false

    init(
        transport: Transporting, cdn: CDNFetching, files: FlowFiles, context: LoaderEnvironment,
        now: @escaping @Sendable () -> Date, log: Log, retryPause: TimeInterval = 1
    ) {
        self.transport = transport
        self.cdn = cdn
        self.files = files
        self.context = context
        self.now = now
        self.log = log
        self.retryPause = retryPause
    }

    /// The launch: old files go, and the manifest is read again in the background.
    func start() {
        files.evict(olderThan: Self.fileLifetime, now: now())
        refreshManifest()
    }

    /// Returns once a manifest already on its way is here.
    func settleManifest() async {
        await manifestRefresh?.value
    }

    /// The profile of this SDK is another one now, and its decisions are its own.
    func stop() {
        isStopped = true
    }

    /// An answer about the profile: what it sees may have changed, so every stored decision is
    /// asked for again. It may still be shown when the server does not answer. A change of custom
    /// attributes no audience of the manifest reads changes no decision.
    func endFreshness(after change: AudienceChange = .everything) async {
        switch change {
        case .none:
            return
        case .custom(let keys):
            let environment = await context.environment()
            if let read = manifest(environment).customKeys, read.isDisjoint(with: keys) { return }
        case .everything:
            break
        }
        for key in decisions.entries.keys {
            decisions.entries[key]?.isFresh = false
        }
        saveDecisions()
    }

    /// `nil` when nothing can be shown: the server did not answer, and the device has nothing.
    func load(_ key: String, timeout: TimeInterval?) async -> LoadedPlacement? {
        let started = ContinuousClock.now
        let environment = await context.environment()
        let deadline = Deadline(from: started, after: timeout ?? manifest(environment).content?.fetchTimeout ?? FlowManifest.defaultFetchTimeout)
        let stored = decisions.entries[Self.id(key, environment)]

        func loaded(
            _ content: PlacementDecision.Content, _ properties: [String: Apti.AttributeValue],
            _ source: DecisionSource, waited: Int
        ) async -> LoadedPlacement? {
            guard let content = await ready(content, by: deadline) else { return nil }
            return LoadedPlacement(
                key: key, content: content, eventProperties: properties, source: source, waitMilliseconds: waited,
                remoteConfig: remoteConfig(of: content, at: key, environment)
            )
        }

        let unreleased = context.showsUnreleasedFlows && environment == .sandbox
        /// The published flow the server holds back only because its SDK is not released.
        func heldBack(_ decision: PlacementDecision, waited: Int) async -> LoadedPlacement? {
            guard unreleased, decision.content == .nothing(reason: "unsupported"),
                  let offline = self.manifest(environment).content?.decision(for: key, sdkVersion: Apti.sdkVersion, unreleased: true)
            else { return nil }
            return await loaded(offline.content, offline.eventProperties, .manifest, waited: waited)
        }

        if let stored, stored.isFresh(at: now()) {
            var placement = await heldBack(stored.decision, waited: 0)
            if placement == nil {
                placement = await loaded(stored.decision.content, stored.decision.eventProperties, .server, waited: 0)
            }
            if let placement {
                // The published state may have moved on; the next showing sees it.
                refreshManifest(ifReadBefore: now().addingTimeInterval(-Self.manifestReuse), environment)
                return placement
            }
        }

        prefetchOffline(key, environment, unreleased: unreleased)
        let answer = await deadline.value(of: request(key, environment)) ?? nil
        let waited = Self.milliseconds(since: started)
        if let answer {
            if let publication = answer.publicationId, publication != manifest(environment).content?.publicationId {
                await deadline.value(of: refreshManifest())
            }
            if let placement = await heldBack(answer, waited: waited) { return placement }
            if let placement = await loaded(answer.content, answer.eventProperties, .server, waited: waited) {
                return placement
            }
            log.warning("The files of the decided flow did not arrive in time")
        }

        // Without the server, a placement switched off on the device shows nothing, and so does any
        // placement of an app whose flows are switched off.
        let manifest = manifest(environment)
        if manifest.isMissing {
            return LoadedPlacement(key: key, content: .nothing(reason: "missing"), eventProperties: [:], source: .manifest, waitMilliseconds: waited)
        }
        if let placement = manifest.content?.placements[key], !placement.enabled {
            return LoadedPlacement(
                key: key, content: .nothing(reason: "disabled"), eventProperties: [:], source: .manifest,
                waitMilliseconds: waited, remoteConfig: placement.remoteConfig
            )
        }

        if let stored, stored.isKept(at: now()),
           let placement = await loaded(stored.decision.content, stored.decision.eventProperties, .stored, waited: waited) {
            return placement
        }
        if let offline = manifest.content?.decision(for: key, sdkVersion: Apti.sdkVersion, unreleased: unreleased),
           let placement = await loaded(offline.content, offline.eventProperties, .manifest, waited: waited) {
            return placement
        }
        if let offline = fallback()?.manifest.decision(for: key, sdkVersion: Apti.sdkVersion),
           let placement = await loaded(offline.content, offline.eventProperties, .fallbackFile, waited: waited) {
            return placement
        }
        return nil
    }

    /// Where a file of a flow is on the device, downloaded if need be. `nil` when it cannot be had.
    func file(_ hash: String, of bundle: FlowBundle) async -> URL? {
        await download(hash, of: bundle).value
    }

    /// Downloads a flow's images and videos in the background, so its screens open with them.
    func prefetchMedia(of bundle: FlowBundle) {
        let hashes = bundle.flow.assetHashes
        for hash in hashes.images.union(hashes.videos) {
            _ = download(hash, of: bundle)
        }
    }

    /// The access levels the App Store's products give, as last published; `nil` when not known.
    func appleAccess() async -> [String: String]? {
        let environment = await context.environment()
        return manifest(environment).content?.appleAccess ?? fallback()?.manifest.appleAccess
    }

    /// How long one wait of a loading flow lasts.
    func fetchTimeout() async -> TimeInterval {
        let environment = await context.environment()
        return manifest(environment).content?.fetchTimeout ?? FlowManifest.defaultFetchTimeout
    }
}

extension PlacementLoader {
    struct ManifestState {
        var content: FlowManifest?
        /// The CDN said there is none: the app's flows are switched off.
        var isMissing = false
        /// The custom attributes its audiences read; `nil` when not known.
        var customKeys: Set<String>?
    }

    struct StoredDecision: Codable {
        let decision: PlacementDecision
        let receivedAt: Date
        var isFresh: Bool

        func isFresh(at now: Date) -> Bool {
            isFresh && age(at: now).map { $0 < decision.freshSeconds } ?? false
        }

        func isKept(at now: Date) -> Bool {
            age(at: now).map { $0 < decision.keepSeconds } ?? false
        }

        /// `nil` when the clock was set back past the answer.
        func age(at now: Date) -> TimeInterval? {
            let age = now.timeIntervalSince(receivedAt)
            return age >= 0 ? age : nil
        }
    }

    struct StoredDecisions: Codable {
        let owner: StateOwner
        var entries: [String: StoredDecision]
    }
}

private extension PlacementLoader {
    static let fileLifetime: TimeInterval = 60 * 86_400
    /// A fresh decision reads the manifest again when it was read longer ago than this.
    static let manifestReuse: TimeInterval = 300
    static let decisionsFile = "decisions.json"

    static func id(_ key: String, _ environment: WireEnvironment) -> String {
        "\(environment.rawValue)/\(key)"
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let waited = start.duration(to: .now).components
        return Int(waited.seconds) * 1_000 + Int(waited.attoseconds / 1_000_000_000_000_000)
    }

    /// Decisions of another profile or key are not this one's.
    func loadDecisions() -> StoredDecisions {
        let owner = StateOwner(profileId: context.profileId, apiKey: context.apiKey)
        if let stored: StoredDecisions = files.read(Self.decisionsFile), stored.owner == owner { return stored }
        return StoredDecisions(owner: owner, entries: [:])
    }

    func saveDecisions() {
        guard !isStopped else { return }
        files.write(decisions, Self.decisionsFile)
    }

    /// One request per placement at a time. It goes on after the wait that started it is over: a
    /// late answer is stored for the next showing.
    func request(_ key: String, _ environment: WireEnvironment) -> Task<PlacementDecision?, Never> {
        let id = Self.id(key, environment)
        if let running = requests[id] { return running }
        let task = Task { [context] () -> PlacementDecision? in
            guard await context.awaitRegistration() else { return self.finish(id, with: nil) }
            return self.finish(id, with: await self.ask(key, environment))
        }
        requests[id] = task
        return task
    }

    func finish(_ id: String, with decision: PlacementDecision?) -> PlacementDecision? {
        requests[id] = nil
        guard let decision else { return nil }
        decisions.entries[id] = StoredDecision(decision: decision, receivedAt: now(), isFresh: true)
        saveDecisions()
        return decision
    }

    func ask(_ key: String, _ environment: WireEnvironment) async -> PlacementDecision? {
        let request = TransportRequest.get("placements/\(key)", profileId: context.profileId, environment: environment)
        var hasRegisteredAgain = false
        for attempt in 1...Self.maxAttempts {
            switch await transport.send(request) {
            case .http(status: 200, let body, _, _):
                guard let decision = try? JSONDecoder().decode(PlacementDecision.self, from: body) else {
                    log.warning("The decision about a placement could not be read")
                    return nil
                }
                return decision
            case .http(status: 404, let body, _, _) where Self.isUnknownProfile(body) && !hasRegisteredAgain:
                hasRegisteredAgain = true
                guard await context.registerAgain() else { return nil }
            case .http(let status, _, _, _):
                log.warning("No decision about a placement (HTTP \(status))")
                return nil
            case .network:
                guard attempt < Self.maxAttempts else { return nil }
                try? await Task.sleep(nanoseconds: UInt64(retryPause * 1_000_000_000))
            }
        }
        return nil
    }

    static let maxAttempts = 4

    static func isUnknownProfile(_ body: Data) -> Bool {
        ErrorEnvelope.namesUnknownProfile(body)
    }

    /// The decision carries the remote config of an app-drawn paywall only. For a flow, and for a
    /// placement with nothing to show, it is read from what was published last.
    func remoteConfig(of content: LoadedPlacement.Content, at key: String, _ environment: WireEnvironment) -> JSONValue? {
        if case .customPaywall(_, let remoteConfig) = content { return remoteConfig }
        return (manifest(environment).content ?? fallback()?.manifest)?.placements[key]?.remoteConfig
    }

    // MARK: The manifest and the fallback file

    static func manifestFile(_ environment: WireEnvironment) -> String {
        "manifest.\(environment.rawValue).json"
    }

    func manifest(_ environment: WireEnvironment) -> ManifestState {
        if let known = manifests[environment] { return known }
        var state = ManifestState()
        let name = Self.manifestFile(environment)
        if let mark: MissingManifest = files.read(name), mark.isMissing {
            state.isMissing = true
        } else {
            state.content = files.read(name)
            state.customKeys = state.content == nil ? nil : files.read(name, as: JSONValue.self).flatMap(Self.customKeys)
        }
        manifests[environment] = state
        return state
    }

    /// The custom attributes the audiences in `json` read; `nil` when one cannot be told.
    static func customKeys(in json: JSONValue) -> Set<String>? {
        var keys: Set<String> = []
        var isReadable = true
        func walk(_ value: JSONValue) {
            switch value {
            case .object(let object):
                if object["attr"] == .string("custom") {
                    if case .string(let key)? = object["key"] { keys.insert(key) } else { isReadable = false }
                }
                object.values.forEach(walk)
            case .array(let items):
                items.forEach(walk)
            default:
                break
            }
        }
        walk(json)
        return isReadable ? keys : nil
    }

    /// Written in the manifest's place when the CDN has none.
    struct MissingManifest: Codable {
        let isMissing: Bool
    }

    /// Reads the manifest again unless the CDN answered for it since `date`.
    func refreshManifest(ifReadBefore date: Date, _ environment: WireEnvironment) {
        if let readAt = manifestReadAt[environment], readAt >= date, readAt <= now() { return }
        refreshManifest()
    }

    @discardableResult
    func refreshManifest() -> Task<Void, Never> {
        if let manifestRefresh { return manifestRefresh }
        let task = Task {
            await self.fetchManifest()
        }
        manifestRefresh = task
        return task
    }

    func fetchManifest() async {
        defer { manifestRefresh = nil }
        let environment = await context.environment()
        guard let path = HTTPCDN.manifestPath(apiKey: context.apiKey, environment: environment) else { return }
        switch await cdn.fetch(path) {
        case .file(let data):
            guard let manifest = try? JSONDecoder().decode(FlowManifest.self, from: data) else {
                log.warning("The flows' manifest could not be read")
                return
            }
            files.write(data, named: Self.manifestFile(environment))
            let keys = (try? JSONDecoder().decode(JSONValue.self, from: data)).flatMap(Self.customKeys)
            manifests[environment] = ManifestState(content: manifest, customKeys: keys)
            manifestReadAt[environment] = now()
            log.debug(LogLine.manifestRead(manifest, environment))
        case .missing:
            files.write(MissingManifest(isMissing: true), Self.manifestFile(environment))
            manifests[environment] = ManifestState(isMissing: true)
            manifestReadAt[environment] = now()
            log.info(LogLine.noManifest(environment))
        case .failed:
            log.debug("The flows' manifest could not be fetched; the one on the device is used")
        }
    }

    func fallback() -> FallbackFile? {
        guard let url = context.fallbackURL() else { return nil }
        if let fallbackFile, fallbackFile.url == url { return fallbackFile.content }
        let content = try? JSONDecoder().decode(FallbackFile.self, from: Data(contentsOf: url))
        if content == nil { log.error("The fallback file could not be read") }
        fallbackFile = (url, content)
        return content
    }

    // MARK: Files

    /// The content with its bundle and its fonts, or `nil` when they are not here in time. A font
    /// that does not arrive is drawn in the system font.
    func ready(_ content: PlacementDecision.Content, by deadline: Deadline) async -> LoadedPlacement.Content? {
        switch content {
        case .nothing(let reason):
            return .nothing(reason: reason)
        case .customPaywall(let products, let remoteConfig):
            return .customPaywall(products: products, remoteConfig: remoteConfig)
        case .flow(let hash, let version):
            guard let bundle = await bundle(hash, by: deadline) else { return nil }
            var fonts: [String: URL] = [:]
            var arriving: [String: Task<URL?, Never>] = [:]
            for hash in bundle.flow.assetHashes.fonts {
                if let url = existing(hash, of: bundle) { fonts[hash] = url } else { arriving[hash] = download(hash, of: bundle) }
            }
            for (hash, task) in arriving {
                fonts[hash] = await deadline.value(of: task) ?? nil
            }
            prefetchMedia(of: bundle)
            return .flow(bundle, version: version, fonts: fonts)
        }
    }

    func bundle(_ hash: String, by deadline: Deadline) async -> FlowBundle? {
        if let known = bundles[hash] { return known }
        var url = files.existing(.bundle, hash: hash)
        if url == nil, let packed = fallback()?.bundles[hash] {
            bundles[hash] = packed
            return packed
        }
        if url == nil {
            url = await deadline.value(of: download(.bundle, hash: hash, path: "b/\(hash).json", pathExtension: "")) ?? nil
        }
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        files.touch(url, now: now())
        guard let bundle = try? JSONDecoder().decode(FlowBundle.self, from: data) else {
            log.error("A published flow could not be read; this SDK may be too old for it")
            return nil
        }
        bundles[hash] = bundle
        return bundle
    }

    /// Downloads, once the manifest on its way is here, the bundle of the flow it gives the
    /// placement: what is shown when the server's answer does not come in time.
    func prefetchOffline(_ key: String, _ environment: WireEnvironment, unreleased: Bool) {
        Task {
            await self.settleManifest()
            guard case .flow(let hash, _)? = self.manifest(environment).content?
                    .decision(for: key, sdkVersion: Apti.sdkVersion, unreleased: unreleased)?.content,
                  self.bundles[hash] == nil, self.files.existing(.bundle, hash: hash) == nil,
                  self.fallback()?.bundles[hash] == nil
            else { return }
            _ = self.download(.bundle, hash: hash, path: "b/\(hash).json", pathExtension: "")
        }
    }

    /// The file, when the device or the fallback file has it.
    func existing(_ hash: String, of bundle: FlowBundle) -> URL? {
        let pathExtension = Self.pathExtension(of: bundle.assets[hash])
        if let url = files.existing(.asset, hash: hash, pathExtension: pathExtension) {
            files.touch(url, now: now())
            return url
        }
        guard let packed = fallback()?.assets[hash], let data = Data(base64Encoded: packed.base64) else { return nil }
        return files.keep(data, .asset, hash: hash, pathExtension: pathExtension)
    }

    func download(_ hash: String, of bundle: FlowBundle) -> Task<URL?, Never> {
        if let url = existing(hash, of: bundle) { return Task { url } }
        guard let asset = bundle.assets[hash], let path = asset.path else { return Task { nil } }
        return download(.asset, hash: hash, path: path, pathExtension: Self.pathExtension(of: asset))
    }

    /// AVFoundation tells a video's format by the extension.
    static func pathExtension(of asset: FlowBundle.Asset?) -> String {
        asset?.path.map { ($0 as NSString).pathExtension } ?? ""
    }

    /// One download per file at a time; it goes on after the wait that started it is over.
    func download(_ kind: FlowFiles.Kind, hash: String, path: String, pathExtension: String) -> Task<URL?, Never> {
        if let running = downloads[hash] { return running }
        let task = Task { () -> URL? in
            for attempt in 1...Self.maxAttempts {
                switch await self.cdn.fetch(path) {
                case .file(let data):
                    let url = self.files.keep(data, kind, hash: hash, pathExtension: pathExtension)
                    if url == nil { self.log.error("A published file does not match its hash; it is not used") }
                    self.downloads[hash] = nil
                    return url
                case .missing:
                    self.downloads[hash] = nil
                    return nil
                case .failed:
                    if attempt < Self.maxAttempts {
                        try? await Task.sleep(nanoseconds: UInt64(self.retryPause * 1_000_000_000))
                    }
                }
            }
            self.downloads[hash] = nil
            return nil
        }
        downloads[hash] = task
        return task
    }
}
