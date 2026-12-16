import Foundation

public enum DirectorDiscovery {
    /// Start with a different follow after the user refreshes, without shuffling the list
    /// on every render. Only try a few filmographies per refresh.
    public static func candidates(_ follows: [TMDBRef], rotation: Int, limit: Int = 3) -> [TMDBRef] {
        guard !follows.isEmpty, limit > 0 else { return [] }
        let offset = Int(rotation.magnitude % UInt(follows.count))
        return Array((follows[offset...] + follows[..<offset]).prefix(limit))
    }

    /// Compare indexed IDs, not titles; a remake may have the same name.
    public static func unwatched(_ movies: [MediaItem], history: WatchedHistory) -> [MediaItem] {
        let watched = Set((history.local.movies + history.trakt.movies).flatMap { WatchedHistory.keys($0.item) })
        return movies.filter { watched.isDisjoint(with: WatchedHistory.keys($0)) }
    }

    struct Credits: Decodable {
        struct Credit: Decodable {
            let title: TMDBClient.Title
            let job: String?
            let adult: Bool?
            let voteCount: Int

            init(from decoder: Decoder) throws {
                title = try TMDBClient.Title(from: decoder)
                let c = try decoder.container(keyedBy: CodingKeys.self)
                job = try c.decodeIfPresent(String.self, forKey: .job)
                adult = try c.decodeIfPresent(Bool.self, forKey: .adult)
                voteCount = try c.decodeIfPresent(Int.self, forKey: .voteCount) ?? 0
            }

            private enum CodingKeys: String, CodingKey {
                case job, adult
                case voteCount = "vote_count"
            }
        }

        let crew: [Credit]
        let cast: [Credit]?

        func movies(releasedBy today: Date, asActor: Bool = false) -> [MediaItem] {
            let cutoff = TMDBClient.dateFormatter.string(from: today)
            let eligible = asActor ? (cast ?? []) : crew.filter { $0.job == "Director" }
            let ranked = eligible.filter {
                guard $0.adult != true, let date = $0.title.release_date,
                      date.count == 10, TMDBClient.dateFormatter.date(from: date) != nil else { return false }
                return date <= cutoff
            }.sorted { lhs, rhs in
                if lhs.voteCount != rhs.voteCount { return lhs.voteCount > rhs.voteCount }
                if lhs.title.release_date != rhs.title.release_date {
                    return (lhs.title.release_date ?? "") > (rhs.title.release_date ?? "")
                }
                return lhs.title.id < rhs.title.id
            }
            var seen = Set<Int>()
            return ranked.compactMap {
                guard let movie = $0.title.item(defaultKind: .movie), movie.kind == .movie, !movie.title.isEmpty,
                      seen.insert($0.title.id).inserted else { return nil }
                return movie
            }
        }
    }
}

extension TMDBClient {
    /// One request for the followed person's movie cast or director credits.
    public func followedMovies(person: TMDBRef) async throws -> [MediaItem] {
        let response: DirectorDiscovery.Credits = try await get("/person/\(person.id)/movie_credits", [:], cacheFor: 86_400)
        return response.movies(releasedBy: Date(), asActor: person.role == "actor")
    }
}
