import Foundation
import os
import Testing
@testable import Apti

@MainActor
@Suite("Sending events")
struct EventQueueTests {
    let folder = TemporaryFolder()
    let transport = RoutedTransport()
    let clock = TestClock()

    func queue(
        origin: QueuedEvent.Origin = .test, registerAgain: @escaping @Sendable (String) async -> Bool? = { _ in false },
        log: Log = Log(level: .none)
    ) -> EventQueue {
        EventQueue(
            transport: transport, journal: EventJournal(directory: folder.url), origin: { origin },
            registerAgain: registerAgain, now: { [clock] in clock.now }, log: log,
            settings: EventQueue.Settings(gatherTime: 0.02, retryInterval: 0.05)
        )
    }

    func event(_ name: String, at date: Date = testNow, properties: [String: Apti.AttributeValue] = [:]) -> SDKEvent {
        SDKEvent(id: UUID(), occurredAt: date, name: name, properties: properties)
    }

    func accepted(_ rejected: [[String: Any]] = []) -> TransportResult {
        Published.answer(["accepted": 1, "rejected": rejected])
    }

    func batches() async throws -> [[String]] {
        try await transport.requests.map { request in
            let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
            return (body["events"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        }
    }

    @Test("Events that come together go in one request, in order, with no idempotency key")
    func batch() async throws {
        await transport.route("events", [accepted()])
        let queue = queue()
        (1...5).forEach { queue.send(event("e\($0)")) }
        #expect(await eventually { await transport.count("events") == 1 })
        #expect(await eventually { await queue.pendingCount == 0 })
        #expect(try await batches() == [["e1", "e2", "e3", "e4", "e5"]])
        let request = try #require(await transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.idempotencyKey == nil)
        #expect(request.sender == QueuedEvent.Origin.test.sender)
    }

    @Test("More than a hundred go in several requests")
    func many() async throws {
        await transport.route("events", [accepted()])
        let queue = queue()
        (1...230).forEach { queue.send(event("e\($0)")) }
        #expect(await eventually { await transport.count("events") >= 3 })
        #expect(await eventually { await queue.pendingCount == 0 })
        let batches = try await batches()
        #expect(batches.allSatisfy { $0.count <= 100 })
        #expect(batches.flatMap { $0 } == (1...230).map { "e\($0)" })
    }

    @Test("Without a network the same events go again later, with the same ids", arguments: [
        TransportResult.network, .http(status: 503, body: Data(), retryAfter: nil), .http(status: 500, body: Data(), retryAfter: nil)
    ])
    func retried(failure: TransportResult) async throws {
        await transport.route("events", [failure, accepted()])
        let queue = queue()
        queue.send(event("a"))
        #expect(await eventually { await transport.count("events") == 2 })
        #expect(await eventually { await queue.pendingCount == 0 })
        let bodies = await transport.requests.map(\.body)
        #expect(bodies[0] == bodies[1])
    }

    @Test("What was not sent goes after a relaunch, under the versions of its own time")
    func relaunch() async throws {
        await transport.route("events", [.network])
        let first = queue(origin: QueuedEvent.Origin(
            profileId: testProfileId, environment: .sandbox,
            sender: TransportRequest.Sender(sdkVersion: "0.3.0", appVersion: "1.0")
        ))
        first.send(event("old"))
        #expect(await eventually { await transport.count("events") >= 1 })
        let sentBefore = await transport.requests.count

        await transport.route("events", [accepted()])
        let second = queue()
        await second.flush()
        second.send(event("new"))
        #expect(await eventually { await transport.requests.count >= sentBefore + 2 })
        #expect(await eventually { await second.pendingCount == 0 })
        let versions = await transport.requests.suffix(2).map { $0.sender?.appVersion }
        #expect(versions.contains("1.0"))
        #expect(versions.contains("1.2"))
    }

    @Test("Refused events are not sent again")
    func rejected() async throws {
        await transport.route("events", [accepted([["index": 0, "reason": "unknown_name"]])])
        let queue = queue()
        queue.send(event("a"))
        #expect(await eventually { await queue.pendingCount == 0 })
        try await Task.sleep(for: .milliseconds(120))
        #expect(await transport.count("events") == 1)
    }

    @Test("Events of a profile the server does not know go once it is registered again")
    func unknownProfile() async throws {
        let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
        await transport.route("events", [http(404, code: "profile_not_found"), accepted()])
        let queue = queue(registerAgain: { id in asked.withLock { $0.append(id) }; return true })
        queue.send(event("a"))
        #expect(await eventually { await transport.count("events") == 2 })
        #expect(await eventually { await queue.pendingCount == 0 })
        #expect(try await batches() == [["a"], ["a"]])
        #expect(asked.withLock { $0 } == [QueuedEvent.Origin.test.profileId])
    }

    @Test("Events of a profile the device has left are dropped when the server does not know it")
    func leftProfile() async throws {
        await transport.route("events", [http(404, code: "profile_not_found")])
        let queue = queue(registerAgain: { _ in nil })
        queue.send(event("a"))
        #expect(await eventually { await transport.count("events") == 1 })
        #expect(await eventually { await queue.pendingCount == 0 })
        try await Task.sleep(for: .milliseconds(120))
        #expect(await transport.count("events") == 1)
    }

    @Test("A refused key stops the sending, and the events stay for the next launch")
    func unauthorized() async throws {
        await transport.route("events", [.http(status: 401, body: Data(), retryAfter: nil)])
        let queue = queue()
        queue.send(event("a"))
        #expect(await eventually { await transport.count("events") == 1 })
        queue.send(event("b"))
        try await Task.sleep(for: .milliseconds(120))
        #expect(await transport.count("events") == 1)
        #expect(EventJournal(directory: folder.url).load().count == 2)
    }

    @Test("Events older than the server takes are dropped")
    func old() async throws {
        await transport.route("events", [accepted()])
        let queue = queue()
        queue.send(event("ancient", at: testNow.addingTimeInterval(-31 * 86_400)))
        queue.send(event("recent"))
        #expect(await eventually { await transport.count("events") == 1 })
        #expect(await eventually { await queue.pendingCount == 0 })
        #expect(try await batches() == [["recent"]])
    }

    @Test("Answers too large for one event give way to the rest of it")
    func large() throws {
        var properties: [String: Apti.AttributeValue] = ["ended_by": .string("next"), "presentation_id": .string("p")]
        for index in 0..<60 { properties["var.a\(index)"] = .string(String(repeating: "x", count: 100)) }
        let event = event("flow_completed", properties: properties)
        #expect(event.properties.count <= 50)
        #expect(event.properties["ended_by"] == .string("next"))
        #expect(event.properties["presentation_id"] == .string("p"))
        #expect(try JSONEncoder().encode(event.properties).count <= 4_096)
        #expect(event.properties.count > 20)
    }

    @Test("Times go with their offset")
    func timestamp() {
        #expect(SDKEvent.timestamp(testNow) == "2027-01-15T08:00:00.000Z")
        #expect(SDKEvent.date("2027-01-15T08:00:00.000Z") == testNow)
    }
}
