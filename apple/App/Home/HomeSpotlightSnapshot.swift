import Foundation
import NextupKit

struct PublicHomeRowSnapshot: Codable {
    static let storageKey = "nextup.home.publicRows.v1"
    var date: Date
    var items: [MediaItem]
}

extension AppModel {
    private struct PublicSpotlightSnapshot: Codable {
        var date: Date
        var items: [MediaItem]
    }

    private static let publicSpotlightCache = "nextup.home.publicSpotlight.v1"

    func savedPublicSpotlight() -> [MediaItem] {
        guard let saved = defaults.load(PublicSpotlightSnapshot.self, key: Self.publicSpotlightCache) else { return [] }
        let age = Date().timeIntervalSince(saved.date)
        guard age >= 0, age < 7 * 86_400 else { return [] }
        return saved.items.filter { $0.kind != .movie || !isMovieWatched($0) }
    }

    /// Only TMDB public titles and known public artwork URLs, never add-on/private URLs.
    func savePublicSpotlight(_ items: [MediaItem]) {
        let clean = items.prefix(10).compactMap { item -> MediaItem? in
            guard let id = item.tmdbID, let art = Self.publicTMDBArt(item.backdropURL) else { return nil }
            return MediaItem(kind: item.kind, tmdbID: id, imdbID: item.imdbID,
                             title: item.title, year: item.year, overview: item.overview,
                             posterURL: Self.publicTMDBArt(item.posterURL), backdropURL: art, rating: item.rating)
        }
        defaults.save(PublicSpotlightSnapshot(date: Date(), items: clean), key: Self.publicSpotlightCache)
    }

    /// Static charts/catalogs can paint from their last good page. Do not persist
    /// tracker lists, add-on URLs, history, or picks derived from follows.
    func savedPublicHomeRow(_ row: HomeRowSpec) -> [MediaItem] {
        guard isPublicHomeRow(row), hasTMDB, let cache = publicHomeRowSnapshots[publicHomeRowKey(row)] else { return [] }
        let age = Date().timeIntervalSince(cache.date)
        return (age >= 0 && age < 7 * 86_400) ? cache.items : []
    }

    func savePublicHomeRow(_ row: HomeRowSpec, items: [MediaItem]) {
        guard isPublicHomeRow(row) else { return }
        let key = publicHomeRowKey(row)
        let cleaned = items.prefix(16).compactMap { item -> MediaItem? in
            guard let id = item.tmdbID else { return nil }
            return MediaItem(kind: item.kind, tmdbID: id, title: item.title, year: item.year,
                             overview: item.overview, posterURL: Self.publicTMDBArt(item.posterURL),
                             backdropURL: Self.publicTMDBArt(item.backdropURL), rating: item.rating)
        }
        publicHomeRowSnapshots[key] = cleaned.isEmpty ? nil : PublicHomeRowSnapshot(date: Date(), items: cleaned)
        let recent = publicHomeRowSnapshots.sorted { $0.value.date > $1.value.date }.prefix(10)
        publicHomeRowSnapshots = Dictionary(uniqueKeysWithValues: recent.map { ($0.key, $0.value) })
        defaults.save(publicHomeRowSnapshots, key: PublicHomeRowSnapshot.storageKey)
    }

    private func publicHomeRowKey(_ row: HomeRowSpec) -> String {
        (Locale.preferredLanguages.first ?? "en") + ":" + row.id
    }

    private func isPublicHomeRow(_ row: HomeRowSpec) -> Bool {
        switch row.kind {
        case .top10, .tmdb: return true
        default: return false
        }
    }

    private static func publicTMDBArt(_ url: URL?) -> URL? {
        guard let url, url.scheme == "https", url.host == "image.tmdb.org",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, url.path.hasPrefix("/t/p/") else { return nil }
        return url
    }
}
