import Foundation

extension Engine {
    /// Queues a purchase just made (`purchase`, key `tx-<profile>-<transaction>`) and sends it.
    /// `false`: this engine keeps nothing any more, the purchase is not on disk.
    @discardableResult
    func reportPurchase(_ item: ReportItem) async -> Bool {
        guard !isRetired else { return false }
        claim(item.originalId.map { [$0] } ?? [])
        enqueue(ReportBatcher.reports(
            for: [item],
            source: .purchase,
            profileId: identity.profileId,
            keyStyle: .purchase,
            now: dependencies.now(),
            makeUUID: dependencies.makeUUID
        ))
        requestFlush()
        return true
    }

    /// Queues transactions that ended outside a purchase call, such as one approved later.
    /// `false`: this engine keeps nothing any more.
    @discardableResult
    func reportUnfinished(_ item: ReportItem) async -> Bool {
        guard !isRetired else { return false }
        enqueue(ReportBatcher.reports(
            for: [item],
            source: .unfinished,
            profileId: identity.profileId,
            keyStyle: .snapshot,
            now: dependencies.now(),
            makeUUID: dependencies.makeUUID
        ))
        requestFlush()
        return true
    }

    /// Queues everything StoreKit knows as a `restore`, with a new key for this restore, and sends
    /// it. The user claims it all, also what an earlier user of the device bought. Returns the
    /// transactions reported.
    @discardableResult
    func reportRestore() async -> Set<String> {
        let items = await historyItems()
        guard !items.isEmpty, !isRetired else { return [] }
        claim(items.compactMap(\.originalId))
        enqueue(ReportBatcher.reports(
            for: items,
            source: .restore,
            profileId: identity.profileId,
            keyStyle: .restore(dependencies.makeUUID()),
            now: dependencies.now(),
            makeUUID: dependencies.makeUUID
        ))
        requestFlush()
        return Set(items.map(\.transactionId))
    }

    /// Queues the launch snapshot (`observer`): the transactions this install has
    /// not had an answer for and that are not already queued. Not what an earlier user of the
    /// device bought: that is theirs.
    func enqueueSnapshot() async {
        let history = await historyItems()
        let reported = Set(state.reportedTransactionIds)
        let queued = Set(state.reports.flatMap { $0.items.map(\.transactionId) })
        let others = othersChains
        let items = history.filter {
            !reported.contains($0.transactionId) && !queued.contains($0.transactionId)
                && !($0.originalId.map(others.contains) ?? false)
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

extension Engine {
    /// StoreKit's history, given up after 15 seconds.
    func historyItems() async -> [ReportItem] {
        let history = dependencies.history
        return await firstResult(within: dependencies.historyWait) { await history.latestPerChain() } ?? []
    }

    /// The chains StoreKit has on the device, by their first transactions; `nil` when it did not
    /// answer in 15 seconds, which is not the same as none.
    func chainsOnDevice() async -> [String]? {
        let history = dependencies.history
        return await firstResult(within: dependencies.historyWait) { await history.latestPerChain() }?.compactMap(\.originalId)
    }
}

private extension Engine {
    /// A report already waiting is not queued twice: the app and the SDK may both name one purchase.
    func enqueue(_ reports: [OutboxReport]) {
        let waiting = Set(state.reports.map(\.idempotencyKey))
        let reports = reports.filter { !waiting.contains($0.idempotencyKey) }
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
            forgetDeliveredProfile()
            guard await register() else { return false }
            outcome = await send(request)
        }

        switch outcome {
        case .delivered(let answer):
            let reply = try? JSONDecoder().decode(TransactionsReply.self, from: answer)
            let taken = reply?.accepted.count ?? report.items.count
            if taken > 0 { dependencies.log.info(LogLine.reportTaken(taken, of: report.source)) }
            if let refused = reply?.rejected, !refused.isEmpty {
                dependencies.log.warning(LogLine.reportRefused(refused.map(\.code)))
            }
            state.markReported((reply?.accepted ?? []) + (reply?.rejected.compactMap(\.transactionId) ?? []))
            remove(report)
            // The access levels may have changed.
            await onProfileAnswer?(nil, .everything)
            await onTransactionsAnswer?(answer, reply?.rejected.compactMap(\.transactionId) ?? [])
            return true
        case .drop(let status):
            dependencies.log.error("The server refused a transactions report (HTTP \(status.map(String.init) ?? "?")); it was dropped")
            remove(report)
            // A report refused whole (a key that clashes, a body it could not read) says nothing of
            // its purchases: only the ids the server lists as rejected are refused.
            await onTransactionsAnswer?(nil, [])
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
        case .gaveUp:
            dependencies.log.info(LogLine.reportsWait)
            return false
        case .profileNotFound:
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
