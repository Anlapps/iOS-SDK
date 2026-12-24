import Foundation
import os
@testable import Apti

/// Records requests and answers them from a script; 200 `{}` once the script runs out.
actor FakeTransport: Transporting {
    var requests: [TransportRequest] = []
    var script: [TransportResult] = []
    var onFirstSend: (@Sendable (TransportRequest) async -> Void)?

    init(script: [TransportResult] = []) {
        self.script = script
    }

    func send(_ request: TransportRequest) async -> TransportResult {
        requests.append(request)
        if let hook = onFirstSend {
            onFirstSend = nil
            await hook(request)
        }
        return script.isEmpty ? .http(status: 200, body: Data("{}".utf8), retryAfter: nil) : script.removeFirst()
    }

    func setScript(_ results: [TransportResult]) {
        script = results
    }

    func setOnFirstSend(_ hook: @escaping @Sendable (TransportRequest) async -> Void) {
        onFirstSend = hook
    }

    func paths() -> [String] {
        requests.map(\.path)
    }
}

final class MemoryStateStore: StateStoring, Sendable {
    struct Contents: Sendable {
        var state: PersistedState
        var loads = 0
    }

    let contents: OSAllocatedUnfairLock<Contents>

    init(_ state: PersistedState = .empty) {
        contents = OSAllocatedUnfairLock(initialState: Contents(state: state))
    }

    var loadCount: Int {
        contents.withLock { $0.loads }
    }

    func load() -> PersistedState {
        contents.withLock { contents in
            contents.loads += 1
            return contents.state
        }
    }

    func save(_ state: PersistedState) {
        contents.withLock { $0.state = state }
    }
}

final class FakeHistory: PurchaseHistorySource, Sendable {
    let items: OSAllocatedUnfairLock<[ReportItem]>
    /// How long StoreKit takes to answer.
    let delay = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)

    init(_ items: [ReportItem] = []) {
        self.items = OSAllocatedUnfairLock(initialState: items)
    }

    func latestPerChain() async -> [ReportItem] {
        let delay = delay.withLock { $0 }
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        return items.withLock { $0 }
    }

    func setItems(_ newItems: [ReportItem]) {
        items.withLock { $0 = newItems }
    }
}

struct FixedDeviceFacts: DeviceFactsProviding {
    /// How long the device takes to answer.
    var delay: TimeInterval = 0

    func collect() async -> DeviceFacts {
        await pause(delay)
        return DeviceFacts(
            appVersion: "1.4.2", build: "142", osVersion: "18.6", deviceModel: "iPhone16,1",
            locale: "en_US", timezone: "Europe/Moscow", idfv: "IDFV-1", storeCountry: "USA"
        )
    }
}

struct FixedInstallFacts: InstallFactsProviding {
    var environment: WireEnvironment = .sandbox
    /// 2026-01-01T00:00:00Z
    var originalPurchaseDate: Date? = Date(timeIntervalSince1970: 1_767_225_600)
    /// How long StoreKit takes to answer.
    var delay: TimeInterval = 0

    func collect() async -> InstallFacts {
        await pause(delay)
        return InstallFacts(environment: environment, originalPurchaseDate: originalPurchaseDate)
    }
}

/// A real wait: what it stands for takes time on a phone.
func pause(_ seconds: TimeInterval) async {
    guard seconds > 0 else { return }
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

final class FakeAdServices: AdServicesTokenProviding, Sendable {
    let value: String?
    let delay: TimeInterval
    let callCount = OSAllocatedUnfairLock(initialState: 0)

    init(token: String? = "asa-1", delay: TimeInterval = 0) {
        self.value = token
        self.delay = delay
    }

    var calls: Int {
        callCount.withLock { $0 }
    }

    func token() async -> String? {
        callCount.withLock { $0 += 1 }
        await pause(delay)
        return value
    }
}

/// Answers Apple Ads lookups from a script; `.unavailable` once the script runs out.
actor FakeAppleAds: AppleAdsAttributionFetching {
    var answers: [AppleAdsAnswer]
    /// The token of every lookup, in order.
    var tokens: [String] = []

    init(_ answers: [AppleAdsAnswer] = []) {
        self.answers = answers
    }

    func attribution(for token: String) async -> AppleAdsAnswer {
        tokens.append(token)
        return answers.isEmpty ? .unavailable : answers.removeFirst()
    }
}

/// A clock that moves only when the engine sleeps, and remembers every pause.
final class TestClock: Sendable {
    struct Reading: Sendable {
        var current: Date
        var pauses: [TimeInterval] = []
    }

    let reading: OSAllocatedUnfairLock<Reading>

    init(_ start: Date = testNow) {
        reading = OSAllocatedUnfairLock(initialState: Reading(current: start))
    }

    var now: Date {
        reading.withLock { $0.current }
    }

    var sleeps: [TimeInterval] {
        reading.withLock { $0.pauses }
    }

    func advance(_ seconds: TimeInterval) {
        reading.withLock { reading in
            reading.pauses.append(seconds)
            reading.current = reading.current.addingTimeInterval(seconds)
        }
    }
}

let testProfileId = "0f8b7a1c-2e44-4c6e-9b32-6f5d2a1e77c0"
let testNow = Date(timeIntervalSince1970: 1_800_000_000)

func makeEngine(
    configuration: Apti.Configuration = Apti.Configuration(apiKey: "pub_t_0"),
    store: MemoryStateStore = MemoryStateStore(),
    transport: FakeTransport = FakeTransport(),
    history: FakeHistory = FakeHistory(),
    adServices: FakeAdServices = FakeAdServices(),
    install: FixedInstallFacts = FixedInstallFacts(),
    device: FixedDeviceFacts = FixedDeviceFacts(),
    installFactsWait: TimeInterval = 1,
    tokenWait: TimeInterval = 0.5,
    fallbackEnvironment: WireEnvironment = .sandbox,
    now: Date = testNow,
    clock: TestClock? = nil,
    random: Double = 1,
    retryInterval: TimeInterval? = nil,
    appleAds: FakeAppleAds = FakeAppleAds(),
    log: Log = Log(level: .none)
) -> Engine {
    Engine(
        configuration: configuration,
        identity: ProfileIdentity(profileId: testProfileId, firstSeen: Date(timeIntervalSince1970: 1_700_000_000)),
        dependencies: EngineDependencies(
            transport: transport,
            store: store,
            history: history,
            device: device,
            install: install,
            adServices: adServices,
            appleAds: appleAds,
            sleep: { seconds in clock?.advance(seconds) },
            now: { clock?.now ?? now },
            makeUUID: { UUID() },
            random: { random },
            registrationDebounce: 0,
            retryInterval: retryInterval,
            log: log,
            installFactsWait: installFactsWait,
            tokenWait: tokenWait,
            fallbackEnvironment: { fallbackEnvironment }
        )
    )
}

/// The JSON object a request carried.
func json(_ request: TransportRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
}

func http(_ status: Int, code: String? = nil, retryAfter: String? = nil, body: String? = nil) -> TransportResult {
    let text = body ?? code.map { #"{"error":{"code":"\#($0)","message":"x"}}"# } ?? "{}"
    return .http(status: status, body: Data(text.utf8), retryAfter: retryAfter)
}

struct MissingRequest: Error {}

/// Keeps what the SDK writes to its log.
final class LogRecorder: Sendable {
    struct Line: Sendable, Equatable {
        let level: Apti.LogLevel
        let text: String
    }

    let recorded = OSAllocatedUnfairLock<[Line]>(initialState: [])

    var lines: [Line] {
        recorded.withLock { $0 }
    }

    /// A log at `level` that writes here.
    func log(_ level: Apti.LogLevel = .debug) -> Log {
        Log(level: level) { [recorded] level, text in
            recorded.withLock { $0.append(Line(level: level, text: text)) }
        }
    }

    /// The lines at `level` that contain `text`.
    func lines(_ level: Apti.LogLevel, containing text: String) -> [String] {
        lines.filter { $0.level == level && $0.text.contains(text) }.map(\.text)
    }
}

/// The JSON body of the transport's last request.
func lastBody(_ transport: FakeTransport) async throws -> [String: Any] {
    guard let request = await transport.requests.last else { throw MissingRequest() }
    return json(request)
}

/// The JSON body of the transport's first request.
func firstBody(_ transport: FakeTransport) async throws -> [String: Any] {
    guard let request = await transport.requests.first else { throw MissingRequest() }
    return json(request)
}
