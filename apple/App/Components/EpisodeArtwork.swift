import SwiftUI
import NextupKit

/// The Home preference is only for Continue Watching. Upcoming always prefers its episode still.
enum EpisodeArtworkChoice: String, Codable, CaseIterable, Identifiable {
    case thumbnail, backdrop

    var id: String { rawValue }
    var title: String {
        switch self {
        case .thumbnail: return "Episode Thumbnail"
        case .backdrop: return "Show Backdrop"
        }
    }

    /// The poster is a last resort, including when both the episode and show are missing art.
    func urls(still: URL?, backdrop: URL?, poster: URL?, hidesSpoilers: Bool) -> (primary: URL?, fallback: URL?) {
        let order: [URL?] = hidesSpoilers ? [backdrop, poster]
            : self == .thumbnail ? [still, backdrop, poster] : [backdrop, still, poster]
        let candidates = order.compactMap { $0 }
        let first = candidates.first
        return (first, candidates.first { $0 != first })
    }

    func needsStill(known: URL?, backdrop: URL?, hidesSpoilers: Bool) -> Bool {
        guard known == nil, !hidesSpoilers else { return false }
        return self == .thumbnail || backdrop == nil
    }
}

/// Episode coordinates and any still already supplied by metadata. The title’s identity and
/// backdrop remain unchanged, so the card still navigates to the show and shares its progress.
struct EpisodeArtworkRequest: Hashable {
    let season: Int
    let number: Int
    let still: URL?
    let started: Bool

    init?(season: Int?, number: Int?, started: Bool = false) {
        guard let season, let number else { return nil }
        self.season = season
        self.number = number
        still = nil
        self.started = started
    }

    private init(season: Int, number: Int, still: URL, started: Bool) {
        self.season = season
        self.number = number
        self.still = still
        self.started = started
    }

    /// Trakt can win by timestamp without supplying the still we already knew.
    func retainingStill(from other: Self?) -> Self {
        guard still == nil, let other, other.season == season, other.number == number,
              let url = other.still else { return self }
        return Self(season: season, number: number, still: url, started: started)
    }

    init(episode: Episode) {
        season = episode.season
        number = episode.number
        still = episode.stillURL
        started = false
    }
}

/// Shared display for an episode whose metadata is already known.
struct EpisodeStillImage: View {
    let still: URL?
    let backdrop: URL?
    var poster: URL? = nil
    var choice: EpisodeArtworkChoice = .thumbnail
    var hidesSpoilers = false

    var body: some View {
        let urls = choice.urls(still: still, backdrop: backdrop, poster: poster, hidesSpoilers: hidesSpoilers)
        ArtworkImage(url: urls.primary, fallbackURL: urls.fallback, keepsFallbackSharp: true)
    }
}

/// Home can render immediately, then fetch metadata for each visible card's episode.
struct EpisodeArtworkView: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem
    let request: EpisodeArtworkRequest
    let choice: EpisodeArtworkChoice
    var revision = 0

    private struct Lookup: Hashable {
        let episode: EpisodeStillCache.Key
        let revision: Int
    }

    @State private var completed: Lookup?
    @State private var resolved: (key: EpisodeStillCache.Key, value: EpisodeStillCache.Entry)?

    var body: some View {
        let hidden = !request.started && model.hidesSpoilers(item, season: request.season, episode: request.number)
        let identity = item.tmdbID.map { "tmdb:\($0)" } ?? item.imdbID.map { "imdb:\($0)" }
        let episode = identity.map {
            EpisodeStillCache.Key(title: $0, season: request.season, episode: request.number,
                                  accounts: model.accountsRevision)
        }
        let previous = episode.flatMap { key in
            resolved?.key == key ? resolved?.value : model.episodeStillCache[key]
        }
        let task = episode.flatMap { key in
            choice.needsStill(known: request.still, backdrop: item.backdropURL, hidesSpoilers: hidden)
                ? Lookup(episode: key, revision: revision) : nil
        }
        EpisodeStillImage(still: request.still ?? previous?.url, backdrop: item.backdropURL,
                          poster: item.posterURL, choice: choice, hidesSpoilers: hidden)
            .task(id: task) {
                guard let task, completed != task else { return }
                if completed == nil, previous?.isFresh(at: Date()) == true {
                    completed = task
                    return
                }
                // Failed requests are not evidence that the still was removed.
                guard let episodes = await model.episodes(of: item, season: task.episode.season),
                      !Task.isCancelled, model.accountsRevision == task.episode.accounts else { return }
                let url = episodes.first(where: { $0.number == task.episode.episode })?.stillURL
                let value = model.episodeStillCache.remember(url, for: task.episode, at: Date())
                resolved = (task.episode, value)
                completed = task
            }
    }
}
