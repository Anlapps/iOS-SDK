import Foundation

/// What the user may use and what they bought. The server decides; the device opens access by the
/// manifest's map for a purchase the server has not seen yet, and without a network the last
/// answer stands, then StoreKit's own entitlements.
actor AccessKeeper {
    let transport: Transporting
    let files: FlowFiles
    let context: LoaderEnvironment
    let owned: OwnedProductsSource
    /// Product id → level, from the last published manifest.
    let productAccess: @Sendable () async -> [String: String]?
    /// Told the profile each time it may have changed, in order.
    let announce: @Sendable (Apti.Profile) -> Void
    let now: @Sendable () -> Date
    let log: Log
    /// When to ask again whether the server has seen a purchase.
    let recheckDelays: [TimeInterval]
    lazy var record: Record = loadRecord()
    /// Whether the server answered since the launch or the last failure.
    var isAnswered = false
    /// When the view came, by any answer.
    var viewReceivedAt: Date?
    var levelsReceivedAt: Date?
    var refreshing: Task<Bool, Never>?
    /// The answers to reports, taken one after another.
    var handling: Task<Void, Never>?
    var recheck: Task<Void, Never>?
    /// The next look at the levels, when the nearest of them ends.
    var ending: Task<Void, Never>?
    /// Purchases the server was told about and still does not list: its word on the levels stands.
    var settled: Set<String> = []
    var announcement: Task<Void, Never>?
    /// What the log last said of the access levels.
    var lastWrittenAccess: String?
    var needsAnnouncement = false
    /// The profile was replaced: nothing is kept or told any more.
    var isStopped = false

    init(
        transport: Transporting, files: FlowFiles, context: LoaderEnvironment, owned: OwnedProductsSource,
        productAccess: @escaping @Sendable () async -> [String: String]?,
        announce: @escaping @Sendable (Apti.Profile) -> Void = { _ in },
        now: @escaping @Sendable () -> Date, log: Log, recheckDelays: [TimeInterval] = [2, 5, 15, 60]
    ) {
        self.transport = transport
        self.files = files
        self.context = context
        self.owned = owned
        self.productAccess = productAccess
        self.announce = announce
        self.now = now
        self.log = log
        self.recheckDelays = recheckDelays
    }

    /// Asks the server for the profile, unless an answer has just brought it, and for the levels.
    /// `false` when it did not answer.
    @discardableResult
    func refresh() async -> Bool {
        if let refreshing { return await refreshing.value }
        let task = Task { () -> Bool in
            // The view first: a purchase it lists is the levels' answer to decide.
            if !self.hasFreshView { await self.askForView() }
            return await self.askForLevels()
        }
        refreshing = task
        let isAnswered = await task.value
        refreshing = nil
        await dropGone()
        changed()
        return isAnswered
    }

    /// Unlocks what a verified purchase gives, at once. `false`: the manifest names no level for
    /// it, and the server decides.
    @discardableResult
    func grant(_ purchase: OwnedProduct) async -> Bool {
        guard let level = await productAccess()?[purchase.productId] else { return false }
        record.grants.removeAll { $0.purchase.transactionId == purchase.transactionId }
        record.grants.append(Grant(level: level, purchase: purchase, isSeen: record.view?.lists(purchase) ?? false))
        record.refused.removeAll { $0 == purchase.transactionId }
        save()
        changed()
        return true
    }

    /// The App Store took a purchase back.
    func revoke(_ purchase: OwnedProduct) {
        guard record.grants.contains(where: { $0.purchase.originalId == purchase.originalId }) else { return }
        record.grants.removeAll { $0.purchase.originalId == purchase.originalId }
        save()
        changed()
    }

    /// The server's view of the profile, out of the answer to a registration.
    func take(view answer: Data) {
        guard let view = try? JSONDecoder().decode(ProfileEnvelope.self, from: answer).profile else { return }
        keep(view, etag: nil)
        changed()
    }

    /// The server's answer to reported transactions: its view of the profile and the ids it refused.
    /// Returns at once: the reports' queue does not wait for the levels.
    func take(answer: Data?, refused: [String]) {
        let previous = handling
        handling = Task {
            await previous?.value
            await self.handle(answer: answer, refused: refused)
        }
    }

    /// A refused purchase gives nothing any more; a seen one is the server's to decide.
    func handle(answer: Data?, refused: [String]) async {
        if !refused.isEmpty {
            if record.grants.contains(where: { refused.contains($0.purchase.transactionId) }) {
                log.warning("The server refused a purchase; its access ended")
            }
            record.grants.removeAll { refused.contains($0.purchase.transactionId) }
            record.refused = Array((record.refused.filter { !refused.contains($0) } + refused).suffix(Self.maxRefused))
            save()
        }
        if let answer { take(view: answer) }
        // A refresh on its way was asked before this answer.
        _ = await refreshing?.value
        await refresh()
        await scheduleRecheck()
    }

    /// Returns once the answers that came so far are worked in.
    func settle() async {
        await handling?.value
        _ = await refreshing?.value
    }

    /// What StoreKit says the user has and the last levels do not count: bought before this SDK, on
    /// another device or a moment ago, and the server had not seen it when it was asked. Without
    /// what is open on the device already.
    func unexplained() async -> [OwnedProduct] {
        await owned.current().filter { purchase in
            !record.refused.contains(purchase.transactionId) && record.countedView?.lists(purchase) != true
                && !settled.contains(purchase.transactionId)
                && !record.grants.contains { $0.purchase.transactionId == purchase.transactionId }
        }
    }

    /// Opens what the user already paid for before the server has seen it.
    func adoptUnseen() async {
        guard let map = await productAccess() else { return }
        for purchase in await unexplained() where map[purchase.productId] != nil {
            await grant(purchase)
        }
    }

    /// The server has answered for everything the device reported: what it still does not list
    /// gives nothing. Not while it is being asked again.
    func trustServer() async {
        guard recheck == nil else { return }
        settled.formUnion(await unexplained().map(\.transactionId))
        changed()
    }

    /// Whether the profile can be told: something is known about it, and no purchase of the user
    /// is still on its way to the server. A paying user must not be told that they have nothing.
    func isCertain() async -> Bool {
        guard record.answer != nil || !record.grants.isEmpty else { return false }
        return await unexplained().isEmpty
    }

    /// The app's id of the user, by the server's last word.
    var customerUserId: String? { record.view?.customerUserId }

    /// An app may ask for the profile from every screen; the server allows a profile 60 requests
    /// a minute.
    var hasFreshLevels: Bool {
        isAnswered && levelsReceivedAt.map(isFresh) == true
    }

    /// The next look asks for everything, even if it has just come.
    func forgetFreshAnswers() {
        viewReceivedAt = nil
        levelsReceivedAt = nil
    }

    /// The profile of this SDK is another one now.
    func stop() {
        isStopped = true
        recheck?.cancel()
        ending?.cancel()
    }

    /// The profile as it stands now.
    func profile() async -> Apti.Profile {
        Apti.Profile(
            profileId: context.profileId, customerUserId: record.view?.customerUserId,
            accessLevels: await levels(),
            subscriptions: record.view?.subscriptions?.map(Apti.Subscription.init) ?? [],
            oneTimePurchases: record.view?.nonSubscriptions?.map(Apti.OneTimePurchase.init) ?? []
        )
    }

    /// The levels as they stand now.
    func levels() async -> [Apti.AccessLevel] {
        let now = now()
        var levels: [String: Apti.AccessLevel] = [:]
        for level in record.answer?.accessLevels ?? [] {
            let isActive = level.stands(at: now, answeredAt: record.answeredAt ?? now)
            let chain = isActive ? record.view?.running(level.productId) : nil
            levels[level.key] = Apti.AccessLevel(
                id: level.key, isActive: isActive, expiresAt: level.expiresAt.flatMap(WireDate.parse),
                willRenew: level.willRenew ?? false, isTrial: chain?.state == "trial",
                isInGracePeriod: chain?.state == "grace", productId: level.productId, store: level.store
            )
        }
        // The server's word comes first; of the device's purchases, the one that lasts longest.
        let decided = Set(levels.values.filter(\.isActive).map(\.id))
        func unlock(_ level: String, by purchase: OwnedProduct) {
            let end = purchase.expiresAt ?? .distantFuture
            guard !decided.contains(level), end > now else { return }
            if let other = levels[level], other.isActive, other.expiresAt ?? .distantFuture >= end { return }
            levels[level] = Apti.AccessLevel(
                id: level, isActive: true, expiresAt: purchase.expiresAt, willRenew: purchase.isSubscription,
                isTrial: purchase.isTrial, productId: purchase.productId, store: "apple"
            )
        }
        for grant in record.grants where !(await owned.isRevoked(grant.purchase)) {
            unlock(grant.level, by: grant.purchase)
        }
        if !isAnswered, let map = await productAccess() {
            for purchase in await owned.current() where !record.refused.contains(purchase.transactionId) {
                if let level = map[purchase.productId] { unlock(level, by: purchase) }
            }
        }
        return levels.values.sorted { $0.id < $1.id }
    }
}

extension AccessKeeper {
    struct Grant: Codable, Sendable {
        let level: String
        let purchase: OwnedProduct
        /// The server's view lists the purchase: its next answer decides.
        var isSeen: Bool
    }

    struct Record: Codable, Sendable {
        let owner: StateOwner
        var answer: AccessLevelsAnswer?
        var answeredAt: Date?
        var etag: String?
        var view: ProfileView?
        var viewEtag: String?
        /// The view as it was when the levels were asked for: what it lists, they count.
        var countedView: ProfileView?
        var grants: [Grant] = []
        /// Transactions the server does not take: they open nothing on the device either.
        var refused: [String] = []
    }
}

private extension AccessKeeper {
    static let file = "access.json"
    static let maxRefused = 100
    /// An answer to a registration or a report brings the view; it is not asked for again right after.
    static let freshness: TimeInterval = 5

    var hasFreshView: Bool { viewReceivedAt.map(isFresh) ?? false }

    func isFresh(_ moment: Date) -> Bool {
        (0..<Self.freshness).contains(now().timeIntervalSince(moment))
    }

    func loadRecord() -> Record {
        let owner = StateOwner(profileId: context.profileId, apiKey: context.apiKey)
        if let stored: Record = files.read(Self.file), stored.owner == owner { return stored }
        return Record(owner: owner)
    }

    func save() {
        guard !isStopped else { return }
        files.write(record, Self.file)
    }

    func askForLevels() async -> Bool {
        guard await context.awaitRegistration() else {
            isAnswered = false
            return false
        }
        let view = record.view
        let seen = Set(record.grants.filter(\.isSeen).map(\.purchase.transactionId))
        let request = TransportRequest.get(
            "access-levels", profileId: context.profileId, environment: await context.environment(),
            ifNoneMatch: record.answer == nil ? nil : record.etag
        )
        switch await sendRegisteringAgain(request) {
        case .http(status: 200, let body, _, let etag):
            guard let answer = try? JSONDecoder().decode(AccessLevelsAnswer.self, from: body) else {
                log.warning("The access levels could not be read")
                isAnswered = false
                return false
            }
            record.answer = answer
            record.etag = etag
        case .http(status: 304, _, _, _):
            break
        default:
            isAnswered = false
            return false
        }
        levelsReceivedAt = now()
        record.answeredAt = levelsReceivedAt
        record.countedView = view
        record.grants.removeAll { seen.contains($0.purchase.transactionId) }
        isAnswered = true
        save()
        return true
    }

    func askForView() async {
        guard await context.awaitRegistration(), !hasFreshView else { return }
        let request = TransportRequest.get(
            "profiles/\(context.profileId)", profileId: context.profileId, environment: await context.environment(),
            ifNoneMatch: record.view == nil ? nil : record.viewEtag
        )
        switch await sendRegisteringAgain(request) {
        case .http(status: 200, let body, _, let etag):
            if let view = try? JSONDecoder().decode(ProfileView.self, from: body) { keep(view, etag: etag) }
        case .http(status: 304, _, _, _):
            viewReceivedAt = now()
        default:
            break
        }
    }

    /// Sends a request; when the server does not know the profile, registers it again once and
    /// sends the request again, as the placements' loader does.
    func sendRegisteringAgain(_ request: TransportRequest) async -> TransportResult {
        let result = await transport.send(request)
        guard case .http(status: 404, let body, _, _) = result, ErrorEnvelope.namesUnknownProfile(body) else { return result }
        log.warning("The server does not know the profile; it is registered again")
        guard await context.registerAgain() else { return result }
        return await transport.send(request)
    }

    func keep(_ view: ProfileView, etag: String?) {
        viewReceivedAt = now()
        record.view = view
        record.viewEtag = etag
        for index in record.grants.indices where view.lists(record.grants[index].purchase) {
            record.grants[index].isSeen = true
        }
        save()
    }

    /// The report's answer may come before the server applied the purchase: asks for the profile
    /// again a few times, then at every launch and return to the app.
    func scheduleRecheck() async {
        guard recheck == nil, !isStopped, await isWaitingForServer() else { return }
        recheck = Task {
            for delay in recheckDelays {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self.viewReceivedAt = nil
                await self.settle()
                await self.refresh()
                if await !self.isWaitingForServer() { break }
            }
            self.recheck = nil
            await self.trustServer()
        }
    }

    /// Purchases of StoreKit testing in Xcode last as long as StoreKit has them.
    func dropGone() async {
        guard record.grants.contains(where: \.purchase.isLocal) else { return }
        let owned = Set(await owned.current().map(\.transactionId))
        record.grants.removeAll { $0.purchase.isLocal && !owned.contains($0.purchase.transactionId) }
        save()
    }

    func isWaitingForServer() async -> Bool {
        if record.grants.contains(where: { !$0.isSeen && !$0.purchase.isLocal }) { return true }
        return await !unexplained().isEmpty
    }

    /// Tells the profile once the changes made so far are in it, one telling at a time.
    func changed() {
        guard !isStopped else { return }
        needsAnnouncement = true
        guard announcement == nil else { return }
        announcement = Task {
            while self.needsAnnouncement, !self.isStopped {
                self.needsAnnouncement = false
                guard await self.isCertain() else { continue }
                let profile = await self.profile()
                guard !self.isStopped else { break }
                self.watchEnding(of: profile)
                self.write(profile)
                self.announce(profile)
            }
            self.announcement = nil
        }
    }

    /// Looks again when the nearest level ends: it was renewed, or the access is over.
    func watchEnding(of profile: Apti.Profile) {
        ending?.cancel()
        let now = now()
        guard let nearest = profile.accessLevels.values.filter(\.isActive).compactMap(\.expiresAt).filter({ $0 > now }).min()
        else { return }
        let wait = min(nearest.timeIntervalSince(now) + Self.endingMargin, Self.longestSleep)
        ending = Task {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self.refresh()
        }
    }

    static let endingMargin: TimeInterval = 1
    static let longestSleep: TimeInterval = 86_400

    /// The access levels in the log, when they are not what it last said.
    func write(_ profile: Apti.Profile) {
        let line = LogLine.access(Array(profile.accessLevels.values))
        guard line != lastWrittenAccess else { return }
        lastWrittenAccess = line
        log.info(line)
    }
}
