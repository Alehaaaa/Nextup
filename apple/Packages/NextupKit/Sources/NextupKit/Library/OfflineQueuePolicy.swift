import Foundation

/// Pure admission and episode ordering rules for automatic offline downloads.
public enum OfflineQueuePolicy {
    public static let gigabyte: Int64 = 1_000_000_000
    private static let unknownSizeReservation = gigabyte
    private static let freeSpaceReserve = gigabyte / 2
    public static let watchedGrace: TimeInterval = 24 * 60 * 60

    public static func reservation(expected: Int64, received: Int64 = 0) -> Int64 {
        max(received, expected > 0 ? expected : unknownSizeReservation)
    }

    /// Compare by subtraction so a large/malformed size can't overflow the accounting.
    public static func fits(_ bytes: Int64, committed: [Int64], budgetGB: Int) -> Bool {
        guard budgetGB > 0 else { return true }
        var remaining = Int64(min(budgetGB, 1_000_000)) * gigabyte
        for value in committed {
            guard value <= remaining else { return false }
            remaining -= max(value, 0)
        }
        return bytes <= remaining
    }

    public static func hasDiskSpace(for bytes: Int64, free: Int64?) -> Bool {
        guard let free else { return true }
        return free > freeSpaceReserve && bytes <= free - freeSpaceReserve
    }

    public static func cleanupIsDue(watchedSince: Date?, now: Date) -> Bool {
        watchedSince.map { now.timeIntervalSince($0) >= watchedGrace } ?? false
    }

    /// Sort and deduplicate the provider's season, and never advance past an episode not out yet.
    public static func airedEpisodes(_ entries: [Episode], season: Int, after number: Int, asOf now: Date)
        -> (episodes: [Episode], reachedFuture: Bool) {
        var seen = Set<Int>()
        let sorted = entries.filter { $0.season == season && $0.number > number }
            .sorted { $0.number < $1.number }
        var aired: [Episode] = []
        for episode in sorted where seen.insert(episode.number).inserted {
            if let date = episode.airDate, date > now { return (aired, true) }
            aired.append(episode)
        }
        return (aired, false)
    }
}
