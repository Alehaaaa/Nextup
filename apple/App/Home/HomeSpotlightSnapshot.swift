import Foundation
import NextupKit

struct PublicHomeRowSnapshot: Codable {
    static let storageKey = "nextup.home.publicRows.v1"
    var date: Date
    var items: [MediaItem]
}

/// A virtual pager can retain the title under the user's finger even when the
/// backing list changes count, order or ranking.
struct SpotlightCursor: Equatable {
    var offset = 0
    var titleID: String?

    static func index(_ offset: Int, count: Int) -> Int {
        let remainder = offset % count
        return remainder >= 0 ? remainder : remainder + count
    }

    func align(_ items: [MediaItem]) -> [MediaItem] {
        guard let titleID, let selected = items.firstIndex(where: { $0.id == titleID }) else { return items }
        let start = Self.index(selected - Self.index(offset, count: items.count), count: items.count)
        guard start != 0 else { return items }
        return Array(items[start...] + items[..<start])
    }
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

    private struct PublicSpotlightLogo: Codable {
        let url: URL
        let date: Date
    }

    private var spotlightLogosKey: String {
        "nextup.home.publicSpotlightLogos.v1." + (Locale.preferredLanguages.first ?? "en")
    }

    private func recentSpotlightLogos() -> [String: PublicSpotlightLogo] {
        let logos = defaults.load([String: PublicSpotlightLogo].self, key: spotlightLogosKey) ?? [:]
        let now = Date()
        return logos.filter { _, value in
            let age = now.timeIntervalSince(value.date)
            return age >= 0 && age < 7 * 86_400 && Self.publicTMDBArt(value.url) != nil
        }
    }

    func savedSpotlightLogos() -> [String: URL] {
        recentSpotlightLogos().mapValues(\.url)
    }

    /// Keep only a few public artwork URLs, never account data or add-on links.
    func rememberSpotlightLogo(_ url: URL, for item: MediaItem) -> [String: URL] {
        var logos = recentSpotlightLogos()
        if item.tmdbID != nil, let url = Self.publicTMDBArt(url) {
            logos[item.id] = PublicSpotlightLogo(url: url, date: Date())
            let recent = logos.sorted { $0.value.date > $1.value.date }.prefix(16)
            logos = Dictionary(uniqueKeysWithValues: recent.map { ($0.key, $0.value) })
            defaults.save(logos, key: spotlightLogosKey)
        }
        return logos.mapValues(\.url)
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
