import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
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
        do {
            _ = try client.begin("Panot", digest: digest)
            fatalError("Mixed-case variant accepted by the app")
        } catch TrialInviteClient.Failure.invalidInvite {}
        let invite = try client.begin("PANOT", digest: digest)
        let endpoint = URL(string: CommandLine.arguments[1])!.appendingPathComponent("v1/activate")
        var control = URLRequest(url: endpoint)
        control.httpMethod = "POST"
        control.setValue("application/json", forHTTPHeaderField: "Content-Type")
        control.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": "Panot", "verifier": String(repeating: "0", count: 64)
        ])
        let (controlBody, controlReply) = try await URLSession.shared.data(for: control)
        precondition((controlReply as? HTTPURLResponse)?.statusCode == 401)
        precondition(!String(decoding: controlBody, as: UTF8.self).contains("synthetic_"))
        do {
            try await client.redeem(invite, into: access)
            fatalError("Activation without owner approval accepted")
        } catch TrialInviteClient.Failure.needsApproval {}
        try await approve(invite, offset: -1)
        do {
            try await client.redeem(invite, into: access)
            fatalError("Expired approval accepted")
        } catch TrialInviteClient.Failure.needsApproval {}
        try await approve(invite, offset: 600)
        let other = try client.begin("PANOT", digest: digest)
        do {
            try await client.redeem(other, into: access)
            fatalError("Different verifier used someone else's approval")
        } catch TrialInviteClient.Failure.needsApproval {}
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
        print("Panot → owner-approved verifier → device-bound exchange → 30-day expiry: passed")
    }

    static func approve(_ invite: TrialInviteClient.Verification, offset: Int) async throws {
        let origin = URL(string: CommandLine.arguments[1])!
        var request = URLRequest(url: origin.appendingPathComponent("fixture-approve"))
        request.httpMethod = "PUT"
        request.httpBody = Data("\(invite.pairingCode):\(Int(Date().timeIntervalSince1970) + offset)".utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        precondition((response as? HTTPURLResponse)?.statusCode == 204)
    }

    // Linux fixture only. The shipping Mac app uses CryptoKit.
    static func digest(_ data: Data) throws -> Data {
        #if canImport(CryptoKit)
        return Data(SHA256.hash(data: data))
        #else
        let input = Pipe()
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = ["dgst", "-sha256", "-binary"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0)
        return result
        #endif
    }
}
