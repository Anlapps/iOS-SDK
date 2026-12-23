import Foundation
import os
import Testing
@testable import Apti

@MainActor
@Suite("Access levels")
struct AccessTests {
    let folder = TemporaryFolder()
    let transport = RoutedTransport()
    let clock = TestClock()
    let owned = FakeOwned()
    let year = OwnedProduct(
        productId: "p.year", transactionId: "11", originalId: "10",
        expiresAt: testNow.addingTimeInterval(86_400), isSubscription: true
    )

    let told = Told()

    func keeper(
        map: [String: String]? = ["p.year": "premium"], registerAgain: @escaping @Sendable () async -> Bool = { true }
    ) -> AccessKeeper {
        AccessKeeper(
            transport: transport, files: FlowFiles(directory: folder.url),
            context: LoaderEnvironment(
                profileId: testProfileId, apiKey: "pub_t_0", environment: { .sandbox },
                awaitRegistration: { true }, registerAgain: registerAgain
            ),
            owned: owned, productAccess: { map }, announce: { [told] in told.add($0) },
            now: { [clock] in clock.now }, log: Log(level: .none), recheckDelays: [0.02, 0.02, 0.02]
        )
    }

    func levels(active: Bool, expires: String? = nil, etag: String? = "\"1\"") -> TransportResult {
        .http(status: 200, body: Published.json(["access_levels": [[
            "key": "premium", "active": active, "expires_at": expires ?? NSNull(), "will_renew": true,
            "product_id": "p.year", "store": "apple"
        ] as [String: Any]]]), retryAfter: nil, etag: etag)
    }

    func view(product: String, end: String, state: String = "active", user: String? = nil) -> [String: Any] {
        [
            "customer_user_id": user ?? NSNull(),
            "subscriptions": [[
                "original_transaction_id": "10", "product_id": product, "state": state, "will_renew": true,
                "started_at": "2026-12-01T00:00:00.000Z", "current_period_end": end, "environment": "Sandbox"
            ] as [String: Any]],
            "non_subscriptions": [["transaction_id": "7", "product_id": "p.pack", "purchased_at": "2026-11-01T00:00:00.000Z", "refunded": true] as [String: Any]]
        ]
    }

    var profilePath: String { "profiles/\(testProfileId)" }
    /// The end of `year`, as the server writes it.
    let yearEnd = "2027-01-16T08:00:00.000Z"

    func isPremium(_ keeper: AccessKeeper) async -> Bool {
        await keeper.levels().contains { $0.id == "premium" && $0.isActive }
    }

    @Test("The server's answer decides, and an unchanged one costs a 304")
    func server() async throws {
        await transport.route("access-levels", [levels(active: true, expires: "2027-02-01T00:00:00.000Z"), .http(status: 304, body: Data(), retryAfter: nil)])
        let keeper = keeper()
        #expect(await keeper.refresh())
        #expect(await isPremium(keeper))
        #expect(await keeper.levels().first?.expiresAt != nil)
        #expect(await keeper.refresh())
        #expect(await isPremium(keeper))
        #expect(await transport.requests.filter { $0.path == "access-levels" }.map(\.ifNoneMatch) == [nil, "\"1\""])
    }

    @Test("A purchase opens access at once, and stays open until the server has seen it")
    func grant() async throws {
        await transport.route("access-levels", [levels(active: false)])
        let keeper = keeper()
        #expect(await keeper.grant(year))
        await keeper.refresh()
        #expect(await isPremium(keeper))

        // The view lists the chain with the old period: the purchase is not applied yet.
        let stale = Published.json(["profile": view(product: "p.year", end: "2026-12-01T00:00:00.000Z")])
        await transport.route("profiles/\(testProfileId)", [.network])
        await keeper.handle(answer: stale, refused: [])
        #expect(await isPremium(keeper))

        // Then it is, and the server's word takes over, also when it is no.
        await transport.route("profiles/\(testProfileId)", [
            Published.answer(view(product: "p.year", end: "2027-01-16T08:00:00.000Z"))
        ])
        #expect(await eventually { await !isPremium(keeper) })
    }

    @Test("A product the manifest does not name opens nothing on the device")
    func unnamed() async {
        #expect(await !keeper(map: [:]).grant(year))
        #expect(await !keeper(map: nil).grant(year))
    }

    @Test("A purchase the server refused gives nothing any more")
    func refused() async {
        await transport.route("access-levels", [levels(active: false)])
        let keeper = keeper()
        await keeper.grant(year)
        await keeper.handle(answer: nil, refused: ["11"])
        #expect(await !isPremium(keeper))
    }

    @Test("A grant ends when its period does, and when StoreKit revokes it")
    func grantEnds() async {
        await transport.route("access-levels", [levels(active: false)])
        let keeper = keeper()
        await keeper.refresh()
        await keeper.grant(year)
        #expect(await isPremium(keeper))
        owned.revoked.withLock { _ = $0.insert("11") }
        #expect(await !isPremium(keeper))
        owned.revoked.withLock { $0 = [] }
        clock.advance(86_401)
        #expect(await !isPremium(keeper))
    }

    @Test("Offline the last answer stands until its end, then StoreKit's entitlements decide")
    func offline() async {
        await transport.route("access-levels", [levels(active: true, expires: "2027-01-15T09:00:00.000Z")])
        await keeper().refresh()
        await transport.route("access-levels", [.network])

        let relaunched = keeper()
        await relaunched.refresh()
        #expect(await isPremium(relaunched))
        clock.advance(3_601)
        #expect(await !isPremium(relaunched))
        owned.owned.withLock { $0 = [year] }
        #expect(await isPremium(relaunched))
        #expect(await !isPremium(keeper(map: nil)))
    }

    @Test("A restore without the App Store's entitlements finds nothing; with a named one it opens access")
    func restore() async throws {
        let nothing = ServicesBench(mode: .sdk)
        guard case .nothingToRestore = await nothing.services.restore(handler: nil) else {
            Issue.record("not nothing")
            return
        }
        let named = ServicesBench(mode: .sdk, owned: FakeOwned([year]), productAccess: ["p.year": "premium"])
        guard case .restored = await named.services.restore(handler: nil) else {
            Issue.record("not restored")
            return
        }
        #expect(await named.services.access.levels().contains(where: \.isActive))
    }

    @Test("A restore of products the device does not know waits for the server's word", arguments: [true, false])
    func restoreByServer(active: Bool) async throws {
        await transport.route("access-levels", [levels(active: active)])
        let bench = ServicesBench(mode: .sdk, transport: transport, owned: FakeOwned([year]))
        let outcome = await bench.services.restore(handler: nil)
        switch outcome {
        case .restored: #expect(active)
        case .nothingToRestore: #expect(!active)
        default: Issue.record("no answer")
        }
    }

    @Test("No answer from the server is a failed restore, and so is a failed sync")
    func restoreFails() async throws {
        let silent = ServicesBench(mode: .sdk, owned: FakeOwned([year]))
        guard case .failed = await silent.services.restore(handler: nil) else {
            Issue.record("not failed")
            return
        }
        let failing = ServicesBench(mode: .sdk, store: FakeStore(syncError: TestError()))
        guard case .failed(let error) = await failing.services.restore(handler: nil) else {
            Issue.record("not failed")
            return
        }
        #expect(error is TestError)
    }

    @Test("Another profile's levels are not this one's")
    func otherProfile() async {
        await transport.route("access-levels", [levels(active: true)])
        await keeper().refresh()
        let other = AccessKeeper(
            transport: transport, files: FlowFiles(directory: folder.url),
            context: LoaderEnvironment(
                profileId: "other", apiKey: "pub_t_0", environment: { .sandbox },
                awaitRegistration: { true }, registerAgain: { true }
            ),
            owned: owned, productAccess: { nil }, now: { testNow }, log: Log(level: .none)
        )
        #expect(await other.levels().isEmpty)
    }

    // MARK: The profile

    @Test("The profile has the subscriptions, the one-time purchases and the user, and the level tells a trial")
    func profile() async throws {
        await transport.route("access-levels", [levels(active: true, expires: yearEnd)])
        await transport.route(profilePath, [Published.answer(view(product: "p.year", end: yearEnd, state: "trial", user: "u-1"))])
        let keeper = keeper()
        await keeper.refresh()

        let profile = await keeper.profile()
        #expect(profile.profileId == testProfileId)
        #expect(profile.customerUserId == "u-1")
        #expect(profile.hasAccess(to: "premium"))
        #expect(!profile.hasAccess(to: "other"))
        let level = try #require(profile.accessLevels["premium"])
        #expect(level.isTrial)
        #expect(!level.isInGracePeriod)
        #expect(!level.isLifetime)
        let subscription = try #require(profile.subscriptions.first)
        #expect(subscription.id == "10")
        #expect(subscription.state == .trial)
        #expect(subscription.willRenew)
        #expect(subscription.isSandbox)
        #expect(subscription.expiresAt == WireDate.parse(yearEnd))
        #expect(profile.oneTimePurchases == [Apti.OneTimePurchase(
            id: "7", productId: "p.pack", purchasedAt: WireDate.parse("2026-11-01T00:00:00Z"), isRefunded: true
        )])
    }

    @Test("A level without an end that does not renew is for life; a renewing one is not")
    func lifetime() {
        #expect(Apti.AccessLevel(id: "a", isActive: true).isLifetime)
        #expect(!Apti.AccessLevel(id: "a", isActive: true, willRenew: true).isLifetime)
        #expect(!Apti.AccessLevel(id: "a", isActive: false).isLifetime)
    }

    @Test("In a grace period with a past end the server's word stands for a day, then StoreKit's")
    func grace() async throws {
        let past = "2027-01-15T07:00:00.000Z"
        await transport.route("access-levels", [levels(active: true, expires: past), .network])
        await transport.route(profilePath, [Published.answer(view(product: "p.year", end: past, state: "grace"))])
        let keeper = keeper()
        await keeper.refresh()
        #expect(await keeper.levels().first?.isActive == true)
        #expect(await keeper.levels().first?.isInGracePeriod == true)
        clock.advance(86_401)
        #expect(await keeper.levels().first?.isActive == false)
    }

    @Test("The profile outlives a relaunch without a network")
    func storedProfile() async throws {
        await transport.route("access-levels", [levels(active: true, expires: yearEnd)])
        await transport.route(profilePath, [Published.answer(view(product: "p.year", end: yearEnd, state: "trial"))])
        await keeper().refresh()
        await transport.route("access-levels", [.network])
        await transport.route(profilePath, [.network])

        let relaunched = keeper()
        await relaunched.refresh()
        #expect(await relaunched.isCertain())
        #expect(await relaunched.levels().first?.isTrial == true)
        #expect(await relaunched.profile().subscriptions.count == 1)
    }

    // MARK: What was paid for before

    @Test("A purchase the server has not seen opens access by the map, until the server has seen it")
    func adopts() async throws {
        owned.owned.withLock { $0 = [year] }
        await transport.route("access-levels", [levels(active: false)])
        await transport.route(profilePath, [Published.answer(["subscriptions": [], "non_subscriptions": []])])
        let keeper = keeper()
        await keeper.refresh()
        await keeper.adoptUnseen()
        #expect(await isPremium(keeper))

        await keeper.handle(answer: Published.json(["profile": view(product: "p.year", end: yearEnd)]), refused: [])
        #expect(await !isPremium(keeper))
        await keeper.adoptUnseen()
        #expect(await !isPremium(keeper))
    }

    @Test("A refused purchase is not adopted again, also after a relaunch")
    func refusedStaysOut() async {
        owned.owned.withLock { $0 = [year] }
        await transport.route("access-levels", [levels(active: false)])
        let first = keeper()
        await first.adoptUnseen()
        await first.handle(answer: nil, refused: ["11"])
        let relaunched = keeper()
        await relaunched.adoptUnseen()
        #expect(await !isPremium(relaunched))
        await transport.route("access-levels", [.network])
        await relaunched.refresh()
        #expect(await !isPremium(relaunched))
    }

    @Test("Without a map nothing is told about a paying user until the server has seen the purchase")
    func holdsTheNews() async throws {
        owned.owned.withLock { $0 = [year] }
        await transport.route("access-levels", [levels(active: false), levels(active: true, expires: yearEnd)])
        let keeper = keeper(map: nil)
        await keeper.refresh()
        #expect(await !keeper.isCertain())
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(told.all.isEmpty)

        await keeper.handle(answer: Published.json(["profile": view(product: "p.year", end: yearEnd)]), refused: [])
        #expect(await keeper.isCertain())
        #expect(await eventually { !told.all.isEmpty })
        #expect(told.all.allSatisfy { $0.hasAccess(to: "premium") })
    }

    @Test("A purchase the server never lists is given up on after the last look")
    func givesUp() async throws {
        owned.owned.withLock { $0 = [year] }
        await transport.route("access-levels", [levels(active: false)])
        let keeper = keeper(map: nil)
        await keeper.handle(answer: Published.json(["profile": ["subscriptions": []]]), refused: [])
        #expect(await !keeper.isCertain())
        #expect(await eventually { await keeper.isCertain() })
        #expect(await !isPremium(keeper))
    }

    @Test("Nothing is certain about a new profile the server has not answered for")
    func unknown() async {
        await transport.route("access-levels", [.network])
        let keeper = keeper()
        await keeper.refresh()
        #expect(await !keeper.isCertain())
        await keeper.grant(year)
        #expect(await keeper.isCertain())
    }

    @Test("A purchase of StoreKit testing in Xcode lasts as long as StoreKit has it")
    func localPurchase() async {
        let local = OwnedProduct(
            productId: "p.year", transactionId: "1", originalId: "1", expiresAt: nil, isSubscription: false, isLocal: true
        )
        owned.owned.withLock { $0 = [local] }
        await transport.route("access-levels", [levels(active: false)])
        let keeper = keeper()
        await keeper.grant(local)
        await keeper.refresh()
        #expect(await isPremium(keeper))
        owned.owned.withLock { $0 = [] }
        await keeper.refresh()
        #expect(await !isPremium(keeper))
    }

    @Test("A renewal the server has not seen takes the place of the trial before it")
    func renewedTrial() async {
        await transport.route("access-levels", [.network])
        let keeper = keeper()
        let trial = OwnedProduct(
            productId: "p.year", transactionId: "11", originalId: "11",
            expiresAt: clock.now.addingTimeInterval(100), isSubscription: true, isTrial: true
        )
        let paid = OwnedProduct(
            productId: "p.year", transactionId: "12", originalId: "11",
            expiresAt: clock.now.addingTimeInterval(1000), isSubscription: true
        )
        for order in [[trial, paid], [paid, trial]] {
            for purchase in order { await keeper.grant(purchase) }
            #expect(await keeper.levels().first?.isTrial == false)
            #expect(await keeper.levels().first?.expiresAt == paid.expiresAt)
        }
    }

    // MARK: The news

    @Test("Each change is told once, in order: a purchase, then its refund")
    func news() async throws {
        await transport.route("access-levels", [levels(active: false)])
        let board = ProfileBoard()
        let app = NewsReader()
        board.delegate = app
        let keeper = AccessKeeper(
            transport: transport, files: FlowFiles(directory: folder.url),
            context: LoaderEnvironment(
                profileId: testProfileId, apiKey: "pub_t_0", environment: { .sandbox },
                awaitRegistration: { true }, registerAgain: { true }
            ),
            owned: owned, productAccess: { ["p.year": "premium"] }, announce: { board.post($0) },
            now: { [clock] in clock.now }, log: Log(level: .none)
        )
        await keeper.refresh()
        #expect(await eventually { app.premium == [false] })
        await keeper.refresh()
        await keeper.grant(year)
        #expect(await eventually { app.premium == [false, true] })
        await keeper.revoke(year)
        #expect(await eventually { app.premium == [false, true, false] })

        // A delegate that comes later gets the profile as it is.
        let late = NewsReader()
        board.delegate = late
        #expect(await eventually { late.premium == [false] })
        #expect(app.premium.count == 3)
    }

    @Test("When a level ends the server is asked again, and a renewal keeps the access open")
    func ending() async throws {
        let soon = clock.now.addingTimeInterval(0.05).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        await transport.route("access-levels", [levels(active: true, expires: soon), levels(active: true, expires: yearEnd)])
        let keeper = keeper()
        await keeper.refresh()
        #expect(await transport.count("access-levels") == 1)
        // The end is watched for from here on.
        #expect(await eventually { !self.told.all.isEmpty })
        clock.advance(0.06)
        for _ in 0..<150 where await transport.count("access-levels") < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(await transport.count("access-levels") == 2)
        #expect(await isPremium(keeper))
    }

    @Test("A profile the server does not know is registered again once, and the answer after it counts")
    func unknownProfile() async {
        let registered = OSAllocatedUnfairLock(initialState: 0)
        await transport.route(profilePath, [http(404, code: "profile_not_found"), Published.answer(view(product: "p.year", end: yearEnd))])
        await transport.route("access-levels", [http(404, code: "profile_not_found"), levels(active: true, expires: yearEnd)])
        let keeper = keeper(registerAgain: { registered.withLock { $0 += 1 }; return true })

        #expect(await keeper.refresh())
        #expect(await isPremium(keeper))
        #expect(await keeper.profile().subscriptions.count == 1)
        #expect(registered.withLock { $0 } == 2)
        #expect(await transport.count(profilePath) == 2)
        #expect(await transport.count("access-levels") == 2)

        // Still unknown after that: one more try, not a loop.
        await transport.route("access-levels", [http(404, code: "profile_not_found")])
        #expect(await !keeper.refresh())
        #expect(await transport.count("access-levels") == 4)
    }

    @Test("A replaced profile's keeper writes and tells nothing more")
    func stopped() async throws {
        await transport.route("access-levels", [levels(active: true, expires: yearEnd)])
        let keeper = keeper()
        await keeper.stop()
        await keeper.refresh()
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(told.all.isEmpty)
        await transport.route("access-levels", [.network])
        #expect(await self.keeper().levels().isEmpty)
    }
}

/// What a keeper told.
final class Told: Sendable {
    let profiles = OSAllocatedUnfairLock<[Apti.Profile]>(initialState: [])
    var all: [Apti.Profile] { profiles.withLock { $0 } }
    func add(_ profile: Apti.Profile) { profiles.withLock { $0.append(profile) } }
}

/// An app that listens to the profile.
@MainActor
final class NewsReader: AptiDelegate {
    var profiles: [Apti.Profile] = []
    var premium: [Bool] { profiles.map { $0.hasAccess(to: "premium") } }
    func didLoadLatestProfile(_ profile: Apti.Profile) { profiles.append(profile) }
}
