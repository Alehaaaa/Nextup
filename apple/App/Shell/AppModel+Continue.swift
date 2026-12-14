import Foundation
import NextupKit

/// One Continue Watching card: a movie or episode in progress, or the episode after a finished one.
struct ContinueCard: Identifiable, Hashable {
    var item: MediaItem
    /// 0…1, 0 for an episode not started yet.
    var progress: Double
    var caption: String
    var date: Date
    var episodeArtwork: EpisodeArtworkRequest? = nil
    var id: String { item.id }
}

/// What follows a finished episode.
enum NextEpisode: Hashable {
    case episode(Episode)
    /// The show has no later episode.
    case none
    /// The episode list couldn't be loaded.
    case unknown
}

extension AppModel {
    /// Continue Watching as shown. Finished titles never stay with a full bar: a movie leaves, and
    /// a show moves on to its next episode, or leaves when there is none out yet.
    func continueCards() -> [ContinueCard] {
        continueWatching().compactMap { entry in
            guard isDone(entry) else {
                var caption = Format.remaining(position: entry.position, duration: entry.duration)
                if let season = entry.season, let episode = entry.episode {
                    caption = Episode.formatLine(season: season, episode: episode, title: entry.episodeTitle)
                }
                return ContinueCard(item: entry.item, progress: entry.fraction, caption: caption, date: entry.updatedAt,
                                    episodeArtwork: EpisodeArtworkRequest(season: entry.season, number: entry.episode, started: entry.position > 0))
            }
            guard let last = lastFinished(entry) else { return nil }
            let line: String
            let artwork: EpisodeArtworkRequest?
            switch nextEpisodes[entry.item.playbackKey(season: last.season, episode: last.episode)] {
            case .episode(let next):
                if let airDate = next.airDate, airDate > Date() { return nil }
                let hidden = next.title.isEmpty || hidesSpoilers(entry.item, season: next.season, episode: next.number)
                line = Episode.formatLine(season: next.season, episode: next.number, title: hidden ? nil : next.title)
                artwork = EpisodeArtworkRequest(episode: next)
            case .unknown:
                line = Episode.formatCode(season: last.season, episode: last.episode + 1)
                artwork = EpisodeArtworkRequest(season: last.season, number: last.episode + 1)
            case .some(.none), nil:
                return nil
            }
            return ContinueCard(item: entry.item, progress: 0, caption: "Next · \(line)", date: entry.updatedAt, episodeArtwork: artwork)
        }
    }

    /// The finished episodes whose next one isn't known yet, for a `.task` id.
    var pendingNextEpisodes: [String] {
        continueWatching().compactMap { entry in
            guard isDone(entry), let last = lastFinished(entry) else { return nil }
            let key = entry.item.playbackKey(season: last.season, episode: last.episode)
            return nextEpisodes[key] == nil ? key : nil
        }
    }

    /// Looks up what follows each finished episode. `again` also asks again about the shows that
    /// had nothing next, or that failed to load.
    func loadNextEpisodes(again: Bool = false) async {
        if again {
            nextEpisodes = nextEpisodes.filter { if case .episode = $0.value { return true } else { return false } }
        }
        for entry in continueWatching() where isDone(entry) {
            guard let last = lastFinished(entry) else { continue }
            let key = entry.item.playbackKey(season: last.season, episode: last.episode)
            guard nextEpisodes[key] == nil else { continue }
            let next = await lookUpNext(after: last, of: entry.item)
            if Task.isCancelled { return }
            nextEpisodes[key] = next
        }
    }

    /// Played past the end mark, or watched (here or on Trakt) since this position was saved.
    private func isDone(_ entry: WatchProgress) -> Bool {
        entry.isFinished || watchedHistory.isWatched(entry.item, season: entry.season, episode: entry.episode, since: entry.updatedAt)
    }

    /// The finished episode, or a later one from the watched history. Nil for a movie.
    private func lastFinished(_ entry: WatchProgress) -> (season: Int, episode: Int)? {
        guard let season = entry.season, let episode = entry.episode else { return nil }
        if let furthest = watchedHistory.furthestEpisode(of: entry.item), (furthest.season, furthest.episode) > (season, episode) { return furthest }
        return (season, episode)
    }

    /// Nothing left to watch: a watched movie, or a show with every episode out so far watched.
    func isCaughtUp(_ item: MediaItem) async -> Bool {
        guard item.kind == .series else { return isMovieWatched(item) }
        guard let last = watchedHistory.furthestEpisode(of: item) else { return false }
        switch await lookUpNext(after: last, of: item) {
        case .none: return true
        case .episode(let next): return next.airDate.map { $0 > Date() } ?? false
        case .unknown: return false
        }
    }

    private func lookUpNext(after last: (season: Int, episode: Int), of item: MediaItem) async -> NextEpisode {
        guard let list = await episodes(of: item, season: last.season), !list.isEmpty else { return .unknown }
        let later = list.filter { $0.number > last.episode }.min { $0.number < $1.number }
        if let later { return .episode(later) }
        let first = await episodes(of: item, season: last.season + 1)?.min { $0.number < $1.number }
        return first.map(NextEpisode.episode) ?? .none
    }
}
