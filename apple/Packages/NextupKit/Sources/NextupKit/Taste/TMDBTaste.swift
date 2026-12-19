import Foundation

extension TMDBClient {
    /// Uses an ordinary catalog request, never sends vote or profile information.
    public func tasteNeighbours(for item: MediaItem, page: Int = 1, related: Bool = false) async throws -> BrowsePage {
        guard let id = item.tmdbID else { return BrowsePage(items: [], hasMore: false) }
        let response: Page<Title> = try await get("/\(item.kind.tmdbPath)/\(id)/\(related ? "similar" : "recommendations")", ["page": String(page)])
        return BrowsePage(items: response.results.compactMap { $0.item(defaultKind: item.kind) },
                          hasMore: page < min(response.total_pages ?? 1, 500))
    }

    /// Smaller than title details; used off the main card path to season the next few draws.
    public func tasteCandidate(for item: MediaItem) async throws -> TasteCandidate {
        guard let id = item.tmdbID else { return .init(item: item, facets: Self.basicTasteFacets(for: item)) }
        let raw: TasteMetadata = try await get("/\(item.kind.tmdbPath)/\(id)", ["append_to_response": "keywords"])
        var facets = Self.basicTasteFacets(for: item)
        let genres = (raw.genres ?? []).map(\.name).filter { !$0.isEmpty }.sorted()
        facets += genres.map { TasteFacet(.genre, $0) }
        for i in genres.indices {
            for j in genres.indices where j > i {
                facets.append(TasteFacet(.blend, "\(genres[i]) × \(genres[j])"))
            }
        }
        let keywords = raw.keywords?.keywords ?? raw.keywords?.results ?? []
        let generic: Set<String> = ["based on novel or book", "female protagonist", "male protagonist", "sequel",
                                    "remake", "aftercreditsstinger", "duringcreditsstinger", "independent film"]
        facets += keywords.lazy.map(\.name).filter { name in
            let count = name.split(separator: " ").count
            return (1...4).contains(count) && (4...44).contains(name.count) && !generic.contains(name.lowercased())
        }.prefix(7).map { TasteFacet(.theme, $0) }
        if let language = raw.original_language,
           let name = Locale.current.localizedString(forLanguageCode: language) {
            facets.append(TasteFacet(.language, "\(name)-language stories"))
        }
        if let minutes = raw.runtime ?? raw.episode_run_time?.first, minutes > 0 {
            if item.kind == .movie {
                facets.append(TasteFacet(.pace, minutes < 100 ? "Films under 100 minutes" : minutes >= 135 ? "Long films" : "Mid-length films"))
            } else {
                facets.append(TasteFacet(.pace, minutes <= 35 ? "Short episodes" : "Long-form episodes"))
            }
        }
        var card = item
        card.posterURL = Self.image(raw.poster_path, "w500") ?? item.posterURL
        card.backdropURL = Self.image(raw.backdrop_path, "w780") ?? item.backdropURL
        card.rating = raw.vote_average.flatMap { $0 > 0 ? $0 : nil } ?? item.rating
        return TasteCandidate(item: card, facets: facets)
    }

    public static func basicTasteFacets(for item: MediaItem) -> [TasteFacet] {
        var result = [TasteFacet(.format, item.kind == .movie ? "Films" : "Series")]
        if let year = item.year, (1900...2099).contains(year) { result.append(TasteFacet(.era, "\(year / 10 * 10)s")) }
        return result
    }

    private struct TasteMetadata: Decodable {
        struct Label: Decodable { let name: String }
        struct Keywords: Decodable {
            let keywords: [Label]?
            let results: [Label]?
        }
        let genres: [Label]?
        let keywords: Keywords?
        let original_language: String?
        let poster_path: String?
        let backdrop_path: String?
        let vote_average: Double?
        let runtime: Int?
        let episode_run_time: [Int]?
    }
}
