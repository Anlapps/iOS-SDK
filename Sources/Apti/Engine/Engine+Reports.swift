import Foundation

extension Engine {
    /// Queues a purchase Adapty just made (`purchase`, key `tx-<profile>-<transaction>`) and sends it.
    func reportPurchase(_ item: ReportItem) async {
        enqueue(ReportBatcher.reports(
            for: [item],
            source: .purchase,
            profileId: identity.profileId,
            keyStyle: .purchase,
            now: dependencies.now(),
            makeUUID: dependencies.makeUUID
        ))
        requestFlush()
    }

    /// Queues everything StoreKit knows as a `restore`, with a new key for this restore, and sends it.
    func reportRestore() async {
        let items = await historyItems()
        guard !items.isEmpty else { return }
        enqueue(ReportBatcher.reports(
            for: items,
            source: .restore,
            profileId: identity.profileId,
            keyStyle: .restore(dependencies.makeUUID()),
            now: dependencies.now(),
            makeUUID: dependencies.makeUUID
        ))
        requestFlush()
    }

    /// Queues the launch snapshot (`observer`): the transactions this install has
    /// not had an answer for and that are not already queued.
    func enqueueSnapshot() async {
        let reported = Set(state.reportedTransactionIds)
        let queued = Set(state.reports.flatMap { $0.items.map(\.transactionId) })
        let items = await historyItems().filter {
            !reported.contains($0.transactionId) && !queued.contains($0.transactionId)
        }
        guard !items.isEmpty else { return }
        enqueue(ReportBatcher.reports(
            for: items,
            source: .observer,
            profileId: identity.profileId,
            keyStyle: .snapshot,
            now: dependencies.now(),
            makeUUID: dependencies.makeUUID
        ))
    }

    /// Sends the queue in order. Stops at the first report that cannot go now
    /// and returns `false` then.
    func sendReports() async -> Bool {
        var attempted = Set<UUID>()
        while let report = state.reports.first(where: { !attempted.contains($0.id) }) {
            attempted.insert(report.id)
            guard await deliver(report) else { return false }
        }
        return true
    }
}

private extension Engine {
    static let historyTimeout: TimeInterval = 15

    /// StoreKit's history, given up after 15 seconds.
    func historyItems() async -> [ReportItem] {
        let history = dependencies.history
        return await firstResult(within: Self.historyTimeout) { await history.latestPerChain() } ?? []
    }

    func enqueue(_ reports: [OutboxReport]) {
        guard !reports.isEmpty else { return }
        state.reports.append(contentsOf: reports)
        state.evict(now: dependencies.now())
        save()
    }

    func remove(_ report: OutboxReport) {
        state.reports.removeAll { $0.id == report.id }
        save()
    }

    /// Puts a report that met an unexpected answer behind the others, so one stuck
    /// report does not hold the queue.
    func moveToBack(_ report: OutboxReport) {
        guard let index = state.reports.firstIndex(where: { $0.id == report.id }) else { return }
        state.reports.append(state.reports.remove(at: index))
        save()
    }

    /// Returns whether the pass may go on to the next report.
    func deliver(_ report: OutboxReport) async -> Bool {
        let body = TransactionsBody(requestSource: report.source, transactions: report.items.map { JWSLine(jws: $0.jws) })
        guard let data = try? JSONEncoder().encode(body) else {
            dependencies.log.error("A transactions report could not be encoded and was dropped")
            remove(report)
            return true
        }
        let request = TransportRequest(
            path: "transactions",
            body: data,
            profileId: report.profileId,
            environment: report.environment,
            idempotencyKey: report.idempotencyKey
        )

        var outcome = await send(request)
        if case .profileNotFound = outcome {
            guard report.profileId == identity.profileId else {
                // An earlier profile's report (the owner changed): registering this
                // profile cannot fix it. The launch snapshot carries its purchases.
                dependencies.log.warning("A report of an earlier profile was refused (404); it was dropped")
                remove(report)
                return true
            }
            // The report overtook the registration: register, then the same key again.
            guard await register() else { return false }
            outcome = await send(request)
        }

        switch outcome {
        case .delivered(let answer):
            let reply = try? JSONDecoder().decode(TransactionsReply.self, from: answer)
            state.markReported((reply?.accepted ?? []) + (reply?.rejected.compactMap(\.transactionId) ?? []))
            remove(report)
            return true
        case .drop(let status):
            dependencies.log.error("The server refused a transactions report (HTTP \(status.map(String.init) ?? "?")); it was dropped")
            remove(report)
            return true
        case .tooLarge:
            split(report)
            return true
        case .retryLater(let status):
            dependencies.log.warning("An unexpected answer to a transactions report (HTTP \(status.map(String.init) ?? "?")); it is kept and sent later")
            moveToBack(report)
            return false
        case .unauthorized:
            dependencies.log.error("The server refused access (401 or 403); nothing more is sent until the next launch")
            isNetworkDisabled = true
            moveToBack(report)
            return false
        case .profileNotFound, .gaveUp:
            return false
        }
    }

    /// Replaces a report the server found too large with its two halves.
    func split(_ report: OutboxReport) {
        guard report.items.count > 1, let index = state.reports.firstIndex(where: { $0.id == report.id }) else {
            dependencies.log.error("A single transaction is over the size limit; its report was dropped")
            remove(report)
            return
        }
        let middle = report.items.count / 2
        let halves = [Array(report.items[..<middle]), Array(report.items[middle...])]
        let parts = halves.enumerated().map { offset, items in
            OutboxReport(
                id: dependencies.makeUUID(),
                profileId: report.profileId,
                source: report.source,
                environment: report.environment,
                items: items,
                idempotencyKey: report.source == .observer
                    ? ReportBatcher.snapshotKey(profileId: report.profileId, source: report.source, batch: items)
                    : "\(report.idempotencyKey)-\(offset == 0 ? "a" : "b")",
                createdAt: report.createdAt
            )
        }
        state.reports.replaceSubrange(index...index, with: parts)
        save()
    }
}
