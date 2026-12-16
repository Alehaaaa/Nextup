import Foundation

/// How far the user got in one movie or episode.
public struct WatchProgress: Codable, Hashable, Sendable, Identifiable {
    public var item: MediaItem
    public var season: Int?
    public var episode: Int?
    public var episodeTitle: String?
    public var position: Double
    public var duration: Double
    public var updatedAt: Date

    public init(item: MediaItem, season: Int? = nil, episode: Int? = nil, episodeTitle: String? = nil,
                position: Double, duration: Double, updatedAt: Date = Date()) {
        self.item = item
        self.season = season
        self.episode = episode
        self.episodeTitle = episodeTitle
        self.position = position
        self.duration = duration
        self.updatedAt = updatedAt
    }

    /// One entry per title: the latest episode of a show replaces earlier ones.
    public var id: String { item.id }
    public var playbackKey: String { item.playbackKey(season: season, episode: episode) }

    public var fraction: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
    /// Matches the Flutter app: past 90% counts as finished.
    public var isFinished: Bool { fraction >= 0.9 }

    private static func isPreferred(_ a: WatchProgress, _ b: WatchProgress) -> Bool {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
        if a.season != b.season { return (a.season ?? -1) > (b.season ?? -1) }
        if a.episode != b.episode { return (a.episode ?? -1) > (b.episode ?? -1) }
        if a.isFinished != b.isFinished { return a.isFinished }
        if a.position != b.position { return a.position > b.position }
        return a.item.id < b.item.id
    }

    /// Newest first, one entry per title. The newest keeps its place and position, and takes the
    /// ids and artwork it lacks from the older copies.
    public static func onePerTitle(_ entries: [WatchProgress]) -> [WatchProgress] {
        var result: [WatchProgress] = []
        for entry in entries.sorted(by: Self.isPreferred) {
            guard let first = result.firstIndex(where: { $0.item.isSameTitle(as: entry.item) }) else {
                result.append(entry)
                continue
            }
            result[first].item = result[first].item.filled(from: entry.item)
            // The ids just gained can show that a later entry is this title too.
            while let extra = result.indices.first(where: { $0 > first && result[$0].item.isSameTitle(as: result[first].item) }) {
                result[first].item = result[first].item.filled(from: result[extra].item)
                result.remove(at: extra)
            }
        }
        return result
    }
}

extension Array where Element == WatchProgress {
    /// The entry for a title: by a shared id if any has one, else by title and year.
    public func firstIndex(of item: MediaItem) -> Int? {
        let keys = Set(item.playbackKeys(season: nil, episode: nil))
        return firstIndex { !keys.isDisjoint(with: $0.item.playbackKeys(season: nil, episode: nil)) }
            ?? firstIndex { $0.item.isSameTitle(as: item) }
    }
}

/// Local Continue Watching, capped like the Flutter app (50 entries).
public final class WatchProgressStore: @unchecked Sendable {
    public static let cap = 50
    public static let finishedMovieCap = 200
    private let store: DefaultsStore
    private let key = "nextup.continueWatching.v1"
    private let visibilityKey = "nextup.continueWatching.visibility.v1"
    private let positionsKey = "nextup.playbackPositions.v1"
    private let lock = NSLock()

    public init(store: DefaultsStore = DefaultsStore()) { self.store = store }

    public func all() -> [WatchProgress] {
        syncSnapshot().filter { !($0.isFinished && $0.item.kind == .movie) }
    }

    /// Includes finished movies as tombstones; callers presenting the rail use `all()`.
    public func syncSnapshot() -> [WatchProgress] {
        lock.lock(); defer { lock.unlock() }
        return WatchProgress.onePerTitle(store.load([WatchProgress].self, key: key) ?? [])
    }

    public func visibility() -> [ResumeVisibility] {
        lock.lock(); defer { lock.unlock() }
        return store.load([ResumeVisibility].self, key: visibilityKey) ?? []
    }

    public func setVisibility(_ values: [ResumeVisibility]) {
        lock.lock(); defer { lock.unlock() }
        let existing = store.load([ResumeVisibility].self, key: visibilityKey) ?? []
        store.save(ResumeVisibility.merged(existing + values), key: visibilityKey)
    }

    public static func capped(_ values: [WatchProgress]) -> [WatchProgress] {
        let ordered = WatchProgress.onePerTitle(values)
        let active = ordered.filter { !($0.isFinished && $0.item.kind == .movie) }.prefix(cap)
        let finished = ordered.filter { $0.isFinished && $0.item.kind == .movie }.prefix(finishedMovieCap)
        return (Array(active) + Array(finished)).sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Saved resume position of a movie or episode, under whichever of its ids it was saved.
    public func position(for item: MediaItem, season: Int?, episode: Int?) -> Double? {
        // Continue Watching holds the latest position of the title, whichever id it was played by.
        let entries = syncSnapshot()
        if let entry = entries.firstIndex(of: item).map({ entries[$0] }), entry.season == season, entry.episode == episode {
            return entry.isFinished ? nil : entry.position
        }
        lock.lock(); defer { lock.unlock() }
        let positions = store.load([String: Double].self, key: positionsKey) ?? [:]
        return item.playbackKeys(season: season, episode: episode).lazy.compactMap { positions[$0] }.first
    }

    /// Saved resume position for a specific movie or episode, in seconds.
    public func position(for playbackKey: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return store.load([String: Double].self, key: positionsKey)?[playbackKey]
    }

    private static func isOlder(_ a: WatchProgress, than b: WatchProgress) -> Bool { a.updatedAt < b.updatedAt }

    public func record(_ progress: WatchProgress) {
        lock.lock(); defer { lock.unlock() }
        var progress = progress
        var list = WatchProgress.onePerTitle(store.load([WatchProgress].self, key: key) ?? [])
        if let old = list.firstIndex(of: progress.item) {
            // A delayed player write must not undo a newer cross-device position.
            guard !Self.isOlder(progress, than: list[old]) else { return }
            progress.item = progress.item.filled(from: list.remove(at: old).item)
        }

        var positions = store.load([String: Double].self, key: positionsKey) ?? [:]
        for key in progress.item.playbackKeys(season: progress.season, episode: progress.episode) {
            positions[key] = progress.isFinished ? nil : progress.position
        }
        store.save(positions, key: positionsKey)

        // Retain finished movies as merge tombstones; the row filters them out.
        list.insert(progress, at: 0)
        store.save(Self.capped(list), key: key)
    }

    /// Replaces Continue Watching with entries merged from another device.
    public func replaceAll(_ entries: [WatchProgress]) {
        lock.lock(); defer { lock.unlock() }
        var positions = store.load([String: Double].self, key: positionsKey) ?? [:]
        let local = store.load([WatchProgress].self, key: key) ?? []
        let entries = Self.capped(local + entries)
        for entry in entries {
            for key in entry.item.playbackKeys(season: entry.season, episode: entry.episode) { positions[key] = entry.isFinished ? nil : entry.position }
        }
        store.save(positions, key: positionsKey)
        store.save(entries, key: key)
    }

    /// A manual reset also removes old seek positions for the affected episodes.
    public func clearPositions(for item: MediaItem, season: Int, episodes: [Int]) {
        lock.lock(); defer { lock.unlock() }
        var positions = store.load([String: Double].self, key: positionsKey) ?? [:]
        for episode in episodes {
            for key in item.playbackKeys(season: season, episode: episode) { positions[key] = nil }
        }
        store.save(positions, key: positionsKey)
    }

    public func remove(_ item: MediaItem) {
        lock.lock(); defer { lock.unlock() }
        var list = WatchProgress.onePerTitle(store.load([WatchProgress].self, key: key) ?? [])
        if let index = list.firstIndex(of: item) { list.remove(at: index) }
        store.save(list, key: key)
    }
}
