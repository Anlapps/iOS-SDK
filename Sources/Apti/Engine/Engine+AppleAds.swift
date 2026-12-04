import Foundation

/// How the SDK asks Apple for the install's Apple Ads record.
enum AppleAdsLookup {
    /// Tries in one launch while Apple answers `404`, five seconds apart: Apple's guidance.
    static let attemptsPerLaunch = 3
    static let retryDelay: TimeInterval = 5
    /// Launches ended by `404` or `400` before the SDK stops asking.
    static let maxFailedLookups = 5
    /// How long a token, once read, is used again. Apple's tokens live 24 hours.
    static let tokenReuse: TimeInterval = 3_600
}

extension Engine {
    /// Apple's kept answer as `asa_*` fields, while collection is on.
    var appleAdsFields: [String: Apti.AttributeValue]? {
        configuration.collectsAppleSearchAdsToken ? state.appleAds?.fields : nil
    }

    /// The AdServices token, read once and shared by the lookup and the registration.
    /// Read again after an hour, or on the next call when there was none.
    func appleAdsToken() async -> String? {
        let now = dependencies.now()
        if let cached = cachedAppleAdsToken, now.timeIntervalSince(cached.readAt) < AppleAdsLookup.tokenReuse {
            return await cached.task.value
        }
        let task = Task { [dependencies] in await dependencies.adServices.token() }
        cachedAppleAdsToken = (task, now)
        let token = await task.value
        if token == nil, cachedAppleAdsToken?.task == task {
            cachedAppleAdsToken = nil
        }
        return token
    }

    /// Asks Apple for the install's record in the background, unless Apple already
    /// answered, the SDK gave up, or collection is off.
    func startAppleAdsLookup() {
        guard configuration.collectsAppleSearchAdsToken,
              appleAdsLookup == nil,
              state.appleAds?.fields == nil,
              (state.appleAds?.failedLookups ?? 0) < AppleAdsLookup.maxFailedLookups
        else { return }
        appleAdsLookup = Task {
            await self.lookUpAppleAds()
            self.finishAppleAdsLookup()
        }
    }

    /// The `attribution` object of a profile that had another owner: the new
    /// profile gets Apple's answer too, without asking Apple again.
    func requeueAppleAdsForNewOwner() {
        guard let fields = appleAdsFields else { return }
        let payload = AppleAdsAttribution.compose(app: state.appAttribution, appleAds: fields)
        state.pending.attribution = payload
        state.pending.attributionHash = Apti.Attribution.contentHash(of: payload)
    }
}

private extension Engine {
    func lookUpAppleAds() async {
        guard let token = await appleAdsToken() else { return }
        for attempt in 1...AppleAdsLookup.attemptsPerLaunch {
            switch await dependencies.appleAds.attribution(for: token) {
            case .record(let fields):
                recordAppleAds(fields)
                return
            case .unavailable:
                dependencies.log.info("Apple Ads attribution is unavailable; asked again on the next launch")
                return
            case .invalidToken:
                countFailedAppleAdsLookup("Apple refused the AdServices token")
                return
            case .notFound:
                guard attempt < AppleAdsLookup.attemptsPerLaunch else {
                    countFailedAppleAdsLookup("Apple has no attribution record yet")
                    return
                }
                await dependencies.sleep(AppleAdsLookup.retryDelay)
            }
        }
    }

    /// Keeps Apple's answer and sends it with the app's attribution. If an earlier
    /// SDK delivered the app's attribution without keeping it, Apple's fields sent
    /// alone would replace it on the server: they wait for the app's next update.
    func recordAppleAds(_ fields: [String: Apti.AttributeValue]) {
        state.appleAds = AppleAdsState(fields: fields, failedLookups: state.appleAds?.failedLookups ?? 0)
        save()
        let attributed = fields["asa_attribution"] == .bool(true)
        dependencies.log.debug(attributed ? "The install came from Apple Ads" : "The install did not come from Apple Ads")

        let appAttributionUnknown = state.appAttribution == nil
            && (state.deliveredAttributionHash != nil || state.pending.attribution != nil)
        guard !appAttributionUnknown else { return }
        queueAttribution(AppleAdsAttribution.compose(app: state.appAttribution, appleAds: fields))
    }

    func countFailedAppleAdsLookup(_ reason: String) {
        var appleAds = state.appleAds ?? AppleAdsState(fields: nil, failedLookups: 0)
        appleAds.failedLookups += 1
        state.appleAds = appleAds
        save()
        dependencies.log.info("\(reason); asked again on the next launch")
    }

    func finishAppleAdsLookup() {
        appleAdsLookup = nil
        resumeIdleWaitersIfIdle()
    }
}
