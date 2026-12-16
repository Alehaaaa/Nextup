import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Simkl (https://simkl.docs.apiary.io), signed in with the PIN flow and the same public client
/// as the Flutter app. No client secret is involved.
public final class SimklClient: @unchecked Sendable {
    public static let clientID = "0631fe322a3107170567c72013708af7df580174efced0ed1ba96fbd71e94e93"
    private let base = "https://api.simkl.com"
    private let secrets: SecretStoring
    private let http: HTTPClient

    public init(secrets: SecretStoring, http: HTTPClient = .shared) {
        self.secrets = secrets
        self.http = http
    }

    public var token: String? {
        let value = secrets.string(for: SecretKey.simklToken)
        return value?.isEmpty == false ? value : nil
    }
    public var isSignedIn: Bool { token != nil }
    public func signOut() { secrets.set(nil, for: SecretKey.simklToken) }

    private var required: [String: String?] { ["client_id": Self.clientID, "app-name": "nextup", "app-version": "1.0"] }

    private func headers() throws -> [String: String] {
        guard let token else { throw HTTPError.notConfigured("Simkl") }
        return ["Authorization": "Bearer \(token)", "simkl-api-key": Self.clientID]
    }

    private static func historyAccountKey(for token: String) -> String? {
        #if canImport(CryptoKit)
        return Data(SHA256.hash(data: Data(token.utf8))).base64EncodedString()
        #else
        return nil
        #endif
    }

    public var manualHistoryAccountKey: String? { token.flatMap(Self.historyAccountKey(for:)) }

    public func sendManualHistory(_ edits: [ManualHistoryEdit], watched: Bool, account: String) async throws {
        guard let token, Self.historyAccountKey(for: token) == account else {
            throw HistoryBatchError.connectionChanged
        }
        let headers = ["Authorization": "Bearer \(token)", "simkl-api-key": Self.clientID]
        let body = try ManualHistoryEdit.payload(edits, tracker: .simkl, watched: watched)
        let path = watched ? "/sync/history" : "/sync/history/remove"
        let result = try await http.send("POST", try URL.build(base + path, query: required),
                                         headers: headers, body: .json(body))
        try ManualHistoryEdit.validateResponse(result)
    }

    // MARK: PIN sign-in

    public struct PIN: Decodable, Hashable, Sendable {
        public let user_code: String
        public let verification_url: String?
        public let expires_in: Int?
        public let interval: Int?
    }

    public func requestPIN() async throws -> PIN {
        try await http.json(PIN.self, "GET", try URL.build("\(base)/oauth/pin", query: ["client_id": Self.clientID]))
    }

    /// True once the user approved the code; the token is then stored.
    public func poll(code: String) async throws -> Bool {
        struct Response: Decodable { let result: String?; let access_token: String? }
        let response = try await http.json(Response.self, "GET",
                                           try URL.build("\(base)/oauth/pin/\(code)", query: ["client_id": Self.clientID]))
        guard response.result == "OK", let token = response.access_token, !token.isEmpty else { return false }
        secrets.set(token, for: SecretKey.simklToken)
        return true
    }

    // MARK: Library

    public enum Status: String, CaseIterable, Sendable {
        case watching, plantowatch, completed, hold, dropped
        public var title: String {
            switch self {
            case .watching: return "Watching"
            case .plantowatch: return "Plan to Watch"
            case .completed: return "Completed"
            case .hold: return "On Hold"
            case .dropped: return "Dropped"
            }
        }
    }

    struct IDs: Decodable, Sendable {
        let imdb: String?
        let tmdb: FlexibleString?
        let simkl: FlexibleString?
        let simkl_id: FlexibleString?

        var animeID: Int? { [simkl, simkl_id].compactMap { $0.flatMap { Int($0.value) } }.first { $0 > 0 } }
        var verifiedIMDb: String? {
            guard let raw = imdb?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  raw.hasPrefix("tt"), !raw.dropFirst(2).isEmpty,
                  raw.dropFirst(2).utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return raw
        }
    }
    struct Content: Decodable, Sendable {
        let title: String?
        let year: Int?
        let ids: IDs?
        let poster: String?
        let fanart: String?
        let anime_type: String?
    }
    struct LibraryItem: Decodable, Sendable { let show: Content?; let movie: Content?; let anime: Content?; let anime_type: String? }
    struct Library: Decodable { let shows: [LibraryItem]?; let movies: [LibraryItem]?; let anime: [LibraryItem]? }

    /// Movies, shows and positively identified anime in one status bucket.
    public func library(_ status: Status) async throws -> [MediaItem] {
        let requestHeaders = try headers()
        let (data, response) = try await http.data("GET", try URL.build("\(base)/sync/all-items/all/\(status.rawValue)", query: required),
                                                   headers: requestHeaders)
        guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode, "") }
        guard !data.isEmpty, data != Data("null".utf8),
              let library = try? JSONDecoder().decode(Library.self, from: data) else { return [] }
        let ordinary = (library.movies ?? []) + (library.shows ?? [])
        let anime = library.anime ?? []
        guard !anime.isEmpty else { return ordinary.compactMap(Self.item) }
        let ids = await resolveMissingAnimeIDs(in: anime)
        try Task.checkCancellation()
        guard (try? headers()) == requestHeaders else { throw CancellationError() }
        return ordinary.compactMap(Self.item) + anime.compactMap { row in
            Self.animeItem(row, lookup: Self.animeContent(row)?.ids?.animeID.flatMap { ids[$0] })
        }
    }

    static func item(_ entry: LibraryItem) -> MediaItem? {
        let isMovie = entry.movie != nil || entry.anime_type == "movie"
        guard let content = entry.movie ?? entry.show, let title = content.title else { return nil }
        let imdb = content.ids?.imdb.flatMap { $0.hasPrefix("tt") ? $0 : nil }
        let tmdb = content.ids?.tmdb.flatMap { Int($0.value) }
        guard imdb != nil || tmdb != nil else { return nil }
        return MediaItem(kind: isMovie ? .movie : .series, tmdbID: tmdb, imdbID: imdb, title: title, year: content.year)
    }

    // MARK: Public anime catalog (read-only)

    private static func animeContent(_ item: LibraryItem) -> Content? {
        item.anime ?? item.movie ?? item.show
    }

    /// Simkl lists can have only the provider id or an ambiguous TMDB id.
    /// Project to the shared catalog only once an IMDb identity is known.
    static func animeItem(_ entry: LibraryItem, lookup: Content?) -> MediaItem? {
        guard let content = animeContent(entry), let title = content.title,
              let imdb = content.ids?.verifiedIMDb ?? lookup?.ids?.verifiedIMDb else { return nil }
        let animeType = entry.anime_type ?? content.anime_type ?? lookup?.anime_type
        let isMovie = entry.movie != nil || animeType?.lowercased() == "movie"
        var item = MediaItem(kind: isMovie ? .movie : .series, imdbID: imdb, title: title, year: content.year,
                             posterURL: artwork(content.poster ?? lookup?.poster, category: "posters", size: "m"),
                             backdropURL: artwork(content.fanart ?? lookup?.fanart, category: "fanart", size: "w"))
        // Do not add a TMDB alias here: multiple parts can share that catalog entry.
        item.simklAnimeID = content.ids?.animeID ?? lookup?.ids?.animeID
        return item
    }

    private static func artwork(_ raw: String?, category: String, size: String) -> URL? {
        // The API returns a CDN path/hash. Never turn remote fields into arbitrary URLs.
        guard let raw, !raw.isEmpty,
              raw.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0.utf8.allSatisfy { $0 == 45 || (48...57).contains($0) || (65...90).contains($0) || $0 == 95 || (97...122).contains($0) }
              }) else { return nil }
        return URL(string: "https://simkl.in/\(category)/\(raw)_\(size).webp")
    }

    private func resolveMissingAnimeIDs(in anime: [LibraryItem]) async -> [Int: Content] {
        var seen = Set<Int>()
        let ids = anime.compactMap { row -> Int? in
            guard let ids = Self.animeContent(row)?.ids, ids.verifiedIMDb == nil,
                  let id = ids.animeID, seen.insert(id).inserted else { return nil }
            return id
        }
        // Keep traversal and concurrent requests bounded on very large libraries.
        var results: [Int: Content] = [:]
        let limit = min(ids.count, 24)
        for start in stride(from: 0, to: limit, by: 4) {
            guard !Task.isCancelled else { break }
            let batch = ids[start..<min(start + 4, limit)]
            await withTaskGroup(of: (Int, Content?).self) { group in
                for id in batch {
                    group.addTask { [self] in
                        do {
                            let url = try URL.build("\(base)/anime/\(id)", query: required)
                            let response = try await http.json(Content.self, "GET", url,
                                headers: ["simkl-api-key": Self.clientID], cacheFor: 86_400, timeout: 7)
                            if let returned = response.ids?.animeID, returned != id { return (id, nil) }
                            return (id, response)
                        } catch { return (id, nil) }
                    }
                }
                for await (id, result) in group { results[id] = result }
            }
        }
        return results
    }

    /// A regular episode position in TVDB's numbering, which is not assumed to be TMDB's.
    public struct AnimeTVDBEpisode: Hashable, Sendable {
        public let season: Int
        public let episode: Int
    }

    /// Simkl's relative episode numbers for one part mapped to explicit TVDB coordinates.
    /// A caller must confirm the target provider uses this numbering before using it.
    public func animeEpisodeMap(simklID: Int) async throws -> [Int: AnimeTVDBEpisode] {
        guard simklID > 0 else { return [:] }
        let url = try URL.build("\(base)/anime/episodes/\(simklID)", query: required)
        let rows = try await http.json([AnimeEpisodeRecord].self, "GET", url,
            headers: ["simkl-api-key": Self.clientID], cacheFor: 86_400, timeout: 7)
        return Self.animeEpisodeMap(rows)
    }

    struct AnimeEpisodeRecord: Decodable {
        struct Coordinate: Decodable {
            let season: FlexibleString?
            let episode: FlexibleString?
        }
        let type: String?
        let episode: FlexibleString?
        let tvdb: Coordinate?
    }

    static func animeEpisodeMap(_ rows: [AnimeEpisodeRecord]) -> [Int: AnimeTVDBEpisode] {
        var accepted: [Int: AnimeTVDBEpisode] = [:]
        var conflicts = Set<Int>()
        for row in rows {
            guard row.type?.lowercased() != "special", let number = row.episode.flatMap({ Int($0.value) }), number > 0,
                  let season = row.tvdb?.season.flatMap({ Int($0.value) }), season > 0,
                  let episode = row.tvdb?.episode.flatMap({ Int($0.value) }), episode > 0 else { continue }
            let coordinate = AnimeTVDBEpisode(season: season, episode: episode)
            if let existing = accepted[number], existing != coordinate { conflicts.insert(number) }
            accepted[number] = coordinate
        }
        return accepted.filter { !conflicts.contains($0.key) }
    }

    // MARK: Watchlist

    /// Puts a title on Plan to Watch, or takes it out of the library. Removing also clears
    /// Simkl's watch history for it, so only call it for titles that are on Plan to Watch.
    public func setPlanToWatch(_ item: MediaItem, on: Bool) async throws {
        var ids: [String: Any] = [:]
        if let imdb = item.imdbID { ids["imdb"] = imdb }
        if let tmdb = item.tmdbID { ids["tmdb"] = String(tmdb) }
        guard !ids.isEmpty else { return }
        var entry: [String: Any] = ["title": item.title, "ids": ids]
        if let year = item.year { entry["year"] = year }
        if on { entry["to"] = Status.plantowatch.rawValue }
        let body = try JSONSerialization.data(withJSONObject: [item.kind == .movie ? "movies" : "shows": [entry]])
        let path = on ? "/sync/add-to-list" : "/sync/history/remove"
        try await http.send("POST", try URL.build("\(base)\(path)", query: required), headers: try headers(), body: .json(body))
    }

    // MARK: Scrobbling

    /// `action` is start, pause or stop; `progress` 0…100. Simkl marks the title watched on stop above 80%.
    public func scrobble(_ action: TraktClient.ScrobbleAction, item: MediaItem, episode: (season: Int, number: Int)?, progress: Double) async throws {
        let body = try JSONSerialization.data(withJSONObject: Self.scrobblePayload(item: item, episode: episode, progress: progress))
        try await http.send("POST", try URL.build("\(base)/scrobble/\(action.rawValue)", query: required), headers: try headers(), body: .json(body))
    }

    static func scrobblePayload(item: MediaItem, episode: (season: Int, number: Int)?, progress: Double) -> [String: Any] {
        var ids: [String: Any] = [:]
        if let imdb = item.imdbID { ids["imdb"] = imdb }
        if let tmdb = item.tmdbID { ids["tmdb"] = tmdb }
        var payload: [String: Any] = ["progress": (max(0, min(100, progress)) * 100).rounded() / 100]
        if let episode, item.kind == .series {
            payload["show"] = ["title": item.title, "ids": ids]
            payload["episode"] = ["season": episode.season, "number": episode.number]
        } else {
            payload["movie"] = ["title": item.title, "ids": ids]
        }
        return payload
    }
}
