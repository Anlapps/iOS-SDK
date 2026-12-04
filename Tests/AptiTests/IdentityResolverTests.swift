import Foundation
import os
import Security
import Testing
@testable import Apti

/// Counts calls from any thread.
final class CallCounter: Sendable {
    let hits = OSAllocatedUnfairLock(initialState: 0)

    var count: Int {
        hits.withLock { $0 }
    }

    func hit() {
        hits.withLock { $0 += 1 }
    }
}

/// An in-memory Keychain with scripted failures.
final class FakeKeychain: KeychainStoring, Sendable {
    struct Contents: Sendable {
        var items: [String: String]
        let readOverride: [String: KeychainReadResult]
        let writeStatus: OSStatus
        var writes: [(account: String, value: String)] = []
    }

    let contents: OSAllocatedUnfairLock<Contents>

    init(items: [String: String] = [:], readOverride: [String: KeychainReadResult] = [:], writeStatus: OSStatus = errSecSuccess) {
        contents = OSAllocatedUnfairLock(initialState: Contents(items: items, readOverride: readOverride, writeStatus: writeStatus))
    }

    var items: [String: String] {
        contents.withLock { $0.items }
    }

    var writes: [(account: String, value: String)] {
        contents.withLock { $0.writes }
    }

    func read(account: String) -> KeychainReadResult {
        contents.withLock { contents in
            if let scripted = contents.readOverride[account] { return scripted }
            return contents.items[account].map { .found($0) } ?? .notFound
        }
    }

    func write(_ value: String, account: String) -> OSStatus {
        contents.withLock { contents in
            contents.writes.append((account, value))
            if contents.writeStatus == errSecSuccess { contents.items[account] = value }
            return contents.writeStatus
        }
    }
}

@Suite struct IdentityResolverTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let storedId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    let existingId = "0F8B7A1C-2E44-4C6E-9B32-6F5D2A1E77C0"
    let generatedId = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

    func resolver(_ keychain: FakeKeychain) -> IdentityResolver {
        let now = self.now
        let generated = generatedId
        return IdentityResolver(keychain: keychain, now: { now }, makeId: { generated })
    }

    @Test func storedIdWinsOverExisting() {
        let keychain = FakeKeychain(items: ["profile-id": storedId, "first-seen": "2026-01-02T03:04:05Z"])
        let calls = CallCounter()
        let existing = existingId
        let result = resolver(keychain).resolve(existingProfileId: { calls.hit(); return .id(existing) })
        guard case .resolved(let identity) = result else { Issue.record("not resolved"); return }
        #expect(identity.profileId == storedId)
        #expect(keychain.writes.isEmpty)
        #expect(calls.count == 0)
    }

    @Test func existingAdoptedWhenNothingStored() {
        let keychain = FakeKeychain()
        let existing = existingId
        let result = resolver(keychain).resolve(existingProfileId: { .id(existing) })
        guard case .resolved(let identity) = result else { Issue.record("not resolved"); return }
        #expect(identity.profileId == "0f8b7a1c-2e44-4c6e-9b32-6f5d2a1e77c0")
        #expect(keychain.items["profile-id"] == "0f8b7a1c-2e44-4c6e-9b32-6f5d2a1e77c0")
    }

    @Test func garbageStoredReplacedByExisting() {
        let keychain = FakeKeychain(items: ["profile-id": "garbage"])
        let existing = existingId
        let result = resolver(keychain).resolve(existingProfileId: { .id(existing) })
        guard case .resolved(let identity) = result else { Issue.record("not resolved"); return }
        #expect(identity.profileId == "0f8b7a1c-2e44-4c6e-9b32-6f5d2a1e77c0")
        #expect(keychain.items["profile-id"] == "0f8b7a1c-2e44-4c6e-9b32-6f5d2a1e77c0")
    }

    @Test func invalidExistingIgnored() {
        let keychain = FakeKeychain()
        let result = resolver(keychain).resolve(existingProfileId: { .id("abc") })
        guard case .resolved(let identity) = result else { Issue.record("not resolved"); return }
        #expect(identity.profileId == generatedId)
        #expect(keychain.items["profile-id"] == generatedId)
    }

    @Test func newIdWhenNothing() {
        let keychain = FakeKeychain()
        let result = resolver(keychain).resolve(existingProfileId: nil)
        guard case .resolved(let identity) = result else { Issue.record("not resolved"); return }
        #expect(identity.profileId == generatedId)

        let absent = FakeKeychain()
        guard case .resolved(let other) = resolver(absent).resolve(existingProfileId: { .absent }) else {
            Issue.record("not resolved"); return
        }
        #expect(other.profileId == generatedId)
    }

    @Test func unreadableExistingWaits() {
        let keychain = FakeKeychain()
        #expect(resolver(keychain).resolve(existingProfileId: { .unreadable }) == .unavailable)
        #expect(keychain.writes.isEmpty)

        let existing = existingId
        guard case .resolved(let identity) = resolver(keychain).resolve(existingProfileId: { .id(existing) }) else {
            Issue.record("not resolved"); return
        }
        #expect(identity.profileId == "0f8b7a1c-2e44-4c6e-9b32-6f5d2a1e77c0")
    }

    @Test func keychainItemStatusMapping() {
        #expect(Apti.ExistingProfileId.from(status: errSecSuccess, data: Data("abc".utf8)) == .id("abc"))
        #expect(Apti.ExistingProfileId.from(status: errSecItemNotFound, data: nil) == .absent)
        #expect(Apti.ExistingProfileId.from(status: errSecInteractionNotAllowed, data: nil) == .unreadable)
        #expect(Apti.ExistingProfileId.from(status: errSecSuccess, data: nil) == .absent)
    }

    @Test func unavailableNeverCreates() {
        let keychain = FakeKeychain(readOverride: ["profile-id": .unavailable(errSecInteractionNotAllowed)])
        let existing = existingId
        let result = resolver(keychain).resolve(existingProfileId: { .id(existing) })
        #expect(result == .unavailable)
        #expect(keychain.writes.isEmpty)
    }

    @Test func failedWriteIsUnavailable() {
        let keychain = FakeKeychain(writeStatus: errSecMissingEntitlement)
        let result = resolver(keychain).resolve(existingProfileId: nil)
        #expect(result == .unavailable)
    }

    @Test func firstSeenStoredOnce() throws {
        let fresh = FakeKeychain(items: ["profile-id": storedId])
        guard case .resolved(let first) = resolver(fresh).resolve(existingProfileId: nil) else {
            Issue.record("not resolved"); return
        }
        #expect(first.firstSeen == now)
        #expect(fresh.items["first-seen"] == "2027-01-15T08:00:00Z")

        let stored = FakeKeychain(items: ["profile-id": storedId, "first-seen": "2026-01-02T03:04:05Z"])
        guard case .resolved(let second) = resolver(stored).resolve(existingProfileId: nil) else {
            Issue.record("not resolved"); return
        }
        #expect(second.firstSeen == Date(timeIntervalSince1970: 1_767_323_045))

        let garbage = FakeKeychain(items: ["profile-id": storedId, "first-seen": "yesterday"])
        guard case .resolved(let third) = resolver(garbage).resolve(existingProfileId: nil) else {
            Issue.record("not resolved"); return
        }
        #expect(third.firstSeen == now)
        #expect(garbage.items["first-seen"] == "2027-01-15T08:00:00Z")
    }

    @Test func firstSeenUnavailableIsUnavailable() {
        let keychain = FakeKeychain(
            items: ["profile-id": storedId],
            readOverride: ["first-seen": .unavailable(errSecInteractionNotAllowed)]
        )
        #expect(resolver(keychain).resolve(existingProfileId: nil) == .unavailable)
    }

    @Test func serviceName() {
        #expect(KeychainContract.service(bundleIdentifier: "com.a.b") == "com.a.b.apti")
        #expect(KeychainContract.service(bundleIdentifier: nil) == "apti")
        #expect(KeychainContract.profileIdAccount == "profile-id")
        #expect(KeychainContract.firstSeenAccount == "first-seen")
    }

    #if os(iOS)
    /// A Swift package's test bundle on the simulator has no Keychain entitlement
    /// (`errSecMissingEntitlement`). There it proves the real Security error makes
    /// the resolver give up instead of making an id; with an entitlement it checks
    /// the round trip. The full round trip is checked in the pilot app.
    @Test func systemKeychainRoundTrip() {
        let keychain = SystemKeychain(service: "apti.tests.\(UUID().uuidString)")
        if keychain.read(account: "profile-id") == .unavailable(errSecMissingEntitlement) {
            let resolver = IdentityResolver(keychain: keychain, now: { Date() }, makeId: { UUID().uuidString })
            #expect(resolver.resolve(existingProfileId: nil) == .unavailable)
            return
        }
        #expect(keychain.read(account: "profile-id") == .notFound)
        #expect(keychain.write("v1", account: "profile-id") == errSecSuccess)
        #expect(keychain.write("v2", account: "profile-id") == errSecSuccess)
        #expect(keychain.read(account: "profile-id") == .found("v2"))
    }
    #endif
}
