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

    /// Newest first, one entry per title. The newest keeps its place and position, and takes the
    /// ids and artwork it lacks from the older copies.
    public static func onePerTitle(_ entries: [WatchProgress]) -> [WatchProgress] {
        var result: [WatchProgress] = []
        for entry in entries.sorted(by: { $0.updatedAt > $1.updatedAt }) {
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
    private let store: DefaultsStore
    private let key = "nextup.continueWatching.v1"
    private let positionsKey = "nextup.playbackPositions.v1"
    private let lock = NSLock()

    public init(store: DefaultsStore = DefaultsStore()) { self.store = store }

    public func all() -> [WatchProgress] {
        lock.lock(); defer { lock.unlock() }
        return WatchProgress.onePerTitle(store.load([WatchProgress].self, key: key) ?? [])
    }

    /// Saved resume position of a movie or episode, under whichever of its ids it was saved.
    public func position(for item: MediaItem, season: Int?, episode: Int?) -> Double? {
        // Continue Watching holds the latest position of the title, whichever id it was played by.
        let entries = all()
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

    public func record(_ progress: WatchProgress) {
        lock.lock(); defer { lock.unlock() }
        var progress = progress
        var list = WatchProgress.onePerTitle(store.load([WatchProgress].self, key: key) ?? [])
        if let old = list.firstIndex(of: progress.item) { progress.item = progress.item.filled(from: list.remove(at: old).item) }

        var positions = store.load([String: Double].self, key: positionsKey) ?? [:]
        for key in progress.item.playbackKeys(season: progress.season, episode: progress.episode) {
            positions[key] = progress.isFinished ? nil : progress.position
        }
        store.save(positions, key: positionsKey)

        // A finished movie leaves the row; a finished episode keeps the show (Next Up) at that point.
        if !(progress.isFinished && progress.item.kind == .movie) {
            list.insert(progress, at: 0)
        }
        store.save(Array(list.sorted { $0.updatedAt > $1.updatedAt }.prefix(Self.cap)), key: key)
    }

    /// Replaces Continue Watching with entries merged from another device.
    public func replaceAll(_ entries: [WatchProgress]) {
        lock.lock(); defer { lock.unlock() }
        var positions = store.load([String: Double].self, key: positionsKey) ?? [:]
        let entries = WatchProgress.onePerTitle(entries)
        for entry in entries where !entry.isFinished {
            for key in entry.item.playbackKeys(season: entry.season, episode: entry.episode) { positions[key] = entry.position }
        }
        store.save(positions, key: positionsKey)
        store.save(Array(entries.prefix(Self.cap)), key: key)
    }

    public func remove(_ item: MediaItem) {
        lock.lock(); defer { lock.unlock() }
        var list = WatchProgress.onePerTitle(store.load([WatchProgress].self, key: key) ?? [])
        if let index = list.firstIndex(of: item) { list.remove(at: index) }
        store.save(list, key: key)
    }
}
