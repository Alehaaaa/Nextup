import Foundation

/// Each scope has its own feed, but all still use the app's established catalog/video provider.
public enum ClipFeedScope: String, CaseIterable, Identifiable, Codable, Sendable {
    case forYou, movies, shows, watchlist
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .forYou: return "For You"
        case .movies: return "Movies"
        case .shows: return "Shows"
        case .watchlist: return "Watchlist"
        }
    }

    public func includes(_ item: MediaItem) -> Bool {
        switch self {
        case .forYou, .watchlist: return true
        case .movies: return item.kind == .movie
        case .shows: return item.kind == .series
        }
    }
}

/// Explicit discovery feedback, independent of title favorites and history. Stored locally.
public struct ClipFeedback: Codable, Equatable, Sendable {
    public private(set) var preferred: [MediaItem] = []
    public private(set) var hidden: [MediaItem] = []

    public init() {}

    public mutating func record(_ item: MediaItem, interested: Bool) {
        preferred.removeAll { $0.isSameTitle(as: item) }
        hidden.removeAll { $0.isSameTitle(as: item) }
        if interested {
            preferred.insert(item, at: 0)
            preferred = Array(preferred.prefix(40))
        } else {
            hidden.insert(item, at: 0)
            hidden = Array(hidden.prefix(200))
        }
    }

    public func excludes(_ item: MediaItem) -> Bool {
        hidden.contains { $0.isSameTitle(as: item) }
    }
}

/// A queue keeps unprocessed candidates instead of marking an entire page as seen and throwing
/// most of it away. Identity remains stable when IMDb metadata is filled in later.
public struct ClipTitleQueue: Sendable {
    private var titles: [MediaItem] = []
    private var known: Set<String> = []
    public var isEmpty: Bool { titles.isEmpty }
    public var count: Int { titles.count }

    public init() {}

    public mutating func enqueue(_ items: [MediaItem], scope: ClipFeedScope, feedback: ClipFeedback) {
        for item in items where scope.includes(item) && !feedback.excludes(item) {
            guard item.tmdbID != nil, known.insert(Self.key(item)).inserted else { continue }
            titles.append(item)
        }
    }

    public mutating func blendInPersonalized(_ items: [MediaItem], feedback: ClipFeedback) {
        var unique: [MediaItem] = []
        for item in items where !feedback.excludes(item) {
            guard item.tmdbID != nil, known.insert(Self.key(item)).inserted else { continue }
            unique.append(item)
        }
        titles = ClipDiscoveryPolicy.blend(personalized: unique, discovery: titles)
    }

    public mutating func take(_ limit: Int, feedback: ClipFeedback) -> [MediaItem] {
        titles.removeAll { feedback.excludes($0) }
        let count = min(max(0, limit), titles.count)
        let result = Array(titles.prefix(count))
        titles.removeFirst(count)
        return result
    }

    public static func key(_ item: MediaItem) -> String {
        item.tmdbID.map { "\(item.kind.rawValue):tmdb:\($0)" } ?? item.id
    }
}

public enum ClipDiscoveryPolicy {
    /// Actual movie/show scenes are preferred. Trailers and teasers are the fallback. The
    /// optional trailer-only mode avoids full scene clips, not every possible trailer spoiler.
    public static func bestVideos(_ videos: [TMDBClient.Video], trailersOnly: Bool) -> [TMDBClient.Video] {
        let order = trailersOnly ? ["Teaser", "Trailer"] : ["Clip", "Trailer", "Teaser"]
        var seen = Set<String>()
        return videos.enumerated().filter { _, video in
            video.site == "YouTube" && order.contains(video.type) &&
                CobaltClient.isValidVideoID(video.key) && !isTalk(video.name)
        }.sorted { a, b in
            let ra = order.firstIndex(of: a.element.type) ?? 9, rb = order.firstIndex(of: b.element.type) ?? 9
            if ra != rb { return ra < rb }
            let ao = a.element.official ?? false, bo = b.element.official ?? false
            if ao != bo { return ao && !bo }
            return a.offset < b.offset
        }.map(\.element).filter { seen.insert($0.key).inserted }
    }

    private static func isTalk(_ name: String) -> Bool {
        let lower = name.lowercased()
        let words = ["interview", "premiere", "red carpet", "behind the scenes", "behind-the-scenes", "bts", "featurette",
                     "making of", "q&a", "press", "junket", "the cast", "cast of", "reflects", "talks", "discuss",
                     "explains", "reveals", "on set", "set visit", "reaction", "react", "breakdown", "commentary",
                     "director", "vignette", "first look", "sneak peek at", "panel", "comic-con", "comic con",
                     "podcast", "spotlight", "a look at", "exclusive look", "conversation", "in their words",
                     "sit down", "sits down", "chat", "recap", "review", "honest", "bloopers", "gag reel"]
        return words.contains { word in
            lower.range(of: "\\b\(NSRegularExpression.escapedPattern(for: word))\\b", options: .regularExpression) != nil
        }
    }

    /// Interleave personalization with fresh public discoveries so feedback never traps the
    /// viewer in a single series or franchise. Duplicates are removed by ClipTitleQueue.
    public static func blend(personalized: [MediaItem], discovery: [MediaItem]) -> [MediaItem] {
        var result: [MediaItem] = []
        for i in 0..<max(personalized.count, discovery.count) {
            if discovery.indices.contains(i) { result.append(discovery[i]) }
            if personalized.indices.contains(i) { result.append(personalized[i]) }
        }
        return result
    }
}
