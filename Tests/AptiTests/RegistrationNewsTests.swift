import Foundation
import os
import Testing
@testable import Apti

/// A registration goes when it tells the server something new, and says what it changed of what
/// the placements' audiences read.
@Suite struct RegistrationNewsTests {
    @Test("A registration with nothing new for the server is not sent")
    func nothingNew() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport, device: FixedDeviceFacts(delay: 0.2))
        await engine.start()
        // While the launch's registration reads the device, the app sets an attribute: it goes with it.
        try await Task.sleep(for: .milliseconds(50))
        await engine.updateProfile(Apti.ProfileParameters().with(customAttribute: 1, forKey: "k"))
        await engine.waitUntilIdle()

        let requests = await transport.requests
        #expect(requests.count == 1)
        #expect(json(try #require(requests.first))["custom_attributes"] as? [String: Int] == ["k": 1])
    }

    @Test("An AppTransaction late for the first registration makes the next one no news")
    func lateInstallDate() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport: transport, install: FixedInstallFacts(delay: 0.3), installFactsWait: 0.05)
        await engine.start()
        await engine.waitUntilIdle()
        try await Task.sleep(for: .milliseconds(500))

        await engine.scheduleRegistration()
        await engine.waitUntilIdle()
        #expect(await transport.requests.count == 1)
    }

    @Test("Each delivered registration says what it changed of what audiences read")
    func audienceChanges() async {
        let changes = OSAllocatedUnfairLock<[AudienceChange]>(initialState: [])
        let engine = makeEngine()
        await engine.setAnswerHandlers(profile: { _, change in changes.withLock { $0.append(change) } }, transactions: { _, _ in })
        await engine.start()
        await engine.waitUntilIdle()
        await engine.updateAttribution(Apti.Attribution(source: "appsflyer", network: "Facebook Ads"))
        await engine.waitUntilIdle()
        await engine.updateProfile(Apti.ProfileParameters().with(customAttribute: "gold", forKey: "plan"))
        await engine.waitUntilIdle()
        await engine.updateProfile(Apti.ProfileParameters().with(customAttribute: "x", forKey: "tier").removingCustomAttribute(forKey: "plan"))
        await engine.waitUntilIdle()
        await engine.updateProfile(Apti.ProfileParameters().with(customerUserId: "u1"))
        await engine.waitUntilIdle()

        #expect(changes.withLock { $0 } == [.everything, .none, .custom(["plan"]), .custom(["plan", "tier"]), .everything])
    }

    @Test("At the next launch the attributes the server holds are known: a new one changes only itself")
    func nextLaunch() async {
        let store = MemoryStateStore()
        let first = makeEngine(store: store)
        await first.start()
        await first.updateProfile(Apti.ProfileParameters().with(customAttribute: "gold", forKey: "plan"))
        await first.waitUntilIdle()

        let changes = OSAllocatedUnfairLock<[AudienceChange]>(initialState: [])
        let next = makeEngine(store: store)
        await next.setAnswerHandlers(profile: { _, change in changes.withLock { $0.append(change) } }, transactions: { _, _ in })
        await next.start()
        await next.waitUntilIdle()
        await next.updateProfile(Apti.ProfileParameters().with(customAttribute: "x", forKey: "tier"))
        await next.waitUntilIdle()

        #expect(changes.withLock { $0 } == [.everything, .custom(["tier"])])
    }
}
