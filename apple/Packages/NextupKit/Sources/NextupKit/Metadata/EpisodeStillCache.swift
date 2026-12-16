import Foundation

/// Reuses a resolved still when a Home card leaves and re-enters the lazy stack.
public struct EpisodeStillCache {
    public struct Key: Hashable {
        public let title: String
        public let season: Int
        public let episode: Int
        public let accounts: Int

        public init(title: String, season: Int, episode: Int, accounts: Int) {
            self.title = title
            self.season = season
            self.episode = episode
            self.accounts = accounts
        }
    }

    public struct Entry {
        public let url: URL?
        var checkedAt: Date

        public func isFresh(at now: Date) -> Bool {
            let age = now.timeIntervalSince(checkedAt)
            return age >= 0 && age < (url == nil ? 60 : 20 * 60)
        }
    }

    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private let capacity: Int

    public init(capacity: Int = 160) { self.capacity = max(1, capacity) }

    public subscript(key: Key) -> Entry? { entries[key] }

    @discardableResult
    public mutating func remember(_ url: URL?, for key: Key, at now: Date) -> Entry {
        let value = Entry(url: url, checkedAt: now)
        entries[key] = value
        order.removeAll { $0 == key }
        order.append(key)
        if order.count > capacity { entries.removeValue(forKey: order.removeFirst()) }
        return value
    }
}
