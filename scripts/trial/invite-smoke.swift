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

    static func main() async throws {
        let clock = Clock()
        guard CommandLine.arguments.count == 2,
              let client = TrialInviteClient(origin: CommandLine.arguments[1], allowsLocalTestHTTP: true) else {
            fatalError("Expected fixture origin")
        }
        let store = MemorySecretStore()
        let access = TrialAccess(store: store, now: { clock.now })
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
        let start = clock.now
        precondition(access.status == .active(until: start.addingTimeInterval(TrialAccess.duration)))
        do {
            try await client.redeem(invite, into: access)
            fatalError("An active installation redeemed again")
        } catch TrialInviteClient.Failure.invalidInvite {}
        clock.advance(TrialAccess.duration - 1)
        precondition(access.omdbKey() != nil)
        clock.advance(1)
        precondition(access.status == .expired)
        precondition(access.allDebridKey() == nil && access.omdbKey() == nil)
        precondition(store.string(for: "trial.alldebrid") == nil && store.string(for: "trial.omdb") == nil)
        print("Single-code redemption, rejection, and 30-day expiry passed")
    }

}
