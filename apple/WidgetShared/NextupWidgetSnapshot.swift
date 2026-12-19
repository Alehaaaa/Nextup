#if os(macOS)
import Foundation

enum WidgetEdition {
    #if NEXTUP_MAC_TRIAL
    static let scheme = "nextup-trial"
    static let widgetPrefix = "com.alehaaaa.nextup.trial.widgets."
    static let suite = "com.alehaaaa.nextup.native.trial.widgets.shared"
    #else
    static let scheme = "nextup"
    static let widgetPrefix = "com.alehaaaa.nextup.widgets."
    static let suite = "com.alehaaaa.nextup.native.widgets.shared"
    #endif
    static var eventPrefix: String { "\(scheme)://widget/" }
}

enum WidgetShelf: String, CaseIterable, Codable, Hashable {
    case upNext, resume, watchlist, spotlight, doubleFeature

    var title: String {
        switch self {
        case .upNext: "Up Next"
        case .resume: "Continue Watching"
        case .watchlist: "Watchlist"
        case .spotlight: "Spotlight"
        case .doubleFeature: "Double Feature"
        }
    }

    var symbol: String {
        switch self {
        case .upNext: "play.rectangle.on.rectangle"
        case .resume: "play.circle"
        case .watchlist: "bookmark"
        case .spotlight: "sparkles"
        case .doubleFeature: "popcorn"
        }
    }

    var summary: String {
        switch self {
        case .upNext: "The next episode of the shows you’re watching."
        case .resume: "Pick up an unfinished film or episode."
        case .watchlist: "Keep something good within reach."
        case .spotlight: "A few titles from your Home Spotlight."
        case .doubleFeature: "Two unwatched films from your watchlist."
        }
    }

    var emptyHint: String {
        switch self {
        case .upNext: "Finish an episode to see what’s next."
        case .resume: "Start watching something in Nextup."
        case .watchlist: "Save a title in Nextup to see it here."
        case .spotlight: "Open Nextup to load Spotlight."
        case .doubleFeature: "Save two unwatched films for a movie night."
        }
    }

    var kind: String { WidgetEdition.widgetPrefix + rawValue }

    func link(card: NextupWidgetCard? = nil) -> URL {
        var url = URLComponents()
        url.scheme = WidgetEdition.scheme
        url.host = "widget"
        url.path = "/" + rawValue
        if let card {
            // Carry the tile's identity and episode, not its position in a changing timeline.
            let fields: [(String, String?)] = [
                ("id", card.id), ("title", card.title), ("kind", card.mediaKind),
                ("tmdb", card.tmdbID.map(String.init)), ("imdb", card.imdbID),
                ("year", card.year.map(String.init)), ("season", card.season.map(String.init)),
                ("episode", card.episode.map(String.init))
            ]
            url.queryItems = fields.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        }
        // All path components come from the closed shelf enum.
        return url.url ?? URL(string: WidgetEdition.eventPrefix + "spotlight")!
    }
}

struct NextupWidgetDestination {
    let shelf: WidgetShelf
    let cardID: String?
    let card: NextupWidgetCard?

    init?(_ url: URL) {
        guard url.absoluteString.utf8.count <= 4_096,
              url.scheme == WidgetEdition.scheme, url.host == "widget",
              url.user == nil, url.password == nil, url.port == nil,
              let shelf = WidgetShelf(rawValue: String(url.path.dropFirst())) else { return nil }
        self.shelf = shelf
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func field(_ name: String) -> String? { query.first { $0.name == name }?.value }
        cardID = field("id")
        let tmdb = field("tmdb").flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        let imdb = field("imdb").flatMap { value in
            value.range(of: "^tt[0-9]{1,14}$", options: .regularExpression) != nil ? value : nil
        }
        if let cardID, let kind = field("kind"), let title = field("title"), !title.isEmpty,
           title.count <= 160, ["movie", "series"].contains(kind), tmdb != nil || imdb != nil {
            card = NextupWidgetCard(title: title, subtitle: "", id: cardID, mediaKind: kind,
                                    tmdbID: tmdb, imdbID: imdb, year: field("year").flatMap(Int.init),
                                    season: field("season").flatMap(Int.init), episode: field("episode").flatMap(Int.init),
                                    progress: nil, artKey: nil)
        } else {
            card = nil
        }
    }
}

struct NextupWidgetCard: Codable, Equatable, Identifiable {
    let title: String
    let subtitle: String
    let id: String
    let mediaKind: String
    let tmdbID: Int?
    let imdbID: String?
    let year: Int?
    let season: Int?
    let episode: Int?
    let progress: Double?
    let artKey: String?
}

struct NextupWidgetSnapshot: Codable, Equatable {
    static let suite = WidgetEdition.suite
    static let key = "widget.snapshot.v1"
    static let maxBytes = 512 * 1_024
    var rows: [WidgetShelf: [NextupWidgetCard]] = [:]
    var artworks: [String: Data] = [:]

    static func load() -> Self {
        guard let data = UserDefaults(suiteName: suite)?.data(forKey: key), data.count <= maxBytes else { return Self() }
        return (try? PropertyListDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func store() {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(self), data.count <= Self.maxBytes else { return }
        UserDefaults(suiteName: Self.suite)?.set(data, forKey: Self.key)
    }

    static func clear() {
        UserDefaults(suiteName: suite)?.removeObject(forKey: key)
    }
}
#endif
