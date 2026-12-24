import Foundation

extension Activation {
    /// The app's user signed in. The server says whose profile the device uses from now on: its own,
    /// or the one the user has already.
    func identify(_ customerUserId: String) async throws(Apti.FlowError) {
        try await oneAtATime { activation in
            guard ProfileLimits.isValidCustomerUserId(customerUserId) else { return .invalidUserId }
            guard let (configuration, identity, engine) = activation.active else { return .notActivated }
            guard await engine.signedInUserId != customerUserId else { return nil }

            let answered = await firstResult(within: Self.signInWait) { await engine.identify(customerUserId) }
            guard let profileId = answered else { return .noAnswer }
            guard profileId != identity.profileId else {
                await engine.noteSignedIn(customerUserId)
                activation.currentLog().info("identify: the user takes the device's profile")
                await activation.services?.userChanged()
                return nil
            }
            // Nobody was signed in: what the device bought is this user's, and the server has moved it
            // over. Another user was: it stays with them. Only `identify` signs a user in, as on the
            // server: a customer user id the app wrote down with `updateProfile` is a note.
            let previous = await engine.signedInUserId
            let error = await activation.move(
                to: ProfileIdentity(profileId: profileId, firstSeen: identity.firstSeen), configuration, from: engine,
                userId: customerUserId, isLogout: false, leavesPurchases: previous != nil && previous != customerUserId
            )
            if error == nil { activation.currentLog().info("identify: the device goes over to the user's profile") }
            return error
        }
    }

    /// The app's user signed out: the device goes on with a new profile that nobody owns.
    func logout() async throws(Apti.FlowError) {
        try await oneAtATime { activation in
            guard let (configuration, identity, engine) = activation.active else { return .notActivated }
            // Signed in by `identify`, as Adapty's `logout` asks; a noted customer user id is not.
            guard await engine.signedInUserId != nil else {
                activation.currentLog().info("logout: nobody is signed in; the profile stays")
                return nil
            }
            let error = await activation.move(
                to: ProfileIdentity(profileId: UUID().uuidString.lowercased(), firstSeen: identity.firstSeen),
                configuration, from: engine, userId: nil, isLogout: true, leavesPurchases: true
            )
            if error == nil { activation.currentLog().info("logout: the device goes on with a new profile") }
            return error
        }
    }

    /// The server does not know `profileId`: registers it again when it is still the device's
    /// profile (`true` once registered); `nil` when the device has gone over to another one.
    func registerAgain(_ profileId: String) async -> Bool? {
        guard let (_, identity, engine) = active else { return false }
        guard identity.profileId == profileId else { return nil }
        return await engine.registerAgain()
    }

    /// The profile's news for the app, unless they are of a profile the device has left.
    func announce(_ profile: Apti.Profile) {
        guard profile.profileId == profileId else { return }
        board.post(profile)
    }
}

private extension Activation {
    /// The server may be slow; a sign-in form is not to wait for ever.
    static let signInWait: TimeInterval = 30

    var active: (configuration: Apti.Configuration, identity: ProfileIdentity, engine: Engine)? {
        shared.withLock { shared in
            guard case .active(let identity, _, let engine) = shared.phase else { return nil }
            return (engine.configuration, identity, engine)
        }
    }

    /// Sign-ins and sign-outs wait for each other, in the order of the calls.
    func oneAtATime(
        _ change: @escaping @Sendable (Activation) async -> Apti.FlowError?
    ) async throws(Apti.FlowError) {
        let task = shared.withLock { shared in
            let previous = shared.profileChange
            let task = Task { () -> Apti.FlowError? in
                _ = await previous?.value
                return await change(self)
            }
            shared.profileChange = task
            return task
        }
        if let error = await task.value { throw error }
    }

    /// Goes over to another profile: the calls made meanwhile wait for its engine, those made
    /// before end with the old one.
    /// - Parameter leavesPurchases: what the device bought so far stays with the user who leaves.
    func move(
        to next: ProfileIdentity, _ configuration: Apti.Configuration, from engine: Engine, userId: String?,
        isLogout: Bool, leavesPurchases: Bool
    ) async -> Apti.FlowError? {
        // Before anything changes: a StoreKit that does not answer leaves the device where it is.
        let onDevice = leavesPurchases ? await engine.chainsOnDevice() : []
        guard let chains = onDevice else {
            currentLog().warning("StoreKit did not say what the device bought; the profile stays")
            return .noAnswer
        }
        let left = shared.withLock { shared -> (ProfileIdentity, AsyncStream<Work>.Continuation, Engine)? in
            guard case .active(let identity, let continuation, let engine) = shared.phase else { return nil }
            shared.phase = .moving(next)
            return (identity, continuation, engine)
        }
        guard let (identity, continuation, current) = left else { return .notActivated }
        // The Keychain takes the id in the old engine's turn, and its state follows at once.
        let saveProfileId = saveProfileId
        let moved = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            continuation.yield { engine in
                let moved = await engine.leave(for: next, userId: userId, isLogout: isLogout, leaving: chains) {
                    saveProfileId(next.profileId)
                }
                done.resume(returning: moved)
            }
        }
        guard moved else {
            // The device stays with its profile, and the calls made meanwhile go to its engine.
            shared.withLock { shared in
                shared.phase = .active(identity, continuation, current)
                shared.buffer.forEach { continuation.yield($0) }
                shared.buffer = []
            }
            return .notSaved
        }
        continuation.finish()
        board.clear()
        let previous = services
        begin(configuration, next)
        if let previous, let services { await previous.stop(successor: services) }
        return nil
    }
}
