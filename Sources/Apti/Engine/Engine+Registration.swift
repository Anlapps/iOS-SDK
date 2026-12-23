import Foundation

extension Engine {
    /// Applies the app's changes to the pending fields and schedules a registration.
    /// Invalid values are dropped with a warning; the rest go.
    func updateProfile(_ parameters: Apti.ProfileParameters) async {
        var changed = false

        if let customerUserId = parameters.customerUserId {
            if case .set(let id) = customerUserId, !ProfileLimits.isValidCustomerUserId(id) {
                dependencies.log.warning("customerUserId must be 1 to 256 characters; it was not sent")
            } else {
                state.pending.customerUserId = customerUserId
                changed = true
            }
        }

        for (key, change) in parameters.attributeChanges.sorted(by: { $0.key < $1.key }) {
            if applyAttributeChange(key: key, value: change) {
                changed = true
            }
        }

        guard changed else { return }
        save()
        scheduleRegistration()
    }

    /// Keeps the app's attribution and sends it, with Apple's fields once Apple
    /// answered, unless the server already has this exact content.
    func updateAttribution(_ attribution: Apti.Attribution) async {
        let payload = attribution.wirePayload()
        if state.appAttribution != payload {
            state.appAttribution = payload
            save()
        }
        queueAttribution(AppleAdsAttribution.compose(app: payload, appleAds: appleAdsFields))
    }

    /// Records `payload` as the `attribution` to send unless the server already has this exact content.
    func queueAttribution(_ payload: [String: Apti.AttributeValue]) {
        let hash = Apti.Attribution.contentHash(of: payload)
        if state.pending.attribution == nil, hash == state.deliveredAttributionHash { return }
        if state.pending.attribution != nil, hash == state.pending.attributionHash { return }

        state.pending.attribution = payload
        state.pending.attributionHash = hash
        save()
        scheduleRegistration()
    }

    /// `POST /v1/profiles/{id}` with the device fields and whatever is pending.
    /// Returns whether the pass may go on to the reports.
    func register() async -> Bool {
        needsRegistration = false
        isRegistering = true
        defer { isRegistering = false }
        let install = await currentInstallFacts()
        let device = await dependencies.device.collect()
        let sent = state.pending

        var body = ProfileBody()
        body.installedAt = configuration.installDate ?? install.originalPurchaseDate ?? identity.firstSeen
        body.isMadeByLogout = state.isMadeByLogout
        body.appVersion = device.appVersion
        body.build = device.build
        body.osVersion = device.osVersion
        body.deviceModel = device.deviceModel
        body.locale = device.locale
        body.timezone = device.timezone
        body.idfv = device.idfv
        body.storeCountry = device.storeCountry
        body.customerUserId = sent.customerUserId
        body.customAttributes = sent.customAttributesPending ? sent.customAttributes : nil
        body.attribution = sent.attribution

        var sentToken: String?
        if configuration.collectsAppleSearchAdsToken, !state.asaTokenDelivered {
            sentToken = await appleAdsToken()
            body.asaToken = sentToken
        }

        guard let data = try? JSONEncoder().encode(body) else {
            dependencies.log.error("The profile body could not be encoded")
            return true
        }
        let request = TransportRequest(
            path: "profiles/\(identity.profileId)",
            body: data,
            profileId: identity.profileId,
            environment: install.environment,
            idempotencyKey: nil
        )

        switch await send(request) {
        case .delivered(let answer):
            settle(sent, delivered: true, tokenSent: sentToken != nil)
            await onProfileAnswer?(answer)
            isRegistered = true
            resumeRegistrationWaiters()
            return true
        case .drop(let status):
            dependencies.log.error("The server refused the profile (HTTP \(status.map(String.init) ?? "?")); its pending fields are dropped")
            settle(sent, delivered: false, tokenSent: false)
            return true
        case .tooLarge:
            dependencies.log.error("The profile body is over 64 KB; its pending fields are dropped")
            settle(sent, delivered: false, tokenSent: false)
            return true
        case .retryLater(let status):
            dependencies.log.warning("An unexpected answer to the profile (HTTP \(status.map(String.init) ?? "?")); it is sent again later")
            needsRegistration = true
            return false
        case .unauthorized:
            dependencies.log.error("The server refused access (401 or 403); nothing more is sent until the next launch")
            isNetworkDisabled = true
            return false
        case .profileNotFound:
            dependencies.log.error("The profile id belongs to another app (404); nothing is sent this pass")
            needsRegistration = true
            return false
        case .gaveUp:
            needsRegistration = true
            return false
        }
    }

    /// Registers at once with a zero debounce, else after the debounce; calls in between share it.
    func scheduleRegistration() {
        guard !isRetired else { return }
        needsRegistration = true
        let debounce = dependencies.registrationDebounce
        guard debounce > 0 else {
            requestFlush()
            return
        }
        guard scheduledRegistration == nil else { return }
        scheduledRegistration = Task { [dependencies] in
            await dependencies.sleep(debounce)
            await self.runScheduledRegistration()
        }
    }

    func currentInstallFacts() async -> InstallFacts {
        if let installFacts { return installFacts }
        let facts = await dependencies.install.collect()
        installFacts = facts
        return facts
    }
}

private extension Engine {
    /// Returns whether the custom attribute map changed.
    func applyAttributeChange(key: String, value: Apti.AttributeValue?) -> Bool {
        guard ProfileLimits.isValidKey(key) else {
            dependencies.log.warning("A custom attribute key must be 1 to 128 characters; one was not sent")
            return false
        }
        guard let value else {
            guard state.pending.customAttributes.removeValue(forKey: key) != nil else { return false }
            state.pending.customAttributesPending = true
            return true
        }
        guard ProfileLimits.isValidValue(value) else {
            dependencies.log.warning("Custom attribute \(key): a string is at most 1,024 characters and a number finite; not sent")
            return false
        }
        if state.pending.customAttributes[key] == value {
            return false
        }
        if state.pending.customAttributes[key] == nil,
           state.pending.customAttributes.count >= ProfileLimits.maxCustomAttributes {
            dependencies.log.warning("At most 30 custom attributes; \(key) was not sent")
            return false
        }
        state.pending.customAttributes[key] = value
        state.pending.customAttributesPending = true
        return true
    }

    /// Clears what was sent, unless the app changed it while the request was in flight.
    /// Only a delivered attribution counts as delivered: after a refusal the same
    /// attribution may be sent again.
    func settle(_ sent: PendingProfile, delivered: Bool, tokenSent: Bool) {
        if state.pending.customerUserId == sent.customerUserId {
            state.pending.customerUserId = nil
        }
        if sent.customAttributesPending, state.pending.customAttributes == sent.customAttributes {
            state.pending.customAttributesPending = false
        }
        if let attribution = sent.attribution, state.pending.attribution == attribution {
            state.pending.attribution = nil
            if delivered {
                state.deliveredAttributionHash = sent.attributionHash
            }
            state.pending.attributionHash = nil
        }
        if tokenSent {
            state.asaTokenDelivered = true
        }
        save()
    }

    func runScheduledRegistration() async {
        scheduledRegistration = nil
        await flush()
        resumeIdleWaitersIfIdle()
    }
}
