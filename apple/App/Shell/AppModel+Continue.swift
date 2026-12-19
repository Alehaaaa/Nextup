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
    var episodeTitle: String? = nil
    var id: String { item.id }
    var episodeRoute: EpisodeTitleRoute? {
        makeResumeEpisodeRoute(item, season: episodeArtwork?.season, episode: episodeArtwork?.number, title: episodeTitle)
    }
}

/// What follows a finished episode.
enum NextEpisode: Hashable {
    case episode(Episode)
    /// The show has no later episode.
    case none
    /// The episode list couldn't be loaded.
    case unknown
}

func makeResumeEpisodeRoute(_ item: MediaItem, season: Int?, episode: Int?, title: String?) -> EpisodeTitleRoute? {
    guard let season, let episode else { return nil }
    return EpisodeTitleRoute(item: item, episode: Episode(season: season, number: episode, title: title ?? ""), prefersFocusedPlayback: true)
}

extension AppModel {
    /// This device's progress and Trakt's (paused anywhere, or the next episode of a show watched
    /// elsewhere) by date, one card per title: whichever saw the title last wins.
    func mergedContinueWatching(kind: MediaKind? = nil, paused: [TraktPausedEntry]) -> [MergedResume] {
        var merged: [(card: MergedResume, date: Date)] = continueCards().filter { kind == nil || $0.item.kind == kind }.map { card in
            (MergedResume(item: card.item, progress: card.progress, caption: card.caption, localItem: card.item,
                          episodeArtwork: card.episodeArtwork, episodeRoute: card.episodeRoute), card.date)
        }
        guard kind == nil, !paused.isEmpty else { return merged.map(\.card) }
        let hidden = hiddenResumeTitles()
        for entry in paused where !hidden.contains(where: { $0.isSameTitle(as: entry.item) }) {
            let date = entry.date ?? .distantPast
            if let index = merged.firstIndex(where: { $0.card.item.isSameTitle(as: entry.item) }) {
                guard date > merged[index].date else { continue }
                // Keep the Remove action, but use the winning entry’s episode and fill missing show art.
                merged[index].card.item = merged[index].card.item.filled(from: entry.item)
                merged[index].card.episodeArtwork = entry.episodeArtwork?.retainingStill(
                    from: merged[index].card.episodeArtwork)
                merged[index].card.episodeRoute = entry.resumeRoute
                merged[index].card.progress = entry.progress
                merged[index].card.caption = entry.caption
                merged[index].date = date
            } else {
                merged.append((MergedResume(item: entry.item, progress: entry.progress, caption: entry.caption, localItem: nil,
                                            episodeArtwork: entry.episodeArtwork, episodeRoute: entry.resumeRoute), date))
            }
        }
        return merged.sorted { $0.date > $1.date }.map(\.card)
    }

    func hiddenResumeTitles() -> [MediaItem] {
        _ = resumeVisibilityRevision
        return progress.visibility().filter(\.hidden).map(\.item)
    }

    func hideResume(_ item: MediaItem) {
        let change = ResumeVisibility(item: item, hidden: true, updatedAt: nextVisibilityDate(for: item))
        progress.setVisibility([change])
        resumeVisibilityRevision += 1
        profileSyncRequest += 1
        resumeUndo = change
    }

    func showResume(_ item: MediaItem) {
        progress.setVisibility([ResumeVisibility(item: item, hidden: false, updatedAt: nextVisibilityDate(for: item))])
        resumeVisibilityRevision += 1
        profileSyncRequest += 1
        if resumeUndo?.item.isSameTitle(as: item) == true { resumeUndo = nil }
    }

    func undoResumeHide(_ change: ResumeVisibility) {
        guard resumeUndo == change else { return }
        if progress.visibility().first(where: { $0.item.isSameTitle(as: change.item) })?.updatedAt == change.updatedAt {
            showResume(change.item)
        }
        resumeUndo = nil
    }

    private func nextVisibilityDate(for item: MediaItem) -> Date {
        max(Date(), (progress.visibility().first { $0.item.isSameTitle(as: item) }?.updatedAt ?? .distantPast)
            .addingTimeInterval(0.001))
    }


    /// The same saved movie position used by Continue Watching, without decoding storage
    /// per tile or requiring metadata. Unfinished rewatches remain eligible.
    func movieCardProgress(for item: MediaItem) -> Double? {
        guard item.kind == .movie else { return nil }
        let local = resumeEntry(for: item)
        if let remote = traktMovieCardProgress, remote.accounts == accountsRevision, trakt.isSignedIn,
           let entry = remote.entries.first(where: { $0.item.isSameTitle(as: item) }),
           entry.progress.isFinite, entry.progress > 0, entry.progress < 0.9,
           local == nil || (entry.date ?? .distantPast) > (local?.updatedAt ?? .distantPast),
           !watchedHistory.isWatched(item, season: nil, episode: nil, since: entry.date ?? .distantPast) {
            return entry.progress
        }
        guard let local, local.fraction.isFinite, local.fraction > 0, !isDone(local) else { return nil }
        return local.fraction
    }

    /// Continue Watching as shown. Finished titles never stay with a full bar: a movie leaves, and
    /// a show moves on to its next episode, or leaves when there is none out yet.
    func continueCards() -> [ContinueCard] {
        let hidden = hiddenResumeTitles()
        return continueWatching().compactMap { entry in
            guard !hidden.contains(where: { $0.isSameTitle(as: entry.item) }),
                  watchedHistory.permitsResume(entry, for: entry.item) else { return nil }
            guard isDone(entry) else {
                let remaining = Format.remaining(minutes: PlaybackTimeRemaining.minutes(position: entry.position, duration: entry.duration))
                let episodeCode: String? = if let season = entry.season, let episode = entry.episode {
                    Episode.formatCode(season: season, episode: episode)
                } else { nil }
                let caption = [episodeCode, remaining].compactMap { $0 }.joined(separator: " · ")
                let shownCaption = caption.isEmpty ? String(localized: "In progress") : caption
                return ContinueCard(item: entry.item, progress: entry.fraction, caption: shownCaption, date: entry.updatedAt,
                                    episodeArtwork: EpisodeArtworkRequest(season: entry.season, number: entry.episode, started: entry.position > 0), episodeTitle: entry.episodeTitle)
            }
            guard let last = lastFinished(entry) else { return nil }
            let line: String
            let artwork: EpisodeArtworkRequest?
            var title: String?
            switch nextEpisodes[entry.item.playbackKey(season: last.season, episode: last.episode)] {
            case .episode(let next):
                if let airDate = next.airDate, airDate > Date() { return nil }
                let hidden = next.title.isEmpty || hidesSpoilers(entry.item, season: next.season, episode: next.number)
                line = Episode.formatLine(season: next.season, episode: next.number, title: hidden ? nil : next.title)
                artwork = EpisodeArtworkRequest(episode: next)
                title = hidden ? nil : next.title
            case .unknown:
                line = Episode.formatCode(season: last.season, episode: last.episode + 1)
                artwork = nil
            case .some(.none), nil:
                return nil
            }
            return ContinueCard(item: entry.item, progress: 0, caption: "Next · \(line)", date: entry.updatedAt, episodeArtwork: artwork, episodeTitle: title)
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
