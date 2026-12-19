#if os(macOS)
import Foundation
import NextupKit

struct TasteJournal: Codable, Equatable {
    static let key = "nextup.taste.match.adaptive.v2"
    static let legacyKey = "nextup.taste.match.watched.v1"
    var profile = TasteProfile()
    var anchors: [MediaItem] = []
    var notSeen: [String]?
    var change = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    // Compare identity tokens instead of long local histories when a Home request returns.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.change == rhs.change }

    static func read(_ defaults: DefaultsStore) -> Self {
        if let current = defaults.load(Self.self, key: key) { return current }
        return Self(profile: defaults.load(TasteProfile.self, key: legacyKey) ?? TasteProfile())
    }

    mutating func record(_ votes: [(TasteCandidate, TasteVote)]) {
        profile.record(votes)
        for (card, vote) in votes where vote != .skip {
            anchors.removeAll { $0.isSameTitle(as: card.item) }
            if [.love, .like, .pairWinner].contains(vote) { anchors.insert(card.item, at: 0) }
        }
        anchors = Array(anchors.prefix(12))
        if votes.contains(where: { $0.1 != .skip }) { change = UUID() }
    }

    @MainActor func save(in model: AppModel) {
        let changed = Self.read(model.defaults).change != change
        model.defaults.save(self, key: Self.key)
        if changed { model.tasteShelfRevision += 1 }
    }
}

@MainActor extension AppModel {
    func isTasteWatched(_ item: MediaItem) -> Bool {
        item.kind == .movie ? isMovieWatched(item) : watchedHistory.furthestEpisode(of: item) != nil
    }
}

enum TasteCatalog {
    static func enrich(_ items: [MediaItem], with client: TMDBClient) async -> [TasteCandidate] {
        await withTaskGroup(of: (Int, TasteCandidate).self) { group in
            for (index, item) in items.enumerated() {
                group.addTask {
                    let basic = TasteCandidate(item: item, facets: TMDBClient.basicTasteFacets(for: item))
                    guard client.isConfigured, !Task.isCancelled else { return (index, basic) }
                    return (index, (try? await client.tasteCandidate(for: item)) ?? basic)
                }
            }
            var found: [(Int, TasteCandidate)] = []
            for await value in group { found.append(value) }
            return found.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }

    static func neighbours(_ seeds: [MediaItem], with client: TMDBClient) async -> [MediaItem] {
        await withTaskGroup(of: (Int, [MediaItem]).self) { group in
            for (index, seed) in seeds.enumerated() {
                group.addTask {
                    async let near = try? client.tasteNeighbours(for: seed)
                    async let adjacent = try? client.tasteNeighbours(for: seed, page: 1, related: true)
                    let (a, b) = await (near, adjacent)
                    return (index, Array((a?.items ?? []).prefix(14)) + Array((b?.items ?? []).prefix(10)))
                }
            }
            var batches: [(Int, [MediaItem])] = []
            for await value in group { batches.append(value) }
            let lists = batches.sorted { $0.0 < $1.0 }.map { $0.1 }
            // Interleave seeds so a single film or franchise cannot own the row.
            return (0..<(lists.map(\.count).max() ?? 0)).flatMap { i in
                lists.compactMap { $0.indices.contains(i) ? $0[i] : nil }
            }
        }
    }
    static func moviesFromShowTaste(_ profile: TasteProfile, with client: TMDBClient) async -> [MediaItem] {
        let genres = (try? await client.genres(kind: .movie)) ?? []
        let clues = profile.signals
        let strength = genres.map { genre in
            (genre, clues[TasteFacet(.genre, genre.name).id]?.affinity ?? 0)
        }.filter { $0.1 >= 0.60 }.sorted { $0.1 > $1.1 }
        var movies: [[MediaItem]] = []
        for (genre, _) in strength.prefix(2) where !Task.isCancelled {
            let filter = DiscoverFilter(kind: .movie, sort: .rating, genreID: genre.id)
            if let batch = try? await client.discover(filter, page: 2) { movies.append(batch.items) }
        }
        let count = movies.map { $0.count }.max() ?? 0
        return (0..<count).flatMap { index in
            movies.compactMap { $0.indices.contains(index) ? $0[index] : nil }
        }
    }

}

@MainActor enum TasteHomeShelf {
    static let cacheKey = "nextup.taste.match.home.v2"
    private static let rankingVersion = 2
    struct Snapshot: Codable {
        let change: UUID
        let checked: Date
        let items: [MediaItem]
        var rankingVersion: Int?
    }

    static func visible(_ items: [MediaItem], model: AppModel, spotlight: [MediaItem]) -> [MediaItem] {
        let spotlight = spotlight + model.savedPublicSpotlight()
        return items.filter { item in
            !model.isTasteWatched(item) && !spotlight.contains(where: { $0.isSameTitle(as: item) })
        }
    }

    static func load(_ model: AppModel, spotlight: [MediaItem], force: Bool = false) async -> [MediaItem]? {
        let journal = TasteJournal.read(model.defaults)
        guard journal.profile.scoredRounds >= 3 else { return [] }
        let stored = model.defaults.load(Snapshot.self, key: cacheKey)
        let rerank = stored?.change != journal.change || stored?.rankingVersion != rankingVersion
        let previous = visible(stored?.items ?? [], model: model, spotlight: spotlight)
        if !force, !rerank, let stored,
           Date().timeIntervalSince(stored.checked) < (stored.items.isEmpty ? 60 : 86_400) { return previous }
        let revision = model.accountsRevision
        let tmdb = model.tmdb
        guard tmdb.isConfigured else { return previous }
        var anchors = journal.anchors
        if anchors.count < 3 {
            let light = journal.profile.positiveIDs
            for entry in model.watchedHistory.recentlyWatched(limit: 1_000)
                where light.contains(entry.item.id) && !anchors.contains(where: { $0.isSameTitle(as: entry.item) }) {
                anchors.append(entry.item)
            }
        }
        var seeds: [MediaItem] = []
        for item in anchors where item.tmdbID != nil && model.isTasteWatched(item) &&
            !seeds.contains(where: { $0.isSameTitle(as: item) || sameSeries($0, item) }) {
            seeds.append(item)
            if seeds.count == 5 { break }
        }
        guard !seeds.isEmpty else { return previous }
        async let neighbours = TasteCatalog.neighbours(seeds, with: tmdb)
        async let genreMovies: [MediaItem] = seeds.contains(where: { $0.kind == .movie })
            ? [] : TasteCatalog.moviesFromShowTaste(journal.profile, with: tmdb)
        var candidates = await neighbours
        candidates += await genreMovies
        if seeds.contains(where: { $0.kind == .movie }),
           candidates.filter({ $0.kind == .movie }).count < 12 {
            candidates += await TasteCatalog.moviesFromShowTaste(journal.profile, with: tmdb)
        }
        func current() -> Bool {
            !Task.isCancelled && model.accountsRevision == revision &&
                journal == TasteJournal.read(model.defaults)
        }
        guard current() else { return nil }
        var clean: [MediaItem] = []
        for item in visible(Array(previous.prefix(6)) + candidates, model: model, spotlight: spotlight)
            where item.kind == .movie && item.posterURL != nil &&
                item.year.map({ $0 <= Calendar.current.component(.year, from: Date()) }) == true &&
                !anchors.contains(where: { sameSeries($0, item) || $0.isSameTitle(as: item) }) &&
                !clean.contains(where: { $0.isSameTitle(as: item) || sameSeries($0, item) }) {
            clean.append(item)
            if clean.count == 24 { break }
        }
        var enriched: [TasteCandidate] = []
        for start in stride(from: 0, to: clean.count, by: 6) {
            enriched += await TasteCatalog.enrich(Array(clean[start..<min(start + 6, clean.count)]), with: tmdb)
            guard current() else { return nil }
        }
        let picks = TasteShelfPicker.picks(enriched, profile: journal.profile, pinned: rerank ? [] : previous)
        let result = picks.count >= TasteShelfPicker.minimum ? picks : previous
        // A sparse or failed catalog response must not erase a populated shelf.
        if !candidates.isEmpty && (picks.count >= TasteShelfPicker.minimum || previous.isEmpty) {
            model.defaults.save(Snapshot(change: journal.change, checked: Date(), items: result, rankingVersion: rankingVersion), key: cacheKey)
        }
        return result
    }

    // Reject obvious sequels/spinoffs without conflating unrelated one-word titles.
    private static func sameSeries(_ a: MediaItem, _ b: MediaItem) -> Bool {
        let lhs = a.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let rhs = b.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        if lhs == rhs { return true }
        let short = lhs.count < rhs.count ? lhs : rhs
        let long = lhs.count < rhs.count ? rhs : lhs
        return short.count >= 5 && [":", " part ", " chapter ", " ii", " 2", " -"].contains { long.hasPrefix(short + $0) }
    }
}
#endif
