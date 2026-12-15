import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Redeems an owner-only pilot invite over HTTPS. The service never receives
/// subsequent playback or ratings requests, and credentials are only kept in TrialAccess.
public final class TrialInviteClient: Sendable {
    private struct Invite: Encodable { let code: String; let wantsTMDB = true }
    private struct Seed: Decodable {
        let version: Int
        let allDebrid: String
        let omdb: String
        let tmdb: String
    }

    public enum Failure: Error, Sendable {
        case invalidInvite, unavailable, keychain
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
        self.endpoint = url.appendingPathComponent("v2").appendingPathComponent("activate")
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func redeem(_ code: String, into access: TrialAccess) async throws {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let activation = access.status
        guard activation != .locked else { throw Failure.keychain }
        guard activation != .expired, access.tmdbToken() == nil, (24...64).contains(value.utf8.count),
              value.utf8.allSatisfy({ (65...90).contains($0) }) else { throw Failure.invalidInvite }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Invite(code: value))
        let (data, reply) = try await session.data(for: request)
        guard let reply = reply as? HTTPURLResponse else { throw Failure.unavailable }
        if [400, 401, 404, 409, 410].contains(reply.statusCode) { throw Failure.invalidInvite }
        guard reply.statusCode == 200, data.count <= 4096,
              let seed = try? JSONDecoder().decode(Seed.self, from: data),
              seed.version == 1, (1...160).contains(seed.allDebrid.utf8.count),
              (1...160).contains(seed.omdb.utf8.count),
              !seed.allDebrid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !seed.omdb.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...2048).contains(seed.tmdb.utf8.count),
              seed.tmdb.range(of: #"^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
              else { throw Failure.unavailable }
        let saved: Bool
        switch activation {
        case .notStarted, .needsInvite:
            saved = access.activate(allDebrid: seed.allDebrid, omdb: seed.omdb, tmdb: seed.tmdb)
        case .active:
            saved = access.addTMDB(seed.tmdb)
        case .expired:
            throw Failure.invalidInvite
        case .locked:
            throw Failure.keychain
        }
        guard saved else { throw Failure.keychain }
    }
}
