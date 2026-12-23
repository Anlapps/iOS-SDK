import Foundation

extension Engine {
    /// The app's user this profile belongs to; `nil` while nobody signed in.
    var signedInUserId: String? { state.signedInUserId }

    /// The chains of users who left this device, by their first transactions.
    var othersChains: Set<String> { Set(state.othersChains ?? []) }

    /// The user bought or restored these chains: they are theirs now.
    func claim(_ chains: [String]) {
        guard let others = state.othersChains, !others.isEmpty else { return }
        state.othersChains = others.filter { !chains.contains($0) }
        save()
    }

    /// `POST /v1/identify`: whose device this is. The id of the profile to use from now on, or
    /// `nil` when the server did not say.
    func identify(_ customerUserId: String) async -> String? {
        guard await awaitRegistration(), !isRetired,
              let body = try? JSONEncoder().encode(IdentifyBody(customerUserId: customerUserId))
        else { return nil }
        let request = TransportRequest(
            path: "identify", body: body, profileId: identity.profileId,
            environment: await currentInstallFacts().environment, idempotencyKey: nil
        )
        var outcome = await send(request, attempts: Self.signInAttempts)
        if case .profileNotFound = outcome, await registerAgain() {
            outcome = await send(request, attempts: Self.signInAttempts)
        }
        guard case .delivered(let answer) = outcome,
              let id = (try? JSONDecoder().decode(IdentifyReply.self, from: answer))?.profileId,
              UUID(uuidString: id) != nil
        else {
            dependencies.log.warning("The server did not take the sign-in")
            return nil
        }
        return id.lowercased()
    }

    /// The user of this profile is known now.
    func noteSignedIn(_ customerUserId: String) {
        state.signedInUserId = customerUserId
        save()
    }

    /// Hands the state on disk over to the device's next profile and stops for good. `keep` writes
    /// the next profile's id down, and the state is saved right after it, with nothing to wait for
    /// between them: a process that ends meanwhile leaves no profile with another one's state.
    /// - Parameter chains: what was bought so far and belongs to the user who leaves.
    /// - Returns: `false` when `keep` did not take the id: nothing changed.
    func leave(
        for next: ProfileIdentity, userId: String?, isLogout: Bool, leaving chains: [String], keep: @Sendable () -> Bool
    ) -> Bool {
        guard keep() else { return false }
        state.move(
            to: StateOwner(profileId: next.profileId, apiKey: configuration.apiKey),
            userId: userId, isLogout: isLogout, leaving: chains
        )
        save()
        isRetired = true
        scheduledRetry?.cancel()
        scheduledRegistration?.cancel()
        resumeRegistrationWaiters()
        resumeReportWaiters()
        return true
    }
}

private extension Engine {
    static let signInAttempts = 3
}
