import Foundation

/// What has been watched: Trakt's full history (replaced on each sync) plus what was finished or
/// marked on this device. Looked up by IMDb id or TMDB id, so titles from any source match.
public struct WatchedHistory: Codable, Sendable, Equatable {
    public struct Movie: Codable, Sendable, Equatable {
        public var item: MediaItem
        public var lastWatchedAt: Date?
        public init(item: MediaItem, lastWatchedAt: Date?) { self.item = item; self.lastWatchedAt = lastWatchedAt }
    }

    public struct Show: Codable, Sendable, Equatable {
        public var item: MediaItem
        public var traktID: Int?
        /// `season:episode` keys.
        public var episodes: [String]
        public var lastWatchedAt: Date?
        public init(item: MediaItem, traktID: Int? = nil, episodes: [String], lastWatchedAt: Date?) {
            self.item = item
            self.traktID = traktID
            self.episodes = episodes
            self.lastWatchedAt = lastWatchedAt
        }
    }

    public struct Snapshot: Codable, Sendable, Equatable {
        public var movies: [Movie] = []
        public var shows: [Show] = []
        public init(movies: [Movie] = [], shows: [Show] = []) { self.movies = movies; self.shows = shows }
    }

    public var trakt = Snapshot()
    public var local = Snapshot()
    /// Trakt's last watched/hidden activity when `trakt` was fetched.
    public var traktActivity: String?
    /// Episodes marked unwatched by hand, so a later episode in progress doesn't count them as seen.
    var unwatched: Set<String>?
    private var unwatchedAt: [String: Date]?

    public init(trakt: Snapshot = Snapshot(), local: Snapshot = Snapshot(), traktActivity: String? = nil) {
        self.trakt = trakt
        self.local = local
        self.traktActivity = traktActivity
    }

    public static func episodeKey(season: Int, episode: Int) -> String { "\(season):\(episode)" }

    /// The ids a title can be matched by.
    public static func keys(_ item: MediaItem) -> [String] {
        [item.imdbID.map { "imdb:\($0)" }, item.tmdbID.map { "tmdb:\(item.kind.rawValue):\($0)" }].compactMap { $0 }
    }

    // MARK: Lookups

    private func shows(matching item: MediaItem) -> [Show] {
        let keys = Set(Self.keys(item))
        return (trakt.shows + local.shows).filter { !keys.isDisjoint(with: Self.keys($0.item)) }
    }

    public func isMovieWatched(_ item: MediaItem) -> Bool {
        let keys = Set(Self.keys(item))
        guard !keys.isEmpty else { return false }
        return (trakt.movies + local.movies).contains { !keys.isDisjoint(with: Self.keys($0.item)) }
    }

    private static func unwatchedKeys(_ item: MediaItem, _ episodes: [(Int, Int)]) -> [String] {
        keys(item).flatMap { key in episodes.map { "\(key)|\(episodeKey(season: $0.0, episode: $0.1))" } }
    }

    public func isMarkedUnwatched(_ item: MediaItem, season: Int, episode: Int) -> Bool {
        guard let unwatched, !unwatched.isEmpty else { return false }
        return !unwatched.isDisjoint(with: Self.unwatchedKeys(item, [(season, episode)]))
    }

    /// A stale resume copied in from another device cannot undo a manual reset.
    /// Starting that episode again after the reset is still a valid resume.
    public func permitsResume(_ entry: WatchProgress, for item: MediaItem) -> Bool {
        guard let season = entry.season, let episode = entry.episode else { return true }
        let keys = Self.unwatchedKeys(item, [(season, episode)]).filter { unwatched?.contains($0) == true }
        guard !keys.isEmpty else { return true }
        return keys.allSatisfy { key in
            guard let reset = unwatchedAt?[key] else { return false }
            return entry.updatedAt > reset
        }
    }

    private func effectiveEpisodes(_ episodes: Set<String>, for item: MediaItem) -> Set<String> {
        guard let unwatched, !unwatched.isEmpty else { return episodes }
        let prefixes = Self.keys(item).map { $0 + "|" }
        return episodes.filter { episode in !prefixes.contains { unwatched.contains($0 + episode) } }
    }

    /// Watched since `date`: a movie, or this episode of a show. A position saved before that is
    /// left over; one saved after it is the title being watched again.
    public func isWatched(_ item: MediaItem, season: Int?, episode: Int?, since date: Date) -> Bool {
        guard let season, let episode else {
            let keys = Set(Self.keys(item))
            return (trakt.movies + local.movies).contains { !keys.isDisjoint(with: Self.keys($0.item)) && ($0.lastWatchedAt ?? .distantPast) >= date }
        }
        guard !isMarkedUnwatched(item, season: season, episode: episode) else { return false }
        let key = Self.episodeKey(season: season, episode: episode)
        return shows(matching: item).contains { $0.episodes.contains(key) && ($0.lastWatchedAt ?? .distantPast) >= date }
    }

    public func watchedEpisodes(of item: MediaItem) -> Set<String> {
        effectiveEpisodes(Set(shows(matching: item).flatMap(\.episodes)), for: item)
    }

    /// Indexed once when history changes, not scanned for each lazy grid tile.
    public func watchedSeriesIndex() -> [String: Set<String>] {
        var index: [String: Set<String>] = [:]
        for show in trakt.shows + local.shows where !show.episodes.isEmpty {
            let episodes = effectiveEpisodes(Set(show.episodes), for: show.item)
            for key in Self.keys(show.item) {
                index[key, default: []].formUnion(episodes)
            }
        }
        return index
    }

    public func isEpisodeWatched(_ item: MediaItem, season: Int, episode: Int) -> Bool {
        watchedEpisodes(of: item).contains(Self.episodeKey(season: season, episode: episode))
    }

    /// The furthest episode watched (specials ignored), for "Next" when nothing is in progress.
    public func furthestEpisode(of item: MediaItem) -> (season: Int, episode: Int)? {
        watchedEpisodes(of: item)
            .compactMap { key -> (Int, Int)? in
                let parts = key.split(separator: ":").compactMap { Int($0) }
                return parts.count == 2 && parts[0] > 0 ? (parts[0], parts[1]) : nil
            }
            .max { $0 < $1 }
            .map { (season: $0.0, episode: $0.1) }
    }

    /// Movies and shows by when they were last watched, newest first, one entry per title.
    public func recentlyWatched(limit: Int = 30) -> [(item: MediaItem, at: Date)] {
        var entries: [(MediaItem, Date)] = []
        for movie in trakt.movies + local.movies { entries.append((movie.item, movie.lastWatchedAt ?? .distantPast)) }
        for show in trakt.shows + local.shows { entries.append((show.item, show.lastWatchedAt ?? .distantPast)) }
        var seen = Set<String>()
        return entries.sorted { $0.1 > $1.1 }
            .filter { entry in
                let keys = Self.keys(entry.0)
                guard !keys.isEmpty, keys.allSatisfy({ !seen.contains($0) }) else { return false }
                keys.forEach { seen.insert($0) }
                return true
            }
            .prefix(limit)
            .map { (item: $0.0, at: $0.1) }
    }

    /// Trakt shows by last watched, newest first, with their Trakt ids (for progress lookups).
    public func recentTraktShows(limit: Int) -> [Show] {
        Array(trakt.shows.sorted { ($0.lastWatchedAt ?? .distantPast) > ($1.lastWatchedAt ?? .distantPast) }.prefix(limit))
    }

    // MARK: Changes

    /// Marks a movie, or episodes of a show, as watched or not, in `snapshot`.
    static func set(_ watched: Bool, item: MediaItem, episodes: [(Int, Int)], in snapshot: inout Snapshot, at date: Date) {
        let keys = Set(Self.keys(item))
        if item.kind == .movie {
            snapshot.movies.removeAll { !keys.isDisjoint(with: Self.keys($0.item)) }
            if watched { snapshot.movies.append(Movie(item: item, lastWatchedAt: date)) }
            return
        }
        let wanted = Set(episodes.map { episodeKey(season: $0.0, episode: $0.1) })
        if let index = snapshot.shows.firstIndex(where: { !keys.isDisjoint(with: Self.keys($0.item)) }) {
            var show = snapshot.shows[index]
            if watched {
                show.episodes = Array(Set(show.episodes).union(wanted)).sorted()
                show.lastWatchedAt = date
            } else {
                show.episodes.removeAll { wanted.contains($0) }
            }
            snapshot.shows[index] = show
        } else if watched {
            snapshot.shows.append(Show(item: item, episodes: wanted.sorted(), lastWatchedAt: date))
        }
    }

    /// Keep a refresh from rolling back edits the user already sees locally, while the
    /// active Trakt account still has unacknowledged writes.
    public static func applyingPendingTrakt(_ edits: [ManualHistoryEdit], to snapshot: Snapshot) -> Snapshot {
        var result = snapshot
        for edit in edits where edit.tracker == .trakt {
            if edit.item.kind == .movie {
                set(edit.watched, item: edit.item, episodes: [], in: &result, at: edit.at)
            } else if let season = edit.season, let episode = edit.episode {
                set(edit.watched, item: edit.item, episodes: [(season, episode)], in: &result, at: edit.at)
            }
        }
        return result
    }

    /// Records a change on this device, and in the Trakt copy too so the screen agrees with Trakt
    /// before the next sync. Unwatching clears both.
    public mutating func set(_ watched: Bool, item: MediaItem, episodes: [(season: Int, episode: Int)] = [],
                             alsoTrakt: Bool, at date: Date = Date()) {
        let pairs = episodes.map { ($0.season, $0.episode) }
        let marks = Self.unwatchedKeys(item, pairs)
        unwatched = watched ? (unwatched ?? []).subtracting(marks) : (unwatched ?? []).union(marks)
        if !marks.isEmpty {
            var dates = unwatchedAt ?? [:]
            for key in marks { dates[key] = watched ? nil : date }
            unwatchedAt = dates.isEmpty ? nil : dates
        }
        if watched {
            Self.set(true, item: item, episodes: pairs, in: &local, at: date)
            if alsoTrakt { Self.set(true, item: item, episodes: pairs, in: &trakt, at: date) }
        } else {
            Self.set(false, item: item, episodes: pairs, in: &local, at: date)
            Self.set(false, item: item, episodes: pairs, in: &trakt, at: date)
        }
    }
}

/// Keeps `WatchedHistory` in a file in Application Support (it can be large).
public final class WatchedHistoryStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var cached: WatchedHistory?

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nextup", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = base.appendingPathComponent("watched-history.json")
    }

    public var history: WatchedHistory {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let loaded = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(WatchedHistory.self, from: $0) } ?? WatchedHistory()
        cached = loaded
        return loaded
    }

    public func update(_ change: (inout WatchedHistory) -> Void) {
        var value = history
        change(&value)
        lock.lock(); defer { lock.unlock() }
        cached = value
        if let data = try? JSONEncoder().encode(value) { try? data.write(to: url, options: .atomic) }
    }
}

/// Aired regular episodes, bounded by the provider's last aired episode rather than the
/// announced season size. With incomplete coverage the caller keeps ordinary tile metadata.
public struct SeriesWatchCoverage: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case remaining(Int)
        case caughtUp
        case finished
    }

    private let counts: [Int: Int]
    private let hasEnded: Bool

    public init?(seasonCounts: [Int: Int], lastAiredSeason: Int, lastAiredEpisode: Int, hasEnded: Bool) {
        guard (1...200).contains(lastAiredSeason), (1...10_000).contains(lastAiredEpisode),
              let latestSize = seasonCounts[lastAiredSeason], (lastAiredEpisode...10_000).contains(latestSize) else { return nil }
        var counts = [lastAiredSeason: lastAiredEpisode]
        for season in 1..<lastAiredSeason {
            guard let count = seasonCounts[season], (1...10_000).contains(count) else { return nil }
            counts[season] = count
        }
        self.counts = counts
        // An ended status alone doesn't prove that all announced regular episodes have aired.
        self.hasEnded = hasEnded && lastAiredEpisode == latestSize
            && !seasonCounts.contains { $0.key > lastAiredSeason && $0.value > 0 }
    }

    public func state(watched: Set<String>) -> State? {
        let seen = watched.reduce(0) { total, key in
            let numbers = key.split(separator: ":", omittingEmptySubsequences: false)
            guard numbers.count == 2, let season = Int(numbers[0]), let episode = Int(numbers[1]),
                  let count = counts[season], (1...count).contains(episode),
                  key == WatchedHistory.episodeKey(season: season, episode: episode) else { return total }
            return total + 1
        }
        guard seen > 0 else { return nil }
        let remaining = counts.values.reduce(0, +) - seen
        if remaining > 0 { return .remaining(remaining) }
        return hasEnded ? .finished : .caughtUp
    }
}
