import Foundation

/// Sends the events of flows and paywalls to `POST /v1/events`: in order, in batches, from a queue
/// on disk that outlives the process and waits for the network.
actor EventQueue {
    struct Settings: Sendable {
        /// Events that come together go together.
        var gatherTime: TimeInterval = 1
        /// After a failure, as the reports' own queue.
        var retryInterval: TimeInterval = RetryPolicy.retryInterval
    }

    let transport: Transporting
    let journal: EventJournal
    let origin: @Sendable () async -> QueuedEvent.Origin
    /// The server does not know the profile of a batch: registers it again when it is the device's
    /// profile still (`true` once it is registered); `nil` when the device has left it.
    let registerAgain: @Sendable (_ profileId: String) async -> Bool?
    let now: @Sendable () -> Date
    let log: Log
    let settings: Settings
    /// Feeds events one after another, so their order is the order of the calls.
    nonisolated let inbox: AsyncStream<SDKEvent>.Continuation
    lazy var queue: [QueuedEvent] = journal.load()
    var scheduled: Task<Void, Never>?
    var isSending = false
    /// Refused access: nothing more is sent until the next launch.
    var isStopped = false

    init(
        transport: Transporting, journal: EventJournal, origin: @escaping @Sendable () async -> QueuedEvent.Origin,
        registerAgain: @escaping @Sendable (_ profileId: String) async -> Bool? = { _ in false },
        now: @escaping @Sendable () -> Date, log: Log, settings: Settings = Settings()
    ) {
        self.transport = transport
        self.journal = journal
        self.origin = origin
        self.registerAgain = registerAgain
        self.now = now
        self.log = log
        self.settings = settings
        let (stream, continuation) = AsyncStream.makeStream(of: SDKEvent.self)
        inbox = continuation
        Task { [weak self] in
            for await event in stream {
                await self?.add(event)
            }
        }
    }

    nonisolated func send(_ event: SDKEvent) {
        inbox.yield(event)
    }

    /// The launch and every return to the app.
    func flush() {
        schedule(after: 0)
    }

    var pendingCount: Int { queue.count }
}

extension EventQueue {
    static let maxBatch = 100
    static let maxBatchBytes = 200_000
    static let maxQueued = 5_000
    static let maxAge: TimeInterval = 30 * 86_400
}

private extension EventQueue {
    enum Outcome {
        case sent
        case split
        case waitFor(TimeInterval)
        case stop
    }

    func add(_ event: SDKEvent) async {
        let queued = QueuedEvent(event: event, origin: await origin())
        queue.append(queued)
        if queue.count > Self.maxQueued {
            queue.removeFirst(queue.count - Self.maxQueued)
            journal.replace(with: queue)
        } else {
            journal.append(queued)
        }
        schedule(after: settings.gatherTime)
    }

    /// One pass at a time; a pass sends all there is.
    func schedule(after delay: TimeInterval) {
        guard !isStopped, !isSending else { return }
        scheduled?.cancel()
        scheduled = Task {
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            await self.sendAll()
        }
    }

    func sendAll() async {
        guard !isSending, !isStopped else { return }
        isSending = true
        dropOld()
        var limit = Self.maxBatch
        var pause: TimeInterval?
        while pause == nil, !isStopped, let batch = nextBatch(limit: limit) {
            switch await deliver(batch) {
            case .sent:
                remove(batch)
                limit = Self.maxBatch
            case .split:
                if batch.count == 1 { remove(batch) } else { limit = batch.count / 2 }
            case .waitFor(let seconds):
                pause = seconds
            case .stop:
                isStopped = true
            }
        }
        isSending = false
        if let pause { schedule(after: pause) }
    }

    /// The oldest events that share their headers, as many as one request takes.
    func nextBatch(limit: Int) -> [QueuedEvent]? {
        guard let origin = queue.first?.origin else { return nil }
        var batch: [QueuedEvent] = []
        var bytes = 0
        for queued in queue.prefix(limit) {
            guard queued.origin == origin else { break }
            bytes += (try? JSONEncoder().encode(queued.event).count) ?? 0
            if !batch.isEmpty, bytes > Self.maxBatchBytes { break }
            batch.append(queued)
        }
        return batch
    }

    /// - Parameter mayRegister: a `404 profile_not_found` registers the profile again, once.
    func deliver(_ batch: [QueuedEvent], mayRegister: Bool = true) async -> Outcome {
        // A batch sent again is the same bytes.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let origin = batch.first?.origin,
              let body = try? encoder.encode(EventsBody(events: batch.map(\.event)))
        else { return .sent }
        var request = TransportRequest(
            path: "events", body: body, profileId: origin.profileId,
            environment: origin.environment, idempotencyKey: nil
        )
        request.sender = origin.sender

        let result = await transport.send(request)
        switch RetryPolicy.disposition(for: result) {
        case .delivered:
            var refused: Set<Int> = []
            if case .http(_, let body, _, _) = result,
               let rejected = try? JSONDecoder().decode(EventsReply.self, from: body).rejected, !rejected.isEmpty {
                let reasons = Set(rejected.map(\.reason)).sorted().joined(separator: ", ")
                log.warning("The server refused \(rejected.count) events: \(reasons)")
                refused = Set(rejected.map(\.index))
            }
            let taken = batch.enumerated().filter { !refused.contains($0.offset) }.map(\.element.event)
            if !taken.isEmpty { log.info(LogLine.eventsTaken(taken)) }
            return .sent
        case .drop:
            log.error("The server refused a batch of events; it was dropped")
            return .sent
        case .tooLarge:
            return .split
        case .unauthorized:
            log.error("The server refused access (401 or 403); no events are sent until the next launch")
            return .stop
        case .retry(let hint):
            log.info(LogLine.eventsWait(batch.count))
            return .waitFor(max(hint ?? 0, settings.retryInterval))
        case .profileNotFound where mayRegister:
            switch await registerAgain(origin.profileId) {
            case true?:
                return await deliver(batch, mayRegister: false)
            case false?:
                return .waitFor(settings.retryInterval)
            case nil:
                // A profile the device left: registering the device's own cannot bring it back.
                log.warning("The server does not know the profile of \(batch.count) earlier events; they were dropped")
                return .sent
            }
        case .retryLater, .profileNotFound:
            log.warning("An unexpected answer to events (HTTP \(result.status.map(String.init) ?? "?")); they are sent later")
            return .waitFor(settings.retryInterval)
        }
    }

    func remove(_ batch: [QueuedEvent]) {
        let sent = Set(batch.map(\.event.id))
        queue.removeAll { sent.contains($0.event.id) }
        journal.replace(with: queue)
    }

    /// The server takes nothing older than 30 days.
    func dropOld() {
        let oldest = now().addingTimeInterval(-Self.maxAge)
        let count = queue.count
        queue.removeAll { SDKEvent.date($0.event.occurredAt).map { $0 < oldest } ?? true }
        if queue.count != count { journal.replace(with: queue) }
    }
}
