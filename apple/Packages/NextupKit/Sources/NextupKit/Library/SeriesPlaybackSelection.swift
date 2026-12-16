import Foundation

/// One decision for the Play label, exact episode target, and initial season.
public enum SeriesPlaybackSelection: Equatable, Sendable {
    case start(season: Int)
    case next(season: Int, episode: Int)
    case resume(season: Int, episode: Int)
    case replay(season: Int)

    public var target: (season: Int, episode: Int) {
        switch self {
        case .start(let season), .replay(let season): (season, 1)
        case .next(let season, let episode), .resume(let season, let episode): (season, episode)
        }
    }

    public var continuation: (season: Int, episode: Int, resume: Bool)? {
        switch self {
        case .next(let season, let episode): (season, episode, false)
        case .resume(let season, let episode): (season, episode, true)
        case .start, .replay: nil
        }
    }

    public static func resolve(item: MediaItem, seasons: [SeasonSummary],
                               history: WatchedHistory, progress: WatchProgress?) -> Self {
        let regular = seasons.filter { $0.number > 0 }.sorted { $0.number < $1.number }
        let first = regular.first?.number ?? 1
        let watchedEpisodes = history.watchedEpisodes(of: item)
        var watched = history.furthestEpisode(of: item)
        var active: (season: Int, episode: Int)?
        if let progress, let season = progress.season, let episode = progress.episode,
           season > 0, episode > 0, history.permitsResume(progress, for: item) {
            let served = (season, episode)
            let current = watched.map { ($0.season, $0.episode) }
            let finished = progress.isFinished
                || history.isWatched(item, season: season, episode: episode, since: progress.updatedAt)
            if !finished { active = (season, episode) }
            if finished, current.map({ served > $0 }) ?? true { watched = (season, episode) }
        }

        func selection(season: Int, episode: Int) -> Self {
            active?.season == season && active?.episode == episode
                ? .resume(season: season, episode: episode)
                : .next(season: season, episode: episode)
        }

        // A later old completion must not jump over a manual reset in the active season.
        if let last = watched, (1...10_000).contains(last.episode),
           let reset = (1...last.episode).first(where: {
               history.isMarkedUnwatched(item, season: last.season, episode: $0)
           }) {
            return selection(season: last.season, episode: reset)
        }

        if let active, watched.map({ (active.season, active.episode) >= ($0.season, $0.episode) }) ?? true {
            return .resume(season: active.season, episode: active.episode)
        }
        guard let last = watched else { return .start(season: first) }
        if let summary = regular.first(where: { $0.number == last.season }), summary.episodeCount > 0,
           last.episode >= summary.episodeCount {
            if let next = regular.first(where: { $0.number > last.season }) {
                return .next(season: next.number, episode: 1)
            }
            // The finale being watched does not make the entire final season watched.
            // Check explicit history when available; a lone completed position can still
            // represent a show previously watched outside a tracker.
            if (1...10_000).contains(summary.episodeCount),
               watchedEpisodes.contains(where: { $0.hasPrefix("\(last.season):") }),
               let firstMissing = (1...summary.episodeCount).first(where: {
                   $0 != last.episode
                   && !watchedEpisodes.contains(WatchedHistory.episodeKey(season: last.season, episode: $0))
               }) {
                return selection(season: last.season, episode: firstMissing)
            }
            return .replay(season: first)
        }
        return selection(season: last.season, episode: last.episode + 1)
    }
}
