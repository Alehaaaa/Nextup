import Foundation

extension TMDBClient {
    /// TMDB collection identity only: similarly named films are never inferred to belong together.
    public func searchCollections(_ query: String) async throws -> [TMDBRef] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        struct Raw: Decodable {
            let id: Int; let name: String; let poster_path: String?; let backdrop_path: String?
        }
        let result: Page<Raw> = try await get("/search/collection", ["query": text, "include_adult": "false"], cacheFor: 3600)
        return result.results.filter { !$0.name.isEmpty }.map {
            TMDBRef(id: $0.id, name: $0.name, imageURL: Self.image($0.backdrop_path ?? $0.poster_path, "w780"))
        }
    }

    public func collectionReference(for item: MediaItem) async throws -> TMDBRef? {
        guard item.kind == .movie else { return nil }
        var id = item.tmdbID
        if id == nil, let imdb = item.imdbID, let found = try await find(imdbID: imdb), found.kind == .movie { id = found.tmdbID }
        guard let id else { return nil }
        struct Raw: Decodable {
            struct Ref: Decodable { let id: Int; let name: String; let poster_path: String?; let backdrop_path: String? }
            let belongs_to_collection: Ref?
        }
        let movie: Raw = try await get("/movie/\(id)", [:])
        return movie.belongs_to_collection.map {
            TMDBRef(id: $0.id, name: $0.name, imageURL: Self.image($0.backdrop_path ?? $0.poster_path, "w780"))
        }
    }
}
