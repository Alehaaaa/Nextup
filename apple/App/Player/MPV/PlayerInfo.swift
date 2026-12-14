import SwiftUI
import NextupKit

/// What the player shows above the timeline: the title's logo, a short description and a line of facts.
struct PlayerInfo: Equatable {
    var logoURL: URL?
    var title: String
    /// "S01E04 · The Long Night" for an episode.
    var episodeLine: String?
    var overview: String
    var rating: Double?
    var runtimeMinutes: Int?
    var date: String?
    var certification: String?
    var genres: [String] = []
    /// The title's original language (ISO 639-1), for picking the audio track.
    var originalLanguage: String?
    /// Every score switched on in Settings, as on the title page.
    var ratings: [Rating] = []

    /// What the request already knows, shown at once while TMDB answers.
    init(request: PlaybackRequest) {
        title = request.item.title
        overview = request.item.overview
        rating = request.item.rating
        date = request.item.year.map(String.init)
        if let season = request.season, let episode = request.episode {
            episodeLine = Episode.formatLine(season: season, episode: episode, title: request.episodeTitle)
        }
    }

    /// Fills in the logo, runtime, certification, genres and, for an episode, its own description and air date.
    static func load(_ request: PlaybackRequest, tmdb: TMDBClient) async -> PlayerInfo {
        var info = PlayerInfo(request: request)
        guard let tmdbID = request.item.tmdbID, tmdb.isConfigured else { return info }
        async let detailTask = try? tmdb.detail(kind: request.item.kind, tmdbID: tmdbID)
        async let episodesTask = episodes(request, tmdbID: tmdbID, tmdb: tmdb)
        if let detail = await detailTask {
            info.logoURL = detail.logoURL
            info.runtimeMinutes = detail.runtimeMinutes
            info.certification = detail.certification
            info.genres = Array(detail.genres.prefix(2))
            info.originalLanguage = detail.originalLanguageCode
            if info.overview.isEmpty { info.overview = detail.item.overview }
            if info.rating == nil { info.rating = detail.item.rating }
            if let released = detail.releaseDate { info.date = Self.year(released) }
        }
        if let episodes = await episodesTask, let number = request.episode,
           let episode = episodes.first(where: { $0.number == number }) {
            info.episodeLine = "\(episode.code) · \(episode.title)"
            if !episode.overview.isEmpty { info.overview = episode.overview }
            if let minutes = episode.runtimeMinutes { info.runtimeMinutes = minutes }
            if let aired = episode.airDate { info.date = aired.formatted(date: .abbreviated, time: .omitted) }
        }
        return info
    }

    private static func episodes(_ request: PlaybackRequest, tmdbID: Int, tmdb: TMDBClient) async -> [Episode]? {
        guard let season = request.season else { return nil }
        return try? await tmdb.season(tmdbID: tmdbID, number: season)
    }

    private static func year(_ date: Date) -> String { String(Calendar.current.component(.year, from: date)) }

    /// "★ 7.4 · 1h 52m · 2024 · PG-13 · Crime, Drama".
    var facts: [String] {
        var out: [String] = []
        if ratings.isEmpty, let rating, rating > 0 { out.append("★ " + rating.formatted(.number.precision(.fractionLength(1)))) }
        if let runtimeMinutes, runtimeMinutes > 0 {
            out.append(runtimeMinutes >= 60 ? "\(runtimeMinutes / 60)h \(runtimeMinutes % 60)m" : "\(runtimeMinutes)m")
        }
        if let date { out.append(date) }
        if let certification, !certification.isEmpty { out.append(certification) }
        if !genres.isEmpty { out.append(genres.joined(separator: ", ")) }
        return out
    }
}

/// Shared player details: a glance above the timeline, or full content in the paused Info tab.
struct PlayerInfoBlock: View {
    let info: PlayerInfo
    let compact: Bool
    /// An iPhone on its side: no description and a narrower block, so it stays clear of play/pause.
    var short = false
    var expanded = false
    @Environment(\.heroScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: (expanded ? 8 : compact ? 4 : 6) * scale) {
            logo
            if let line = info.episodeLine {
                Text(line).heroFont(compact ? .subheadline : .headline).lineLimit(expanded ? nil : 1)
            }
            if !info.facts.isEmpty {
                Text(info.facts.joined(separator: "  ·  "))
                    .heroFont(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(expanded ? nil : 1)
            }
            if !info.ratings.isEmpty, expanded || !short {
                RatingsRow(ratings: info.ratings)
            }
            if !info.overview.isEmpty, expanded || !short {
                Text(info.overview.readable)
                    .heroFont(compact && !expanded ? .caption : .subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(expanded ? nil : compact ? 2 : 3)
            }
        }
        .heroFrame(maxWidth: expanded ? 540 : short ? 280 : 440, alignment: .leading)
        .shadow(color: .black.opacity(0.6), radius: 6)
        .allowsHitTesting(expanded)
    }

    @ViewBuilder
    private var logo: some View {
        let title = Text(info.title).heroFont(compact ? .title3 : .title2, .bold).lineLimit(2)
        if let url = info.logoURL {
            HeroImage(url: url, contentMode: .fit) { _ in title }
                .heroFrame(maxWidth: compact ? 180 : 260, maxHeight: short ? 40 : compact ? 48 : 72, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(info.title)
        } else {
            title
        }
    }
}
