import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
enum InviteSmoke {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
    }

    final class LockedStore: TrialCredentialControl, @unchecked Sendable {
        private let storage = MemorySecretStore(["trial.receipt": "1800000000"])
        private let lock = NSLock()
        private var unlocked = false
        var isAvailable: Bool { lock.withLock { unlocked } }
        func unlock() -> Bool { lock.withLock { unlocked = true }; return true }
        func string(for key: String) -> String? { isAvailable ? storage.string(for: key) : nil }
        func set(_ value: String?, for key: String) { if isAvailable { storage.set(value, for: key) } }
        func eraseCredentials(_ keys: [String]) -> Bool {
            guard isAvailable else { return false }
            keys.forEach { storage.set(nil, for: $0) }
            return true
        }
    }

    static func main() async throws {
        let clock = Clock()
        guard CommandLine.arguments.count == 2,
              let client = TrialInviteClient(origin: CommandLine.arguments[1], allowsLocalTestHTTP: true) else {
            fatalError("Expected fixture origin")
        }
        let store = MemorySecretStore()
        let access = TrialAccess(store: store, now: { clock.now })
        let locked = TrialAccess(store: LockedStore(), now: { clock.now })
        precondition(locked.status == .locked && !locked.resetAccess())
        do {
            try await client.redeem("PANOTTESTFIXTUREONLYINVITE", into: locked)
            fatalError("Unavailable Keychain treated as a fresh trial")
        } catch TrialInviteClient.Failure.keychain {}
        precondition(locked.unlockCredentials())
        precondition(locked.status == .needsInvite(until: clock.now.addingTimeInterval(TrialAccess.duration)))

        let invite = "PANOTTESTFIXTUREONLYINVITE"
        for rejected in ["Panot", "PANOT", "PANOTTESTFIXTUREONLYWRONG"] {
            do {
                try await client.redeem(rejected, into: access)
                fatalError("Invalid invite accepted")
            } catch TrialInviteClient.Failure.invalidInvite {}
            precondition(access.status == .notStarted)
        }
        try await client.redeem(invite, into: access)
        precondition(access.allDebridKey() == "synthetic_alldebrid")
        precondition(access.omdbKey() == "synthetic_omdb")
        precondition(access.tmdbToken() == "synthetic.fixture.jwt")
        let start = clock.now
        precondition(access.status == .active(until: start.addingTimeInterval(TrialAccess.duration)))
        do {
            try await client.redeem(invite, into: access)
            fatalError("An active installation redeemed again")
        } catch TrialInviteClient.Failure.invalidInvite {}
        let older = TrialAccess(store: MemorySecretStore(), now: { clock.now })
        precondition(older.activate(allDebrid: "existing_ad", omdb: "existing_omdb"))
        clock.advance(120)
        try await client.redeem(invite, into: older)
        precondition(older.status == .active(until: start.addingTimeInterval(TrialAccess.duration)))
        precondition(older.tmdbToken() == "synthetic.fixture.jwt" && older.allDebridKey() == "existing_ad")
        // A reset clears all locally stored access, but leaves the original date.
        let originalEnd = start.addingTimeInterval(TrialAccess.duration)
        precondition(access.resetAccess())
        precondition(access.status == .needsInvite(until: originalEnd))
        precondition(access.allDebridKey() == nil && access.omdbKey() == nil && access.tmdbToken() == nil)
        precondition(store.string(for: "trial.receipt") == String(start.timeIntervalSince1970))
        do {
            try await client.redeem("PANOTTESTFIXTUREONLYWRONG", into: access)
            fatalError("Reset trial redeemed a wrong invite")
        } catch TrialInviteClient.Failure.invalidInvite {}
        try await client.redeem(invite, into: access)
        precondition(access.status == .active(until: originalEnd))
        precondition(access.allDebridKey() == "synthetic_alldebrid" && access.tmdbToken() == "synthetic.fixture.jwt")
        clock.advance(TrialAccess.duration - 121)
        precondition(access.omdbKey() != nil)
        clock.advance(1)
        precondition(access.status == .expired)
        precondition(access.allDebridKey() == nil && access.omdbKey() == nil && access.tmdbToken() == nil)
        precondition(store.string(for: "trial.alldebrid") == nil && store.string(for: "trial.omdb") == nil && store.string(for: "trial.tmdb") == nil)
        precondition(access.resetAccess() && access.status == .expired)
        do {
            try await client.redeem(invite, into: access)
            fatalError("Reset changed an expired trial")
        } catch TrialInviteClient.Failure.invalidInvite {}
        #if os(macOS)
        if ProcessInfo.processInfo.environment["NEXTUP_KEYCHAIN_SMOKE"] == "1" {
            // Only temporary synthetic items; never read or write the installed app’s service.
            let prefix = "Nextup.smoke." + UUID().uuidString
            let legacy = KeychainSecretStore(service: prefix + ".v1")
            let cleanup = KeychainSecretStore(service: prefix + ".v2")
            defer { try? legacy.removeAll(); try? cleanup.removeAll() }
            legacy.set(String(start.timeIntervalSince1970), for: "trial.receipt")
            legacy.set("synthetic_old_key", for: "trial.alldebrid")
            let store = MacTrialKeychainStore(service: prefix + ".v2", legacy: prefix + ".v1")
            let trial = TrialAccess(store: store, now: { start.addingTimeInterval(60) })
            precondition(trial.status == .needsInvite(until: originalEnd))
            try await client.redeem(invite, into: trial)
            precondition(trial.status == .active(until: originalEnd))
            precondition(trial.resetAccess())
            precondition(legacy.string(for: "trial.alldebrid") == nil)
            precondition(legacy.string(for: "trial.receipt") != nil)
            precondition(trial.status == .needsInvite(until: originalEnd))
            print("Synthetic login-Keychain migration and old-credential deletion passed")
        }
        #endif
        print("Invite, credential reset, original deadline, and expiry passed")
    }

}
