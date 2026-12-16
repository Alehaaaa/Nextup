import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public struct TraktSession: Codable, Hashable, Sendable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date

    public var historyQueueID: String? = nil

    public var needsRefresh: Bool { expiresAt.timeIntervalSinceNow < 24 * 3600 }
}

public struct TraktDeviceCode: Decodable, Hashable, Sendable {
    public let device_code: String
    public let user_code: String
    public let verification_url: String
    public let expires_in: Int
    public let interval: Int
}

public enum TraktPollResult: Sendable, Equatable {
    case authorized
    case pending
    case slowDown
    case expired
    case denied
}

public enum TraktAuthorizationError: LocalizedError, Sendable {
    case reconnectRequired
    case couldNotSaveSession

    public var errorDescription: String? {
        switch self {
        case .reconnectRequired: return "Reconnect Trakt to sync your account again."
        case .couldNotSaveSession: return "Nextup couldn’t save the Trakt connection. Try again."
        }
    }
}

/// Trakt API v2. Uses the same public client as the Flutter app so existing authorizations look the same.
public final class TraktClient: @unchecked Sendable {
    public static let clientID = "76697eeb2143258ec076134ed0a1d99fa075ef6e1e68263b00cd61e86540794b"
    static let clientSecret = "74f0994f0783dfb470645685dbf39675f0102fd66f475579ae1de7b2ec2bd466"
    let base = "https://api.trakt.tv"
    private let authBase = "https://auth.trakt.tv"
    let http: HTTPClient
    private let secrets: SecretStoring
    private let lock = NSLock()
    private var rejectedRefreshToken: String?
    private static let rejectionKey = "trakt.rejectedRefreshFingerprint"
    private var rejectionHandler: (@Sendable () -> Void)?
    private var inFlight: (id: UUID, session: TraktSession, task: Task<String, Error>)?

    public init(secrets: SecretStoring, http: HTTPClient = .shared) {
        self.secrets = secrets
        self.http = http
    }

    // MARK: Session

    public var session: TraktSession? {
        get { lock.withLock { storedSession() } }
        set { lock.withLock { writeSession(newValue) } }
    }

    private func storedSession() -> TraktSession? {
        guard let raw = secrets.string(for: SecretKey.traktSession) else { return nil }
        return try? JSONDecoder().decode(TraktSession.self, from: Data(raw.utf8))
    }

    private func writeSession(_ session: TraktSession?) {
        let raw = session.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        secrets.set(raw, for: SecretKey.traktSession)
    }

    /// The rejection is local, so a sync snapshot cannot resurrect a rejected token or sign out another device.
    private func isRejected(_ token: String) -> Bool {
        if rejectedRefreshToken == token { return true }
        #if canImport(CryptoKit)
        return secrets.string(for: Self.rejectionKey) == Data(SHA256.hash(data: Data(token.utf8))).base64EncodedString()
        #else
        return false
        #endif
    }

    public var isSignedIn: Bool {
        lock.withLock { storedSession().map { !isRejected($0.refreshToken) } ?? false }
    }

    public var requiresReauthorization: Bool {
        lock.withLock { storedSession().map { isRejected($0.refreshToken) } ?? false }
    }

    public func setReauthorizationHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { rejectionHandler = handler }
    }

    public var manualHistoryAccountKey: String? {
        lock.withLock {
            guard let current = storedSession(), !isRejected(current.refreshToken) else { return nil }
            if let key = current.historyQueueID { return key }
            // Deterministic for legacy sessions, so reading this cannot race a refresh or rewrite Keychain.
            #if canImport(CryptoKit)
            return Data(SHA256.hash(data: Data(current.refreshToken.utf8))).base64EncodedString()
            #else
            return nil
            #endif
        }
    }

    public func sendManualHistory(_ edits: [ManualHistoryEdit], watched: Bool, account: String) async throws {
        guard manualHistoryAccountKey == account else { throw HistoryBatchError.connectionChanged }
        let headers = try await self.headers()
        guard manualHistoryAccountKey == account else { throw HistoryBatchError.connectionChanged }
        let body = try ManualHistoryEdit.payload(edits, tracker: .trakt, watched: watched)
        let path = watched ? "/sync/history" : "/sync/history/remove"
        let result = try await http.send("POST", try URL.build(base + path), headers: headers, body: .json(body))
        try ManualHistoryEdit.validateResponse(result)
    }

    public func signOut() { session = nil }

    public func applySyncedSession(_ raw: String?) {
        lock.withLock {
            let remote = raw.flatMap { try? JSONDecoder().decode(TraktSession.self, from: Data($0.utf8)) }
            if let raw, remote == nil, !raw.isEmpty { return }
            if let local = storedSession(), let remote, local.expiresAt > remote.expiresAt { return }
            if storedSession() != remote { writeSession(remote) }
        }
    }

    struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String
        let expires_in: Int
        let created_at: Int?
    }

    private func makeSession(from token: TokenResponse) -> TraktSession {
        let created = token.created_at.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? Date()
        return TraktSession(accessToken: token.access_token, refreshToken: token.refresh_token,
                               expiresAt: created.addingTimeInterval(TimeInterval(token.expires_in)))
    }

    public func requestDeviceCode() async throws -> TraktDeviceCode {
        let body = try JSONSerialization.data(withJSONObject: ["client_id": Self.clientID])
        return try await http.json(TraktDeviceCode.self, "POST", try URL.build("\(authBase)/oauth/device/code"), body: .json(body))
    }

    public func poll(deviceCode: String) async throws -> TraktPollResult {
        let body = try JSONSerialization.data(withJSONObject: [
            "code": deviceCode, "client_id": Self.clientID, "client_secret": Self.clientSecret,
        ])
        let (data, response) = try await http.data("POST", try URL.build("\(authBase)/oauth/device/token"), body: .json(body))
        switch response.statusCode {
        case 200:
            try Task.checkCancellation()
            let authorized = makeSession(from: try JSONDecoder().decode(TokenResponse.self, from: data))
            try lock.withLock {
                writeSession(authorized)
                guard storedSession() == authorized else { throw TraktAuthorizationError.couldNotSaveSession }
            }
            return .authorized
        case 400:
            if let oauth = try? JSONDecoder().decode(OAuthFailure.self, from: data),
               !["authorization_pending", "pending"].contains(oauth.error) {
                switch oauth.error {
                case "slow_down": return .slowDown
                case "expired_token": return .expired
                case "access_denied": return .denied
                default: throw HTTPError.status(response.statusCode, String(decoding: data, as: UTF8.self))
                }
            }
            return .pending
        case 429: return .slowDown
        case 410, 404: return .expired
        case 418: return .denied
        default: throw HTTPError.status(response.statusCode, String(decoding: data, as: UTF8.self))
        }
    }

    private struct OAuthFailure: Decodable { let error: String }

    private enum Authorization {
        case access(String)
        case refresh(Task<String, Error>)
    }

    private func refreshIfNeeded() async throws -> String {
        try Task.checkCancellation()
        let authorization = try lock.withLock { () throws -> Authorization in
            guard let current = storedSession() else { throw HTTPError.notConfigured("Trakt") }
            guard !isRejected(current.refreshToken) else { throw TraktAuthorizationError.reconnectRequired }
            guard current.needsRefresh else { return .access(current.accessToken) }
            if let flight = inFlight, flight.session == current { return .refresh(flight.task) }
            // Refresh tokens are single-use. All simultaneous Home and history requests join this task.
            let id = UUID()
            let task = Task { try await self.refresh(current, id: id) }
            inFlight = (id, current, task)
            return .refresh(task)
        }
        switch authorization {
        case .access(let token): return token
        case .refresh(let task):
            let token = try await task.value
            try Task.checkCancellation()
            return token
        }
    }

    private func refresh(_ current: TraktSession, id: UUID) async throws -> String {
        defer { lock.withLock { if inFlight?.id == id { inFlight = nil } } }
        do {
            let body = try JSONSerialization.data(withJSONObject: [
                "refresh_token": current.refreshToken, "client_id": Self.clientID, "client_secret": Self.clientSecret,
                "redirect_uri": "urn:ietf:wg:oauth:2.0:oob", "grant_type": "refresh_token",
            ])
            let token = try await http.json(TokenResponse.self, "POST", try URL.build("\(authBase)/oauth/token"), body: .json(body))
            return try lock.withLock {
                // A reconnect, sign-out or sync from another device may have replaced this session.
                guard storedSession() == current else { throw CancellationError() }
                var updated = makeSession(from: token)
                #if canImport(CryptoKit)
                updated.historyQueueID = current.historyQueueID
                    ?? Data(SHA256.hash(data: Data(current.refreshToken.utf8))).base64EncodedString()
                #endif
                writeSession(updated)
                guard storedSession() == updated else { throw TraktAuthorizationError.couldNotSaveSession }
                return token.access_token
            }
        } catch HTTPError.status(400, let body)
            where (try? JSONDecoder().decode(OAuthFailure.self, from: Data(body.utf8)))?.error == "invalid_grant" {
            let handler = try lock.withLock {
                guard storedSession() == current else { throw CancellationError() }
                rejectedRefreshToken = current.refreshToken
                #if canImport(CryptoKit)
                let digest = Data(SHA256.hash(data: Data(current.refreshToken.utf8))).base64EncodedString()
                secrets.set(digest, for: Self.rejectionKey)
                #endif
                return rejectionHandler
            }
            handler?()
            throw TraktAuthorizationError.reconnectRequired
        }
    }

    func headers() async throws -> [String: String] {
        [
            "Authorization": "Bearer \(try await refreshIfNeeded())",
            "trakt-api-version": "2",
            "trakt-api-key": Self.clientID,
        ]
    }

    // MARK: Data

    public struct IDs: Codable, Hashable, Sendable { public var trakt: Int?; public var imdb: String?; public var tmdb: Int? }
    public struct Title: Codable, Hashable, Sendable { public var title: String; public var year: Int?; public var ids: IDs }
    public struct EpisodeRef: Codable, Hashable, Sendable { public var season: Int; public var number: Int; public var title: String?; public var ids: IDs? }

    public struct PlaybackItem: Decodable, Hashable, Sendable {
        public var id: Int
        public var progress: Double
        public var paused_at: Date?
        public var type: String
        public var movie: Title?
        public var show: Title?
        public var episode: EpisodeRef?
    }

    /// Paused playback across devices ("Continue Watching" on Trakt).
    public func playback() async throws -> [PlaybackItem] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            return ISO8601DateFormatter.flexible.date(from: s) ?? Date()
        }
        return try await http.json([PlaybackItem].self, "GET", try URL.build("\(base)/sync/playback"),
                                   headers: try await headers(), decoder: decoder)
    }

    public struct WatchlistItem: Decodable, Hashable, Sendable {
        public var type: String
        public var movie: Title?
        public var show: Title?
    }

    public func watchlist() async throws -> [WatchlistItem] {
        try await http.json([WatchlistItem].self, "GET", try URL.build("\(base)/sync/watchlist"), headers: try await headers())
    }

    public struct CalendarEntry: Decodable, Hashable, Sendable {
        public var first_aired: Date?
        public var episode: EpisodeRef
        public var show: Title

        private enum CodingKeys: String, CodingKey { case first_aired, episode, show }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            first_aired = (try? values.decode(String.self, forKey: .first_aired))
                .flatMap { ISO8601DateFormatter.flexible.date(from: $0) }
            episode = try values.decode(EpisodeRef.self, forKey: .episode)
            show = try values.decode(Title.self, forKey: .show)
        }
    }

    /// Episodes of the shows you follow airing from `start` for `days` days (Trakt's calendar).
    public func calendar(from start: Date = Date(), days: Int = 14) async throws -> [CalendarEntry] {
        // The API takes a UTC date; captions use the viewer’s calendar.
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(identifier: "UTC")
        day.dateFormat = "yyyy-MM-dd"
        let url = try URL.build("\(base)/calendars/my/shows/\(day.string(from: start))/\(max(1, min(days, 31)))")
        return try await http.json([CalendarEntry].self, "GET", url, headers: try await headers())
    }

    /// Adds a movie or show to the Trakt watchlist, or removes it.
    public func setWatchlist(_ item: MediaItem, on: Bool) async throws {
        var ids: [String: Any] = [:]
        if let imdb = item.imdbID { ids["imdb"] = imdb }
        if let tmdb = item.tmdbID { ids["tmdb"] = tmdb }
        guard !ids.isEmpty else { return }
        let body = try JSONSerialization.data(withJSONObject: [item.kind == .movie ? "movies" : "shows": [["ids": ids]]])
        try await http.send("POST", try URL.build("\(base)/sync/watchlist\(on ? "" : "/remove")"), headers: try await headers(), body: .json(body))
    }

    public enum ScrobbleAction: String, Sendable { case start, pause, stop }

    /// Reports playback. `progress` is 0…100. Trakt marks the item watched on `stop` above 80%.
    public func scrobble(_ action: ScrobbleAction, item: MediaItem, episode: (season: Int, number: Int)?, progress: Double) async throws {
        var payload: [String: Any] = ["progress": max(0, min(100, progress))]
        var ids: [String: Any] = [:]
        if let imdb = item.imdbID { ids["imdb"] = imdb }
        if let tmdb = item.tmdbID { ids["tmdb"] = tmdb }
        if let episode, item.kind == .series {
            payload["show"] = ["title": item.title, "ids": ids]
            payload["episode"] = ["season": episode.season, "number": episode.number]
        } else {
            payload["movie"] = ["title": item.title, "ids": ids]
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        try await http.send("POST", try URL.build("\(base)/scrobble/\(action.rawValue)"), headers: try await headers(), body: .json(body))
    }
}
