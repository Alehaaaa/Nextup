import Foundation

public enum HistoryTracker: String, Codable, Hashable, Sendable, CaseIterable {
    case trakt, simkl
}

public struct ManualHistoryEdit: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public let tracker: HistoryTracker
    public let account: String
    public var item: MediaItem
    public let season: Int?
    public let episode: Int?
    public let watched: Bool
    public let at: Date

    public init(tracker: HistoryTracker, account: String, item: MediaItem,
                season: Int?, episode: Int?, watched: Bool, at: Date) {
        self.tracker = tracker; self.account = account; self.item = item
        self.season = season; self.episode = episode; self.watched = watched; self.at = at
    }

    /// Latest intent wins per movie or episode, even across two catalog identifiers.
    public static func merging(_ pending: [Self], _ edits: [Self]) -> [Self] {
        var result = pending
        for var edit in edits {
            let matching = result.filter { existing in
                existing.tracker == edit.tracker && existing.account == edit.account
                    && existing.season == edit.season && existing.episode == edit.episode
                    && !Set(WatchedHistory.keys(existing.item)).isDisjoint(with: WatchedHistory.keys(edit.item))
            }
            if matching.contains(where: { $0.at > edit.at }) { continue }
            let ids = Set(matching.map(\.id))
            for prior in matching { edit.item = edit.item.filled(from: prior.item) }
            result.removeAll { ids.contains($0.id) }
            result.append(edit)
        }
        return result
    }

    /// If a tracker cannot safely unwatch a movie, at least cancel its unsent add.
    public static func cancellingSimklMovieAdd(_ pending: [Self], item: MediaItem, account: String) -> [Self] {
        pending.filter {
            $0.tracker != .simkl || $0.account != account || !$0.watched
                || Set(WatchedHistory.keys($0.item)).isDisjoint(with: WatchedHistory.keys(item))
        }
    }

    static func payload(_ edits: [Self], tracker: HistoryTracker, watched: Bool) throws -> Data {
        var movies: [[String: Any]] = []
        var shows: [(item: MediaItem, episodes: [Self])] = []
        let formatter = ISO8601DateFormatter()
        func entry(_ item: MediaItem) -> [String: Any] {
            var ids: [String: Any] = [:]
            if let id = item.imdbID { ids["imdb"] = id }
            if let id = item.tmdbID { ids["tmdb"] = tracker == .simkl ? (String(id) as Any) : id }
            var value: [String: Any] = ["ids": ids]
            if tracker == .simkl, item.kind == .series, item.tmdbID != nil { value["use_tmdb_seasons"] = true }
            return value
        }
        for edit in edits {
            guard edit.tracker == tracker, edit.watched == watched, !WatchedHistory.keys(edit.item).isEmpty else {
                throw HistoryBatchError.invalidEdit
            }
            if edit.item.kind == .movie {
                guard tracker != .simkl || watched else { throw HistoryBatchError.invalidEdit }
                var movie = entry(edit.item)
                if watched { movie["watched_at"] = formatter.string(from: edit.at) }
                movies.append(movie)
            } else {
                // Never turn a missing episode into a whole-season or whole-show deletion.
                guard let season = edit.season, season >= 0, let episode = edit.episode, episode > 0 else {
                    throw HistoryBatchError.invalidEdit
                }
                if let idx = shows.firstIndex(where: { !Set(WatchedHistory.keys($0.item)).isDisjoint(with: WatchedHistory.keys(edit.item)) }) {
                    shows[idx].item = shows[idx].item.filled(from: edit.item)
                    shows[idx].episodes.append(edit)
                } else {
                    shows.append((edit.item, [edit]))
                }
            }
        }
        guard !movies.isEmpty || !shows.isEmpty else { throw HistoryBatchError.invalidEdit }
        let series: [[String: Any]] = shows.map { show in
            var value = entry(show.item)
            let seasons = Dictionary(grouping: show.episodes) { $0.season ?? 0 }
            value["seasons"] = seasons.keys.sorted().map { season in
                let episodes = (seasons[season] ?? []).sorted { ($0.episode ?? 0) < ($1.episode ?? 0) }
                return ["number": season, "episodes": episodes.map { edit -> [String: Any] in
                    var ep: [String: Any] = ["number": edit.episode ?? 0]
                    if watched { ep["watched_at"] = formatter.string(from: edit.at) }
                    return ep
                }]
            }
            return value
        }
        var body: [String: Any] = [:]
        if !movies.isEmpty { body["movies"] = movies }
        if !series.isEmpty { body["shows"] = series }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    static func validateResponse(_ data: Data) throws {
        guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              response["added"] != nil || response["deleted"] != nil || response["existing"] != nil else {
            throw HistoryBatchError.unconfirmed
        }
        if let missing = response["not_found"] as? [String: Any],
           missing.values.contains(where: { ($0 as? [Any])?.isEmpty == false || ($0 as? Int ?? 0) > 0 }) {
            throw HistoryBatchError.partlyRejected
        }
    }
}

public enum HistoryBatchError: Error, Equatable {
    case connectionChanged
    case invalidEdit
    case unconfirmed
    case partlyRejected
}

/// Device-local pending writes. An atomic replacement survives normal quit and relaunch.
public final class ManualHistoryOutboxStore: Sendable {
    private let url: URL

    public init(directory: URL? = nil) {
        let directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nextup", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("manual-history-outbox.json")
    }

    public func load() throws -> [ManualHistoryEdit] {
        do { return try JSONDecoder().decode([ManualHistoryEdit].self, from: Data(contentsOf: url)) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return [] }
    }

    public func save(_ edits: [ManualHistoryEdit]) throws {
        try JSONEncoder().encode(edits).write(to: url, options: .atomic)
    }
}
