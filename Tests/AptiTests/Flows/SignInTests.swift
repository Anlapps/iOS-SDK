import Foundation
import os
import Testing
@testable import Apti

/// An activated SDK with everything outside replaced, on one device: the state, the files and the
/// Keychain outlive a change of the profile, as they do for real.
@MainActor
struct DeviceBench {
    let folder = TemporaryFolder()
    let transport = RoutedTransport()
    let state = MemoryStateStore()
    let history: FakeHistory
    let owned: FakeOwned
    let saved = OSAllocatedUnfairLock<[String]>(initialState: [])
    let activation: Activation

    init(
        history: [ReportItem] = [], owned: [OwnedProduct] = [], map: [String: String]? = ["p.year": "premium"],
        keychainTakes: Bool = true, historyWait: TimeInterval = 15, log: Log = Log(level: .none)
    ) {
        let (folder, transport, state, saved) = (folder, transport, state, saved)
        let (items, source) = (FakeHistory(history), FakeOwned(owned))
        self.history = items
        self.owned = source
        activation = Activation(
            makeEngine: { configuration, identity in
                Engine(configuration: configuration, identity: identity, dependencies: EngineDependencies(
                    transport: transport, store: state, history: items, device: FixedDeviceFacts(),
                    install: FixedInstallFacts(), adServices: FakeAdServices(token: nil), appleAds: FakeAppleAds(),
                    sleep: { _ in }, now: { testNow }, makeUUID: { UUID() }, random: { 1 },
                    registrationDebounce: 0, retryInterval: nil, log: log, historyWait: historyWait
                ))
            },
            resolver: { _ in
                .resolved(ProfileIdentity(profileId: testProfileId, firstSeen: Date(timeIntervalSince1970: 1_700_000_000)))
            },
            observesLifecycle: false,
            makeServices: { configuration, identity, engine, activation in
                let files = FlowFiles(directory: folder.url)
                let context = LoaderEnvironment(
                    profileId: identity.profileId, apiKey: configuration.apiKey, environment: { .sandbox },
                    awaitRegistration: { await engine.awaitRegistration() }, registerAgain: { await engine.registerAgain() }
                )
                return FlowServices(
                    engine: engine, mode: .sdk,
                    loader: PlacementLoader(
                        transport: transport, cdn: FakeCDN(), files: files, context: context, now: { testNow }, log: log
                    ),
                    events: activation.services?.events ?? EventQueue(
                        transport: transport, journal: EventJournal(directory: folder.url), origin: { .test },
                        registerAgain: { [weak activation] in await activation?.registerAgain($0) ?? false },
                        now: { testNow }, log: log
                    ),
                    access: AccessKeeper(
                        transport: transport, files: files, context: context,
                        owned: OwnEntitlements(source: source, othersChains: { await engine.othersChains }),
                        productAccess: { map }, announce: { [weak activation] in activation?.announce($0) },
                        now: { testNow }, log: log, recheckDelays: [0.02, 0.02]
                    ),
                    board: activation.board, products: FakeProducts(), store: FakeStore(), owned: source,
                    appAccountToken: UUID(uuidString: identity.profileId), now: { testNow }, makeUUID: { UUID() }, log: log
                )
            },
            saveProfileId: { id in
                if keychainTakes { saved.withLock { $0.append(id) } }
                return keychainTakes
            },
            makeLog: { _ in log }
        )
    }

    /// The server knows a profile, and shows it and its levels as told.
    func serve(_ profileId: String, user: String? = nil, isPremium: Bool = false, chains: [String] = []) async {
        let view: [String: Any] = [
            "profile_id": profileId, "customer_user_id": user ?? NSNull(), "non_subscriptions": [],
            "subscriptions": chains.map { chain in
                [
                    "original_transaction_id": chain, "product_id": "p.year", "state": "active", "will_renew": true,
                    "current_period_end": "2027-06-01T00:00:00.000Z"
                ] as [String: Any]
            }
        ]
        // A registration's answer and a plain one, both readable by who asks.
        await transport.route("profiles/\(profileId)", [Published.answer(view.merging(["profile": view]) { own, _ in own })])
        await levels(isPremium)
    }

    func levels(_ isPremium: Bool) async {
        await transport.route("access-levels", [Published.answer(["access_levels": [[
            "key": "premium", "active": isPremium, "product_id": "p.year", "store": "apple",
            "expires_at": isPremium ? "2027-06-01T00:00:00.000Z" : NSNull(), "will_renew": isPremium
        ] as [String: Any]]])])
    }

    func identified(as profileId: String) async {
        await transport.route("identify", [Published.answer(["profile_id": profileId, "access_levels": []])])
    }

    func activate() async {
        await transport.route("transactions", [Published.answer(["accepted": history.items.withLock { $0 }.map(\.transactionId), "rejected": []])])
        activation.activate(Apti.Configuration(apiKey: "pub_t_0"))
        await activation.waitUntilIdle()
    }

    func requests(_ path: String) async -> [TransportRequest] {
        await transport.requests.filter { $0.path == path }
    }
}

@MainActor
@Suite("Sign-in and sign-out")
struct SignInTests {
    let other = "11111111-2222-4333-8444-555555555555"
    let year = OwnedProduct(
        productId: "p.year", transactionId: "11", originalId: "10",
        expiresAt: testNow.addingTimeInterval(86_400), isSubscription: true
    )
    let bought = ReportItem(jws: "j", transactionId: "11", environment: .sandbox, originalId: "10")

    @Test("A user nobody knew takes the device's profile, and is named once")
    func taken() async throws {
        let device = DeviceBench()
        await device.serve(testProfileId)
        await device.activate()
        await device.identified(as: testProfileId)

        try await device.activation.identify("u-1")
        try await device.activation.identify("u-1")

        let requests = await device.requests("identify")
        #expect(requests.count == 1)
        #expect(json(try #require(requests.first))["customer_user_id"] as? String == "u-1")
        #expect(requests.first?.profileId == testProfileId)
        #expect(device.activation.profileId == testProfileId)
        #expect(device.saved.withLock { $0 }.isEmpty)
        #expect(device.state.load().signedInUserId == "u-1")
    }

    @Test("A user with a profile gets it, with their access; the device's purchases stay reported once")
    func merged() async throws {
        let device = DeviceBench(history: [bought], owned: [year])
        await device.serve(testProfileId)
        await device.activate()
        await device.serve(other, user: "u-1", isPremium: true, chains: ["10"])
        await device.identified(as: other)

        try await device.activation.identify("u-1")
        await device.activation.waitUntilIdle()

        #expect(device.activation.profileId == other)
        #expect(device.activation.appAccountToken == UUID(uuidString: other))
        #expect(device.saved.withLock { $0 } == [other])
        let registration = try #require(await device.requests("profiles/\(other)").first { $0.method == "POST" })
        #expect(json(registration)["made_by_logout"] == nil)
        #expect(json(registration)["customer_user_id"] == nil)
        #expect(await device.requests("transactions").map(\.profileId) == [testProfileId])
        let services = try #require(device.activation.services)
        #expect(services.appAccountToken == UUID(uuidString: other))
        #expect(try await services.profile().hasAccess(to: "premium"))
    }

    @Test("After a switch the new user has neither the purchases nor the fields of the one before")
    func switched() async throws {
        let device = DeviceBench(history: [bought], owned: [year])
        await device.serve(testProfileId, user: "u-1", isPremium: true, chains: ["10"])
        await device.activate()
        await device.identified(as: testProfileId)
        try await device.activation.identify("u-1")
        device.activation.enqueue { await $0.updateProfile(Apti.ProfileParameters().with(customAttribute: "gold", forKey: "plan")) }
        await device.activation.waitUntilIdle()

        await device.serve(other, user: "u-2")
        await device.identified(as: other)
        try await device.activation.identify("u-2")
        await device.activation.waitUntilIdle()

        let services = try #require(device.activation.services)
        #expect(try await !services.profile().hasAccess(to: "premium"))
        #expect(await device.requests("transactions").allSatisfy { $0.profileId == testProfileId })
        let registration = try #require(await device.requests("profiles/\(other)").first { $0.method == "POST" })
        #expect(json(registration)["custom_attributes"] == nil)

        // Until they restore them: then the purchases are theirs.
        await device.levels(false)
        guard case .restored = await services.restore(handler: nil) else {
            Issue.record("not restored")
            return
        }
        await device.activation.waitUntilIdle()
        #expect(await device.requests("transactions").last?.profileId == other)
        #expect(await services.access.levels().contains(where: \.isActive))
    }

    @Test("The install's integration ids go over to the next profile at a sign-in and a sign-out")
    func integrationIdsGoOver() async throws {
        let device = DeviceBench()
        await device.serve(testProfileId)
        await device.activate()
        device.activation.enqueue { await $0.setIntegrationIdentifiers([.appsflyerId("af-1")]) }
        device.activation.enqueue { await $0.updateProfile(Apti.ProfileParameters().with(customAttribute: "gold", forKey: "plan")) }
        await device.activation.waitUntilIdle()

        await device.serve(other, user: "u-2")
        await device.identified(as: other)
        try await device.activation.identify("u-2")
        await device.activation.waitUntilIdle()
        let signedIn = try #require(await device.requests("profiles/\(other)").first { $0.method == "POST" })
        #expect(json(signedIn)["custom_attributes"] as? [String: String] == ["appsflyer_id": "af-1"])

        try await device.activation.logout()
        await device.activation.waitUntilIdle()
        let fresh = try #require(device.activation.profileId)
        let signedOut = try #require(await device.requests("profiles/\(fresh)").first { $0.method == "POST" })
        #expect(json(signedOut)["custom_attributes"] as? [String: String] == ["appsflyer_id": "af-1"])
        #expect(json(signedOut)["installed_at"] as? String == "2026-01-01T00:00:00Z")
    }

    @Test("A sign-out starts a new profile without access, marked as no install, also at the next launch")
    func logout() async throws {
        let device = DeviceBench(history: [bought], owned: [year])
        await device.serve(testProfileId, user: "u-1", isPremium: true, chains: ["10"])
        await device.activate()
        await device.identified(as: testProfileId)
        try await device.activation.identify("u-1")
        await device.levels(false)

        try await device.activation.logout()
        await device.activation.waitUntilIdle()

        let fresh = try #require(device.activation.profileId)
        #expect(fresh != testProfileId)
        #expect(UUID(uuidString: fresh) != nil)
        #expect(device.saved.withLock { $0 } == [fresh])
        let registration = try #require(await device.requests("profiles/\(fresh)").first { $0.method == "POST" })
        #expect(json(registration)["made_by_logout"] as? Bool == true)
        #expect(json(registration)["installed_at"] as? String == "2026-01-01T00:00:00Z")
        #expect(device.state.load().isMadeByLogout == true)
        #expect(await device.requests("transactions").count == 1)
        await device.serve(fresh)
        #expect(try await #require(device.activation.services).profile().hasAccess(to: "premium") == false)
    }

    @Test("Nobody signed in: a sign-out changes nothing")
    func anonymousLogout() async throws {
        let device = DeviceBench()
        await device.serve(testProfileId)
        await device.activate()
        try await device.activation.logout()
        #expect(device.activation.profileId == testProfileId)
        #expect(device.saved.withLock { $0 }.isEmpty)
    }

    @Test("A sign-in that cannot be done says why and changes nothing")
    func failures() async throws {
        let silent = DeviceBench()
        await silent.serve(testProfileId)
        await #expect(throws: Apti.FlowError.notActivated) { try await silent.activation.identify("u") }
        await silent.activate()
        await #expect(throws: Apti.FlowError.invalidUserId) { try await silent.activation.identify("") }
        await #expect(throws: Apti.FlowError.noAnswer) { try await silent.activation.identify("u") }
        #expect(silent.activation.profileId == testProfileId)

        let locked = DeviceBench(keychainTakes: false)
        await locked.serve(testProfileId)
        await locked.activate()
        await locked.identified(as: other)
        await #expect(throws: Apti.FlowError.notSaved) { try await locked.activation.identify("u") }
        #expect(locked.activation.profileId == testProfileId)
        await locked.activation.waitUntilIdle()
    }

    @Test("StoreKit silent at a sign-out: no answer, and the device keeps its profile and its user")
    func silentStoreKit() async throws {
        let device = DeviceBench(history: [bought], owned: [year], historyWait: 0.1)
        await device.serve(testProfileId, user: "u-1", isPremium: true, chains: ["10"])
        await device.activate()
        await device.identified(as: testProfileId)
        try await device.activation.identify("u-1")
        device.history.delay.withLock { $0 = 1 }

        await #expect(throws: Apti.FlowError.noAnswer) { try await device.activation.logout() }

        #expect(device.activation.profileId == testProfileId)
        #expect(device.saved.withLock { $0 }.isEmpty)
        #expect(device.state.load().signedInUserId == "u-1")
        #expect((device.state.load().othersChains ?? []).isEmpty)

        // Once StoreKit answers, the sign-out leaves the purchases with the user.
        device.history.delay.withLock { $0 = 0 }
        try await device.activation.logout()
        await device.activation.waitUntilIdle()
        let fresh = try #require(device.activation.profileId)
        #expect(fresh != testProfileId)
        #expect(device.saved.withLock { $0 } == [fresh])
        #expect(device.state.load().owner?.profileId == fresh)
        #expect(device.state.load().othersChains == ["10"])
    }

    @Test("A Keychain that refuses the new id leaves the device working on its profile")
    func keychainRefuses() async throws {
        let device = DeviceBench(history: [bought], owned: [year], keychainTakes: false)
        await device.serve(testProfileId, user: "u-1", isPremium: true, chains: ["10"])
        await device.activate()
        await device.identified(as: testProfileId)
        try await device.activation.identify("u-1")

        await #expect(throws: Apti.FlowError.notSaved) { try await device.activation.logout() }

        #expect(device.activation.profileId == testProfileId)
        #expect(device.state.load().owner?.profileId == testProfileId)
        #expect(device.state.load().signedInUserId == "u-1")
        #expect((device.state.load().othersChains ?? []).isEmpty)
        // The engine was not retired: what the app calls next still reaches the server.
        device.activation.enqueue { await $0.updateProfile(Apti.ProfileParameters().with(customAttribute: "gold", forKey: "plan")) }
        await device.activation.waitUntilIdle()
        let sent = await device.requests("profiles/\(testProfileId)").filter { $0.method == "POST" }
        #expect(sent.contains { (json($0)["custom_attributes"] as? [String: Any])?["plan"] as? String == "gold" })
    }

    @Test("A customer user id written by updateProfile is a note: it signs nobody in")
    func notedUserIsNotSignedIn() async throws {
        let device = DeviceBench(history: [bought], owned: [year])
        // The server's view names a user: the app wrote it down with updateProfile.
        await device.serve(testProfileId, user: "noted", isPremium: true, chains: ["10"])
        await device.activate()
        #expect(try await #require(device.activation.services).profile().customerUserId == "noted")

        try await device.activation.logout()
        #expect(device.activation.profileId == testProfileId)
        #expect(device.saved.withLock { $0 }.isEmpty)

        // A sign-in takes the device's profile with its purchases, as the server does.
        await device.serve(other, user: "u-2", isPremium: true, chains: ["10"])
        await device.identified(as: other)
        try await device.activation.identify("u-2")
        await device.activation.waitUntilIdle()
        #expect(device.activation.profileId == other)
        #expect((device.state.load().othersChains ?? []).isEmpty)
    }

    @Test("What the app calls during a change goes to the new profile, and the app hears of it")
    func duringTheChange() async throws {
        let device = DeviceBench()
        let app = NewsReader()
        device.activation.board.delegate = app
        await device.serve(testProfileId)
        await device.activate()
        await device.serve(other, user: "u-1", isPremium: true, chains: ["10"])
        await device.identified(as: other)

        let activation = device.activation
        async let signIn: Void = activation.identify("u-1")
        for index in 0..<200 {
            activation.enqueue { await $0.updateProfile(Apti.ProfileParameters().with(customAttribute: .int(index), forKey: "n")) }
            await Task.yield()
        }
        try await signIn
        activation.enqueue { await $0.updateProfile(Apti.ProfileParameters().with(customAttribute: "last", forKey: "n")) }
        await activation.waitUntilIdle()

        let last = try #require(await device.requests("profiles/\(other)").last { $0.method == "POST" })
        #expect((json(last)["custom_attributes"] as? [String: Any])?["n"] as? String == "last")
        #expect(await eventually { app.profiles.last?.profileId == other && app.premium.last == true })
    }

    @Test("Two sign-ins at once are done one after the other")
    func inTurn() async throws {
        let device = DeviceBench()
        await device.serve(testProfileId)
        await device.activate()
        await device.serve(other)
        await device.transport.route("identify", [
            Published.answer(["profile_id": testProfileId]), Published.answer(["profile_id": other])
        ])
        let activation = device.activation
        async let first: Void = activation.identify("u-1")
        try await Task.sleep(nanoseconds: 1_000_000)
        async let second: Void = activation.identify("u-2")
        _ = try await (first, second)
        #expect(activation.profileId == other)
        #expect(await device.requests("identify").map(\.profileId) == [testProfileId, testProfileId])
        await activation.waitUntilIdle()
    }

    @Test("Services of a left profile hand over to the new ones")
    func handover() async throws {
        let device = DeviceBench()
        await device.serve(testProfileId)
        await device.activate()
        let before = try #require(device.activation.services)
        await device.serve(other)
        await device.identified(as: other)
        try await device.activation.identify("u-1")
        #expect(await before.current.engine.identity.profileId == other)
        #expect(await before.engine.reportPurchase(bought) == false)
        await device.activation.waitUntilIdle()
    }
}

@MainActor
@Suite("A paying user's first launch")
struct FirstLaunchTests {
    let year = OwnedProduct(
        productId: "p.year", transactionId: "11", originalId: "10",
        expiresAt: testNow.addingTimeInterval(86_400), isSubscription: true
    )
    let bought = ReportItem(jws: "j", transactionId: "11", environment: .sandbox, originalId: "10")

    @Test("The app never hears that a paying user has nothing", arguments: [["p.year": "premium"], nil])
    func paying(map: [String: String]?) async throws {
        let device = DeviceBench(history: [bought], owned: [year], map: map)
        let app = NewsReader()
        device.activation.board.delegate = app
        await device.serve(testProfileId)
        await device.levels(false)
        // The server applies the snapshot late: its answer to the report has the purchase.
        let view: [String: Any] = ["subscriptions": [[
            "original_transaction_id": "10", "product_id": "p.year", "state": "active", "current_period_end": "2027-06-01T00:00:00.000Z"
        ]]]
        await device.transport.route("transactions", [Published.answer(["accepted": ["11"], "rejected": [], "profile": view])])
        await device.transport.onSend("transactions") { [device] in await device.levels(true) }
        device.activation.activate(Apti.Configuration(apiKey: "pub_t_0"))

        #expect(try await #require(device.activation.services).profile().hasAccess(to: "premium"))
        await device.activation.waitUntilIdle()
        #expect(await eventually { !app.premium.isEmpty })
        #expect(app.premium.allSatisfy { $0 })
    }

    @Test("Offline with no map the profile is not known, and the app keeps what it had")
    func offline() async throws {
        let device = DeviceBench(history: [bought], owned: [year], map: nil)
        device.activation.activate(Apti.Configuration(apiKey: "pub_t_0"))
        let services = try #require(device.activation.services)
        await #expect(throws: Apti.FlowError.noAnswer) { try await services.profile() }
        await #expect(throws: Apti.FlowError.noAnswer) { try await services.levels() }
    }

    @Test("Offline with the map the purchase opens access")
    func offlineWithMap() async throws {
        let device = DeviceBench(history: [bought], owned: [year])
        device.activation.activate(Apti.Configuration(apiKey: "pub_t_0"))
        let services = try #require(device.activation.services)
        #expect(try await services.levels().contains(where: \.isActive))
    }

    @Test("Many screens asking for the profile at once and in a row cost the server one answer")
    func coalesced() async throws {
        let device = DeviceBench()
        await device.serve(testProfileId)
        await device.activate()
        let services = try #require(device.activation.services)
        let asked = await device.requests("access-levels").count
        for _ in 0..<20 { _ = try await services.profile() }
        #expect(await device.requests("access-levels").count - asked <= 1)
        await services.userChanged()
        #expect(await device.requests("access-levels").count - asked >= 1)
    }

    @Test("A user without purchases is told so by the server's first word")
    func free() async throws {
        let device = DeviceBench()
        let app = NewsReader()
        device.activation.board.delegate = app
        await device.serve(testProfileId)
        await device.activate()
        #expect(try await !#require(device.activation.services).profile().hasAccess(to: "premium"))
        #expect(await eventually { app.premium == [false] })
        #expect(await device.requests("transactions").isEmpty)
    }
}
