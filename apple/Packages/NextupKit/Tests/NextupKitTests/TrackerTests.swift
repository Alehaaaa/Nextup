import XCTest
@testable import NextupKit

final class TrackerTests: XCTestCase {
    func testSimklLibraryItem() throws {
        let json = #"{"shows":[{"show":{"title":"Severance","year":2022,"ids":{"imdb":"tt11280740","tmdb":"95396","simkl":1}}}],"movies":[{"movie":{"title":"No Ids","ids":{}}}]}"#
        let library = try JSONDecoder().decode(SimklClient.Library.self, from: Data(json.utf8))
        let items = ((library.movies ?? []) + (library.shows ?? [])).compactMap(SimklClient.item)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .series)
        XCTAssertEqual(items[0].tmdbID, 95396)
    }

    func testSimklAnimeIdentityDoesNotTrustSharedTMDB() throws {
        func row(_ value: String) throws -> SimklClient.LibraryItem {
            try JSONDecoder().decode(SimklClient.LibraryItem.self, from: Data(value.utf8))
        }
        func catalog(_ value: String) throws -> SimklClient.Content {
            try JSONDecoder().decode(SimklClient.Content.self, from: Data(value.utf8))
        }
        let a = try row(#"{"show":{"title":"First part","ids":{"simkl":101,"tmdb":99}}}"#)
        let b = try row(#"{"show":{"title":"Second part","ids":{"simkl":"102","tmdb":99}}}"#)
        let only = try row(#"{"anime_type":"movie","show":{"title":"Movie","ids":{"simkl_id":"103"}}}"#)
        XCTAssertNil(SimklClient.animeItem(a, lookup: nil))
        XCTAssertNil(SimklClient.animeItem(only, lookup: nil))
        let first = try XCTUnwrap(SimklClient.animeItem(a, lookup: catalog(#"{"ids":{"imdb":"tt101"},"poster":"74/abcdef"}"#)))
        let second = try XCTUnwrap(SimklClient.animeItem(b, lookup: catalog(#"{"ids":{"imdb":"tt102"},"poster":"https://other.invalid/a"}"#)))
        let movie = try XCTUnwrap(SimklClient.animeItem(only, lookup: catalog(#"{"ids":{"imdb":" TT103 "}}"#)))
        XCTAssertEqual(first.simklAnimeID, 101)
        XCTAssertEqual(second.simklAnimeID, 102)
        XCTAssertEqual(movie.simklAnimeID, 103)
        XCTAssertEqual(movie.kind, .movie)
        XCTAssertEqual(movie.imdbID, "tt103")
        XCTAssertEqual(first.posterURL?.absoluteString, "https://simkl.in/posters/74/abcdef_m.webp")
        XCTAssertNil(second.posterURL)
        XCTAssertNil(first.tmdbID)
        XCTAssertNil(second.tmdbID)
        XCTAssertTrue(Set(first.playbackKeys(season: 1, episode: 1)).isDisjoint(with: second.playbackKeys(season: 1, episode: 1)))
    }

    func testSimklAnimeEpisodeMapsArePerPartAndSkipSpecialsAndConflicts() throws {
        func map(_ json: String) throws -> [Int: SimklClient.AnimeTVDBEpisode] {
            SimklClient.animeEpisodeMap(try JSONDecoder().decode([SimklClient.AnimeEpisodeRecord].self, from: Data(json.utf8)))
        }
        let first = try map(#"[{"episode":1,"tvdb":{"season":3,"episode":1}},{"type":"special","episode":2,"tvdb":{"season":3,"episode":2}},{"episode":3,"tvdb":{"season":0,"episode":12}},{"episode":4}]"#)
        let second = try map(#"[{"episode":"1","tvdb":{"season":"3","episode":"13"}},{"episode":2,"tvdb":{"season":3,"episode":14}},{"episode":2,"tvdb":{"season":3,"episode":15}}]"#)
        XCTAssertEqual(first, [1: .init(season: 3, episode: 1)])
        XCTAssertEqual(second, [1: .init(season: 3, episode: 13)])
    }

    func testMDBListItems() throws {
        let json = #"{"movies":[{"id":693134,"imdb_id":"tt15239678","title":"Dune: Part Two","release_year":2024,"mediatype":"movie"}],"shows":[{"id":95396,"imdb_id":"tt11280740","title":"Severance","release_year":2022,"mediatype":"show"}]}"#
        let items = MDBListClient.items(try JSONDecoder().decode(MDBListClient.Items.self, from: Data(json.utf8)))
        XCTAssertEqual(items.map(\.kind), [.movie, .series])
        XCTAssertEqual(items[0].tmdbID, 693134)
    }

    func testEpisodeScrobblePayloads() {
        let show = MediaItem(kind: .series, tmdbID: 1, imdbID: "tt1", title: "Show")
        let simkl = SimklClient.scrobblePayload(item: show, episode: (2, 3), progress: 45.678)
        XCTAssertEqual(simkl["progress"] as? Double, 45.68)
        XCTAssertEqual((simkl["episode"] as? [String: Any])?["number"] as? Int, 3)
        let mdb = MDBListClient.scrobblePayload(item: show, episode: (2, 3), progress: 101)
        XCTAssertEqual(mdb["progress"] as? Double, 100)
        XCTAssertEqual((mdb["show"] as? [String: Any])?["episode"] as? Int, 3)
    }
}
