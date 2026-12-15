import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Redeems an owner-only pilot invite over HTTPS. The service never receives
/// subsequent playback or ratings requests, and credentials are only kept in TrialAccess.
public final class TrialInviteClient: Sendable {
    private struct Invite: Encodable {
        let code: String
        let verifier: String
    }
    public struct Verification: Sendable {
        public let pairingCode: String
        fileprivate let verifier: String
        fileprivate let code: String
    }
    private struct Seed: Decodable {
        let version: Int
        let allDebrid: String
        let omdb: String
    }

    public enum Failure: Error, Sendable {
        case invalidInvite, needsApproval, unavailable, keychain
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private let endpoint: URL
    private let session: URLSession

    public convenience init?(origin: String) {
        self.init(origin: origin, allowsLocalTestHTTP: false)
    }

    init?(origin: String, allowsLocalTestHTTP: Bool) {
        guard let parts = URLComponents(string: origin), let url = parts.url,
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.path.isEmpty || parts.path == "/",
              (parts.scheme?.lowercased() == "https" && (parts.port == nil || parts.port == 443))
                || (allowsLocalTestHTTP && parts.scheme == "http" && host == "127.0.0.1") else { return nil }
        self.endpoint = url.appendingPathComponent("v1").appendingPathComponent("activate")
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    #if canImport(CryptoKit)
    public func begin(_ code: String) throws -> Verification {
        try begin(code) { bytes in Data(SHA256.hash(data: bytes)) }
    }
    #endif

    func begin(_ code: String, digest: (Data) throws -> Data) throws -> Verification {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(value.utf8.count), value.utf8.allSatisfy({ (65...90).contains($0) }) else { throw Failure.invalidInvite }
        var generator = SystemRandomNumberGenerator()
        let verifier = Self.hex((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        let challenge = Self.hex(try digest(Data(verifier.utf8)))
        guard challenge.count == 64 else { throw Failure.unavailable }
        return Verification(pairingCode: challenge, verifier: verifier, code: value)
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", Int($0)) }.joined()
    }

    public func redeem(_ verification: Verification, into access: TrialAccess) async throws {
        guard access.status == .notStarted else { throw Failure.invalidInvite }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Invite(code: verification.code, verifier: verification.verifier))
        let (data, reply) = try await session.data(for: request)
        guard let reply = reply as? HTTPURLResponse else { throw Failure.unavailable }
        if reply.statusCode == 403 { throw Failure.needsApproval }
        if [400, 401, 404, 409, 410].contains(reply.statusCode) { throw Failure.invalidInvite }
        guard reply.statusCode == 200, data.count <= 1024,
              let seed = try? JSONDecoder().decode(Seed.self, from: data),
              seed.version == 1, (1...160).contains(seed.allDebrid.utf8.count),
              (1...160).contains(seed.omdb.utf8.count),
              !seed.allDebrid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !seed.omdb.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.unavailable }
        guard access.activate(allDebrid: seed.allDebrid, omdb: seed.omdb) else { throw Failure.keychain }
    }
}
