import Foundation

/// Everything `Engine` talks to, so tests can replace the platform.
struct EngineDependencies: Sendable {
    let transport: Transporting
    let store: StateStoring
    let history: PurchaseHistorySource
    let device: DeviceFactsProviding
    let install: InstallFactsProviding
    let adServices: AdServicesTokenProviding
    let appleAds: AppleAdsAttributionFetching
    let sleep: @Sendable (TimeInterval) async -> Void
    let now: @Sendable () -> Date
    let makeUUID: @Sendable () -> UUID
    /// A number in 0...1 for the backoff's jitter.
    let random: @Sendable () -> Double
    /// Calls closer together than this share one registration. Zero registers at once.
    let registrationDebounce: TimeInterval
    /// How long after a pass stopped on a temporary failure the next one runs.
    /// `nil`: no timed retry; the next trigger tries again.
    let retryInterval: TimeInterval?
    let log: Log
    /// How long StoreKit's history is waited for.
    var historyWait: TimeInterval = 15
    /// How long a profile's first registration waits for `AppTransaction`, for its install date.
    var installFactsWait: TimeInterval = 1
    /// How long a registration waits for the AdServices token.
    var tokenWait: TimeInterval = 0.5
    /// The environment while `AppTransaction` has not answered: the build type tells it.
    var fallbackEnvironment: @Sendable () -> WireEnvironment = { InstallEnvironmentFallback.current() }
}

/// The one place that talks to the server. Work goes in one pass at a time:
/// the registration first, then the queued reports. State is saved after every change.
actor Engine {
    let configuration: Apti.Configuration
    let identity: ProfileIdentity
    let dependencies: EngineDependencies
    /// Read from disk on first use, inside the engine — never by whoever makes it.
    lazy var state: PersistedState = dependencies.store.load()
    var needsRegistration = true
    var isNetworkDisabled = false
    /// What `AppTransaction` said, once it answered this launch.
    var installFacts: InstallFacts?
    /// `AppTransaction`'s read, once a launch.
    var installFactsRead: Task<InstallFacts, Never>?
    var isFlushing = false
    var needsAnotherPass = false
    var scheduledRegistration: Task<Void, Never>?
    var flushTask: Task<Void, Never>?
    /// The timed pass after a temporary failure.
    var scheduledRetry: Task<Void, Never>?
    /// Nothing is sent before this: the server's long `Retry-After`. Kept in memory
    /// only, so a new launch starts afresh.
    var retryNotBefore: Date?
    /// Set when the running pass stopped on a failure that may pass by itself.
    var passStoppedTemporarily = false
    /// Tries per request in the running pass: one in a timed pass (Adapty's 20 s
    /// loop sends once), the full backoff otherwise.
    var attemptsThisPass = RetryPolicy.maxAttempts
    var needsSnapshot = false
    var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// The AdServices token and when it was read; see `appleAdsToken()`.
    var cachedAppleAdsToken: (task: Task<String?, Never>, readAt: Date)?
    /// The running lookup of the install's Apple Ads record.
    var appleAdsLookup: Task<Void, Never>?
    /// The launch has begun: the state is claimed, and a pass may run.
    var hasStarted = false
    /// Whether this launch's registration was answered: the server knows the profile.
    var isRegistered = false
    /// The registration is on its way: another one is not needed.
    var isRegistering = false
    var registrationWaiters: [CheckedContinuation<Bool, Never>] = []
    /// Who waits until the server has answered for some transactions.
    var reportWaiters: [ReportWaiter] = []
    /// The device went over to another profile: this engine sends and keeps nothing more.
    var isRetired = false
    /// The last registration the server took this launch.
    var deliveredBody: ProfileBody?
    /// The custom attributes the server holds, as far as this launch knows; `nil`: not known.
    var serverCustomAttributes: [String: Apti.AttributeValue]?
    /// Called after every answer about the profile, with the answer when it carries the profile:
    /// what the user is shown may have changed.
    var onProfileAnswer: (@Sendable (Data?, AudienceChange) async -> Void)?
    /// Called with the server's answer to a transactions report and the ids it took and refused.
    var onTransactionsAnswer: (@Sendable (Data?, [String]) async -> Void)?

    init(configuration: Apti.Configuration, identity: ProfileIdentity, dependencies: EngineDependencies) {
        self.configuration = configuration
        self.identity = identity
        self.dependencies = dependencies
    }

    /// The launch: the state claimed for this profile and key, old reports evicted, then — in the background — a registration,
    /// the purchase snapshot, the queue and the Apple Ads lookup. Returns at once, so calls made right
    /// after it reach the disk without waiting for the network.
    func start() async {
        if state.claim(by: StateOwner(profileId: identity.profileId, apiKey: configuration.apiKey)) {
            requeueAppleAdsForNewOwner()
        }
        state.evict(now: dependencies.now())
        // What an earlier launch delivered is what the server holds.
        serverCustomAttributes = state.pending.customAttributesPending ? nil : state.pending.customAttributes
        // The protocol asks for the integration ids at every registration: the server may not have them any more.
        if state.holdsIntegrationIds {
            state.pending.customAttributesPending = true
        }
        save()
        hasStarted = true
        needsRegistration = true
        needsSnapshot = true
        requestFlush()
        startAppleAdsLookup()
    }

    /// Sends what is waiting. A call during a pass makes that pass run once more,
    /// unless the pass stopped on a failure: then the next trigger (launch,
    /// foreground, becoming active, new work) tries again, and after a temporary
    /// failure a timed pass too (`retryInterval`, or the server's `Retry-After`).
    func flush(timed: Bool = false) async {
        if isFlushing {
            needsAnotherPass = true
            return
        }
        isFlushing = true
        var isTimedPass = timed
        repeat {
            needsAnotherPass = false
            passStoppedTemporarily = false
            attemptsThisPass = isTimedPass ? 1 : RetryPolicy.maxAttempts
            isTimedPass = false
            guard await runPass() else {
                needsAnotherPass = false
                if passStoppedTemporarily, !isNetworkDisabled {
                    scheduleRetry()
                }
                break
            }
        } while needsAnotherPass && !isNetworkDisabled
        isFlushing = false
        resumeRegistrationWaiters()
        resumeReportWaiters()
        resumeIdleWaitersIfIdle()
    }

    /// Returns once this launch's registration was answered. `false` when the pass that tried
    /// gave up: the next trigger tries again.
    func awaitRegistration() async -> Bool {
        if isRegistered { return true }
        if isNetworkDisabled || isRetired { return false }
        return await withCheckedContinuation { waiter in
            registrationWaiters.append(waiter)
            // The launch, or the registration on its way, answers the waiter.
            guard hasStarted, !isRegistering else { return }
            needsRegistration = true
            requestFlush()
        }
    }

    /// The server does not know the profile: registers it again.
    func registerAgain() async -> Bool {
        isRegistered = false
        forgetDeliveredProfile()
        return await awaitRegistration()
    }

    /// The server does not know the profile: what it was told this launch is not there any more.
    func forgetDeliveredProfile() {
        deliveredBody = nil
        serverCustomAttributes = nil
    }

    /// Returns once the server has answered for these transactions, or they were never to be
    /// sent. `false` when the pass that tried gave up: they stay in the queue.
    func awaitReports(of ids: Set<String>) async -> Bool {
        if isReported(ids) { return true }
        if isNetworkDisabled || isRetired { return false }
        return await withCheckedContinuation { continuation in
            reportWaiters.append(ReportWaiter(ids: ids, continuation: continuation))
            // A pass on its way answers at its end.
            if hasStarted, !isFlushing { requestFlush() }
        }
    }

    func setAnswerHandlers(
        profile: @escaping @Sendable (Data?, AudienceChange) async -> Void,
        transactions: @escaping @Sendable (Data?, [String]) async -> Void
    ) {
        onProfileAnswer = profile
        onTransactionsAnswer = transactions
    }

    func applicationWillEnterForeground() async {
        requestFlush()
    }

    /// Also the moment a "use wireless data?" alert closes: what waits is sent.
    func applicationDidBecomeActive() async {
        requestFlush()
    }

    /// Starts a pass in the background, or marks the running pass to go once more.
    func requestFlush() {
        guard !isRetired else { return }
        if isFlushing {
            needsAnotherPass = true
            return
        }
        guard flushTask == nil else { return }
        flushTask = Task {
            await self.flush()
            self.finishFlushTask()
        }
    }

    /// Returns once no pass is running and no registration is scheduled.
    func waitUntilIdle() async {
        guard isBusy else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }
}

/// Someone waiting for the server's answer about transactions.
struct ReportWaiter {
    let ids: Set<String>
    let continuation: CheckedContinuation<Bool, Never>
}

/// The result of sending one request with retries.
enum SendOutcome: Sendable {
    case delivered(Data)
    case drop(status: Int?)
    /// Not our server's final word: keep everything and try at the next trigger.
    case retryLater(status: Int?)
    case unauthorized
    case profileNotFound
    case tooLarge
    case gaveUp
}

extension Engine {
    var isBusy: Bool {
        isFlushing || scheduledRegistration != nil || flushTask != nil || scheduledRetry != nil || appleAdsLookup != nil
    }

    func save() {
        guard !isRetired else { return }
        dependencies.store.save(state)
    }

    /// One request, retried by `RetryPolicy`: up to five tries with the backoff or
    /// `Retry-After`, one in a timed pass.
    func send(_ request: TransportRequest, attempts: Int? = nil) async -> SendOutcome {
        let attempts = attempts ?? attemptsThisPass
        for attempt in 1...attempts {
            let result = await dependencies.transport.send(request)
            switch RetryPolicy.disposition(for: result) {
            case .delivered:
                if case .http(_, let body, _, _) = result { return .delivered(body) }
                return .delivered(Data())
            case .drop:
                return .drop(status: result.status)
            case .retryLater:
                return .retryLater(status: result.status)
            case .unauthorized:
                return .unauthorized
            case .profileNotFound:
                return .profileNotFound
            case .tooLarge:
                return .tooLarge
            case .retry(let hint):
                if let hint, hint > RetryPolicy.maxInPassWait {
                    waitForServer(hint)
                    return .gaveUp
                }
                guard attempt < attempts else {
                    passStoppedTemporarily = true
                    return .gaveUp
                }
                await dependencies.sleep(RetryPolicy.delay(afterFailedAttempt: attempt, serverHint: hint, jitter: dependencies.random()))
            }
        }
        return .gaveUp
    }

    func resumeRegistrationWaiters() {
        let waiters = registrationWaiters
        registrationWaiters = []
        waiters.forEach { $0.resume(returning: isRegistered) }
    }

    /// The pass is over: whose transactions are still in the queue waits for no more.
    func resumeReportWaiters() {
        let waiters = reportWaiters
        reportWaiters = []
        waiters.forEach { $0.continuation.resume(returning: isReported($0.ids)) }
    }

    func resumeIdleWaitersIfIdle() {
        guard !isBusy else { return }
        let waiters = idleWaiters
        idleWaiters = []
        waiters.forEach { $0.resume() }
    }
}

private extension Engine {
    /// Nothing about these transactions is left to send, the launch's snapshot included.
    func isReported(_ ids: Set<String>) -> Bool {
        !needsSnapshot && !state.reports.contains { $0.items.contains { ids.contains($0.transactionId) } }
    }

    /// The server asked for a long pause: nothing goes before it ends.
    func waitForServer(_ seconds: TimeInterval) {
        let until = dependencies.now().addingTimeInterval(seconds)
        retryNotBefore = max(retryNotBefore ?? until, until)
        passStoppedTemporarily = true
    }

    /// One timed pass: `retryInterval` later, or when the server's pause ends if later.
    func scheduleRetry() {
        guard let interval = dependencies.retryInterval, scheduledRetry == nil, !isRetired else { return }
        let serverWait = retryNotBefore.map { $0.timeIntervalSince(dependencies.now()) } ?? 0
        let delay = max(interval, serverWait)
        scheduledRetry = Task { [dependencies] in
            await dependencies.sleep(delay)
            await self.runScheduledRetry()
        }
    }

    func runScheduledRetry() async {
        scheduledRetry = nil
        await flush(timed: true)
        resumeIdleWaitersIfIdle()
    }

    func finishFlushTask() {
        flushTask = nil
        resumeIdleWaitersIfIdle()
    }

    /// Returns `false` when the pass stopped on a failure.
    func runPass() async -> Bool {
        guard !isNetworkDisabled, !isRetired else { return false }
        if let notBefore = retryNotBefore {
            guard dependencies.now() >= notBefore else {
                passStoppedTemporarily = true
                return false
            }
            retryNotBefore = nil
        }
        if needsRegistration {
            guard await register() else { return false }
        }
        if needsSnapshot {
            await enqueueSnapshot()
            needsSnapshot = false
        }
        return await sendReports()
    }
}
