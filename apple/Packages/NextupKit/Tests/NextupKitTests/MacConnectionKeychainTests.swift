#if os(macOS)
import XCTest
@testable import NextupKit

final class MacConnectionKeychainTests: XCTestCase {
    private final class Fixture: @unchecked Sendable {
        let lock = NSLock()
        var values: [String: Data] = [:]
        var blocked: Set<String> = []
        var interactive: [String] = []
        var lookupCounts: [String: Int] = [:]
        var writes = 0
        var removeCalls = 0
        var writeOK = true

        func store() -> MacConnectionKeychain {
            .init(service: "fixture", backend: .init(
                read: { [self] service, account, prompt in
                    lock.withLock {
                        let key = service + "/" + account
                        lookupCounts[key, default: 0] += 1
                        if prompt { interactive.append(key) }
                        if blocked.contains(key) && !prompt { return values[key] == nil ? .unavailable : .protectedItem }
                        return values[key].map { .found($0) } ?? .missing
                    }
                },
                write: { [self] service, account, bytes in
                    lock.withLock {
                        writes += 1
                        if writeOK { values[service + "/" + account] = bytes }
                        return writeOK
                    }
                },
                remove: { [self] _ in lock.withLock { removeCalls += 1 } }
            ))
        }

        func seed(_ key: String, _ value: String) {
            values["fixture/" + key] = Data(value.utf8)
        }
    }

    func testStartupNeverPromptsAndConsolidatesOnlyReadableValues() {
        let f = Fixture()
        f.seed(SecretKey.tmdbToken, "dummy-metadata")
        f.seed(SecretKey.traktSession, "dummy-protected")
        f.blocked = ["fixture/" + SecretKey.traktSession]
        let store = f.store()
        for _ in 0..<20 {
            XCTAssertEqual(store.string(for: SecretKey.tmdbToken), "dummy-metadata")
            XCTAssertNil(store.string(for: SecretKey.traktSession))
        }
        XCTAssertFalse(store.status.locked)
        XCTAssertTrue(store.status.legacyUnavailable)
        XCTAssertFalse(store.status.canSyncConnections)
        XCTAssertTrue(f.interactive.isEmpty)
        XCTAssertEqual(f.lookupCounts["fixture/" + SecretKey.traktSession], 1)
        XCTAssertEqual(f.writes, 1)
        XCTAssertEqual(f.removeCalls, 0)
    }

    func testOneExplicitUnlockForTheVaultThenCachedReads() {
        let f = Fixture()
        f.store().set("dummy", for: SecretKey.omdbKey)
        let aggregate = "fixture.connections/connections.v1"
        f.blocked = [aggregate]
        let store = f.store()
        XCTAssertTrue(store.status.locked)
        XCTAssertNil(store.string(for: SecretKey.omdbKey))
        store.unlock()
        for _ in 0..<20 { XCTAssertEqual(store.string(for: SecretKey.omdbKey), "dummy") }
        XCTAssertEqual(f.interactive, [aggregate])
        XCTAssertTrue(store.status.canSyncConnections)
    }

    func testAvailabilityDistinguishesLockedFromNeverConfiguredAfterUnlock() {
        let f = Fixture()
        f.store().set("dummy", for: SecretKey.omdbKey)
        let aggregate = "fixture.connections/connections.v1"
        f.blocked = [aggregate]
        let store = f.store()
        XCTAssertTrue(store.needsAccess(for: SecretKey.omdbKey))
        XCTAssertTrue(store.needsAccess(for: SecretKey.realDebridToken))
        store.unlock()
        XCTAssertFalse(store.needsAccess(for: SecretKey.omdbKey))
        XCTAssertFalse(store.needsAccess(for: SecretKey.realDebridToken))
        XCTAssertNil(store.string(for: SecretKey.realDebridToken))
        f.blocked = [] // macOS now grants the app persistent access.
        let relaunched = f.store()
        XCTAssertEqual(relaunched.string(for: SecretKey.omdbKey), "dummy")
        XCTAssertFalse(relaunched.needsAccess(for: SecretKey.omdbKey))
        XCTAssertEqual(f.interactive, [aggregate])
    }

    func testDisconnectDoesNotRestoreLegacyCredential() {
        let f = Fixture()
        f.seed(SecretKey.tmdbToken, "dummy-old")
        f.store().set(nil, for: SecretKey.tmdbToken)
        XCTAssertNil(f.store().string(for: SecretKey.tmdbToken))
        XCTAssertNotNil(f.values["fixture/" + SecretKey.tmdbToken])
        XCTAssertEqual(f.removeCalls, 0)
    }

    func testDeniedWriteDoesNotReplaceCachedOrStoredValue() {
        let f = Fixture()
        let store = f.store()
        store.set("dummy-first", for: SecretKey.tmdbToken)
        f.writeOK = false
        store.set("dummy-second", for: SecretKey.tmdbToken)
        XCTAssertEqual(store.string(for: SecretKey.tmdbToken), "dummy-first")
        XCTAssertEqual(f.store().string(for: SecretKey.tmdbToken), "dummy-first")
    }

    func testRecheckDoesNotPromptForOldProtectedItems() {
        let f = Fixture()
        f.seed(SecretKey.traktSession, "dummy-protected")
        f.blocked = ["fixture/" + SecretKey.traktSession]
        let store = f.store()
        XCTAssertTrue(store.status.legacyUnavailable)
        store.unlock()
        XCTAssertTrue(f.interactive.isEmpty)
        f.blocked = []
        store.unlock()
        XCTAssertEqual(store.string(for: SecretKey.traktSession), "dummy-protected")
        XCTAssertTrue(store.status.canSyncConnections)
    }

    func testOneClickReadsOnlyLegacySyncPasswordThenRestoresCloudKeys() throws {
        let f = Fixture()
        f.seed(SecretKey.webDAVPassword, "dummy-pcloud")
        f.seed(SecretKey.tmdbToken, "dummy-legacy-tmdb")
        f.blocked = ["fixture/" + SecretKey.webDAVPassword, "fixture/" + SecretKey.tmdbToken]
        let store = f.store()
        XCTAssertTrue(store.status.webDAVUnavailable)
        XCTAssertNil(store.string(for: SecretKey.webDAVPassword))
        XCTAssertTrue(f.interactive.isEmpty)
        store.unlock()
        XCTAssertEqual(f.interactive, ["fixture/" + SecretKey.webDAVPassword])
        XCTAssertEqual(store.string(for: SecretKey.webDAVPassword), "dummy-pcloud")
        XCTAssertFalse(store.status.canSyncConnections)
        XCTAssertEqual(try store.restoreMissing([SecretKey.tmdbToken: "dummy-cloud-tmdb", SecretKey.webDAVPassword: "ignored"]), 1)
        XCTAssertEqual(store.string(for: SecretKey.tmdbToken), "dummy-cloud-tmdb")
        XCTAssertTrue(store.status.canSyncConnections)
        XCTAssertEqual(try store.restoreMissing([SecretKey.tmdbToken: "ignored"]), 0)
        store.set(nil, for: SecretKey.tmdbToken)
        XCTAssertEqual(try store.restoreMissing([SecretKey.tmdbToken: "ignored-after-sign-out"]), 0)
    }

    func testUnconfirmedLegacyReadDoesNotShowReconnectNotice() {
        let f = Fixture()
        f.blocked = ["fixture/" + SecretKey.tmdbToken, "fixture/" + SecretKey.webDAVPassword]
        let store = f.store()
        XCTAssertTrue(store.status.legacyUnavailable)
        XCTAssertFalse(store.status.confirmedUnsyncedConnections)
        XCTAssertFalse(store.status.webDAVUnavailable)
        XCTAssertFalse(store.status.confirmedVaultUnavailable)
        XCTAssertFalse(store.status.canSyncConnections)
    }
}
#endif
