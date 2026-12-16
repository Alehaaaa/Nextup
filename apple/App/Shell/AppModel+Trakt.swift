import Foundation
import NextupKit

/// A title paused on Trakt, with where it was left.
struct TraktPausedEntry: Identifiable, Hashable {
    var item: MediaItem
    var season: Int?
    var episode: Int?
    var episodeTitle: String?
    /// 0…1
    var progress: Double
    /// The next episode of a show from the watched history, not a paused one.
    var upNext = false
    var runtimeMinutes: Int? = nil
    /// When it was paused, or last watched.
    var date: Date?
    var id: String { item.id }
    var episodeArtwork: EpisodeArtworkRequest? { EpisodeArtworkRequest(season: season, number: episode, started: progress > 0) }

    var resumeRoute: EpisodeTitleRoute? {
        makeResumeEpisodeRoute(item, season: season, episode: episode, title: episodeTitle)
    }

    var caption: String {
        var parts: [String] = []
        if upNext { parts.append("Next") }
        if let season, let episode {
            parts.append(upNext ? Episode.formatLine(season: season, episode: episode, title: episodeTitle)
                                : Episode.formatCode(season: season, episode: episode))
        }
        if !upNext {
            if let remaining = Format.remaining(minutes: PlaybackTimeRemaining.minutes(progress: progress, runtimeMinutes: runtimeMinutes)) {
                parts.append(remaining)
            } else if parts.isEmpty {
                parts.append(String(localized: "In progress"))
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// Navigate to a specific episode in the title’s season rail without starting playback.
struct EpisodeTitleRoute: Hashable {
    var item: MediaItem
    var episode: Episode
    var prefersFocusedPlayback = false
}

/// An upcoming episode from the Trakt calendar.
struct CalendarItem: Identifiable, Hashable {
    var item: MediaItem
    var season: Int
    var episode: Int
    var episodeTitle: String?
    var airDate: Date?
    var id: String { item.playbackKey(season: season, episode: episode) }
    var episodeArtwork: EpisodeArtworkRequest? { EpisodeArtworkRequest(season: season, number: episode) }
    var destination: EpisodeTitleRoute {
        EpisodeTitleRoute(item: item, episode: Episode(season: season, number: episode,
                                                     title: episodeTitle ?? "", airDate: airDate))
    }

    static func upcoming(_ entries: [TraktClient.CalendarEntry], after now: Date) -> [CalendarItem] {
        var seen = Set<String>()
        return entries.compactMap { entry -> (TraktClient.CalendarEntry, Date)? in
            guard let date = entry.first_aired, date > now else { return nil }
            return (entry, date)
        }
        .sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            if lhs.0.episode.season != rhs.0.episode.season { return lhs.0.episode.season < rhs.0.episode.season }
            return lhs.0.episode.number < rhs.0.episode.number
        }
        .compactMap { pair in
            let (entry, date) = pair
            let show = MediaItem(kind: .series, tmdbID: entry.show.ids.tmdb, imdbID: entry.show.ids.imdb,
                                 title: entry.show.title, year: entry.show.year)
            let showKey = entry.show.ids.trakt.map { "trakt:\($0)" } ?? show.id
            guard seen.insert(showKey).inserted else { return nil }
            return CalendarItem(item: show, season: entry.episode.season, episode: entry.episode.number,
                                episodeTitle: entry.episode.title, airDate: date)
        }
    }

    var caption: String {
        var parts = [Episode.formatCode(season: season, episode: episode)]
        if let airDate {
            let calendar = Calendar.current
            if calendar.isDateInToday(airDate) { parts.append(String(localized: "Today")) }
            else if calendar.isDateInTomorrow(airDate) { parts.append(String(localized: "Tomorrow")) }
            else { parts.append(airDate.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))) }
        }
        return parts.joined(separator: " · ")
    }
}

extension AppModel {
    /// Episodes of followed shows airing in the next two weeks, soonest first. Only the next
    /// episode of each show is kept.
    func traktCalendar() async throws -> [CalendarItem] {
        guard trakt.isSignedIn else { return [] }
        let revision = accountsRevision
        let entries = try await trakt.calendar()
        guard !Task.isCancelled, accountsRevision == revision else { throw CancellationError() }
        var items = CalendarItem.upcoming(entries, after: Date())
        let withArt = await tmdb.withArtwork(items.map(\.item))
        guard !Task.isCancelled, accountsRevision == revision else { throw CancellationError() }
        for index in items.indices { items[index].item = withArt[index] }
        return items
    }

    /// The Trakt watchlist as titles, newest additions first (Trakt's order).
    func traktWatchlistItems() async throws -> [MediaItem] {
        guard trakt.isSignedIn else { return [] }
        let items: [MediaItem] = try await trakt.watchlist().compactMap { entry in
            let kind: MediaKind = entry.type == "movie" ? .movie : .series
            guard let title = entry.movie ?? entry.show else { return nil }
            return MediaItem(kind: kind, tmdbID: title.ids.tmdb, imdbID: title.ids.imdb, title: title.title, year: title.year)
        }
        return await tmdb.withArtwork(items)
    }

    /// Trakt's Continue Watching: what is paused on any Trakt app, and the next episode of shows
    /// watched recently, newest first, one entry per title.
    func traktContinueWatching() async throws -> [TraktPausedEntry] {
        async let paused = traktPaused()
        async let upNext = traktUpNext()
        let pausedEntries = try await paused
        var byID: [String: TraktPausedEntry] = [:]
        for entry in pausedEntries + (await upNext) {
            if let existing = byID[entry.id], (existing.date ?? .distantPast) >= (entry.date ?? .distantPast) { continue }
            byID[entry.id] = entry
        }
        return byID.values.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Movies and episodes paused on Trakt, most recent first, one entry per title.
    func traktPaused(includeArtwork: Bool = true) async throws -> [TraktPausedEntry] {
        guard trakt.isSignedIn else { return [] }
        let revision = accountsRevision
        await refreshWatchedHistory()
        guard revision == accountsRevision, !Task.isCancelled else { return [] }
        var seen = Set<String>()
        var entries: [TraktPausedEntry] = try await trakt.playback()
            .sorted { ($0.paused_at ?? .distantPast) > ($1.paused_at ?? .distantPast) }
            .compactMap { entry -> TraktPausedEntry? in
                let item: MediaItem
                if let movie = entry.movie {
                    item = MediaItem(kind: .movie, tmdbID: movie.ids.tmdb, imdbID: movie.ids.imdb, title: movie.title, year: movie.year)
                } else if let show = entry.show {
                    item = MediaItem(kind: .series, tmdbID: show.ids.tmdb, imdbID: show.ids.imdb, title: show.title, year: show.year)
                } else {
                    return nil
                }
                guard seen.insert(item.id).inserted else { return nil }
                // Trakt can keep a finished title as paused; Up Next carries the show on instead.
                guard entry.progress < 90, !watchedHistory.isWatched(item, season: entry.episode?.season, episode: entry.episode?.number,
                                                                     since: entry.paused_at ?? .distantPast) else { return nil }
                return TraktPausedEntry(item: item, season: entry.episode?.season, episode: entry.episode?.number,
                                        episodeTitle: entry.episode?.title, progress: entry.progress / 100, date: entry.paused_at)
            }
        guard revision == accountsRevision, !Task.isCancelled else { return [] }
        let movies = entries.filter { $0.item.kind == .movie }
        if traktMovieCardProgress?.accounts != revision || traktMovieCardProgress?.entries != movies {
            traktMovieCardProgress = (revision, movies)
        }
        guard includeArtwork else { return entries }
        let metadata = tmdb
        let originalItems = entries.map(\.item)
        async let artwork = metadata.withArtwork(originalItems)
        if metadata.isConfigured {
            // Bound the extra lookups on Home. Episode runtime must come from the actual
            // episode, never a series average. Metadata requests share the usual TMDB cache.
            let candidates = entries.indices.filter { entries[$0].item.tmdbID != nil }.prefix(8)
            let runtimes = await withTaskGroup(of: (Int, Int?).self) { group in
                for index in candidates {
                    guard let id = entries[index].item.tmdbID else { continue }
                    let kind = entries[index].item.kind
                    let season = entries[index].season
                    let number = entries[index].episode
                    group.addTask {
                        if kind == .movie {
                            let detail = try? await metadata.detail(kind: .movie, tmdbID: id)
                            return (index, detail?.runtimeMinutes)
                        }
                        guard let season, let number else { return (index, nil) }
                        let episodes = try? await metadata.season(tmdbID: id, number: season)
                        return (index, episodes?.first(where: { $0.number == number })?.runtimeMinutes)
                    }
                }
                var found: [Int: Int] = [:]
                for await (index, runtime) in group { found[index] = runtime }
                return found
            }
            for (index, runtime) in runtimes { entries[index].runtimeMinutes = runtime }
        }
        let items = await artwork
        for index in entries.indices { entries[index].item = items[index] }
        return entries
    }
}
