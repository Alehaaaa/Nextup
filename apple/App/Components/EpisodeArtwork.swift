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
        ArtworkImage(url: urls.primary, fallbackURL: urls.fallback)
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
        let tmdbID: Int?
        let imdbID: String?
        let season: Int
        let number: Int
        let accounts: Int
        let revision: Int
    }

    @State private var result: (lookup: Lookup, url: URL?)?

    var body: some View {
        let hidden = !request.started && model.hidesSpoilers(item, season: request.season, episode: request.number)
        let lookup = Lookup(tmdbID: item.tmdbID, imdbID: item.imdbID, season: request.season,
                            number: request.number, accounts: model.accountsRevision, revision: revision)
        // Do not blank a previously loaded still during pull-to-refresh of the same episode.
        let previous = result.flatMap { value in
            value.lookup.tmdbID == lookup.tmdbID && value.lookup.imdbID == lookup.imdbID
                && value.lookup.season == lookup.season && value.lookup.number == lookup.number
                && value.lookup.accounts == lookup.accounts ? value.url : nil
        }
        let task = choice.needsStill(known: request.still, backdrop: item.backdropURL, hidesSpoilers: hidden)
            && (item.tmdbID != nil || item.imdbID != nil) ? lookup : nil
        EpisodeStillImage(still: request.still ?? previous, backdrop: item.backdropURL,
                          poster: item.posterURL, choice: choice, hidesSpoilers: hidden)
            .task(id: task) {
                guard let task, result?.lookup != task else { return }
                let still = await model.episodes(of: item, season: task.season)?
                    .first(where: { $0.number == task.number })?.stillURL
                guard !Task.isCancelled else { return }
                result = (task, still)
            }
    }
}
