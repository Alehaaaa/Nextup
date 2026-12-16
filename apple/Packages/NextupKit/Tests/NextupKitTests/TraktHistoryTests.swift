import XCTest
@testable import NextupKit

final class TraktHistoryTests: XCTestCase {
    private let show = MediaItem(kind: .series, tmdbID: 1399, imdbID: "tt0944947", title: "Game of Thrones")
    private let movie = MediaItem(kind: .movie, tmdbID: 70160, imdbID: "tt1392170", title: "The Hunger Games")

    func testRemainingCountsOnlyAiredRegularEpisodes() throws {
        let coverage = try XCTUnwrap(SeriesWatchCoverage(seasonCounts: [0: 20, 1: 3, 2: 7, 3: 5],
                                                        lastAiredSeason: 2, lastAiredEpisode: 2,
                                                        hasEnded: false))
        XCTAssertEqual(coverage.state(watched: ["1:1", "1:3", "2:2", "0:2", "2:7", "3:1"]), .remaining(2))
        XCTAssertNil(coverage.state(watched: ["0:2", "2:4", "3:1"]))
        XCTAssertEqual(coverage.state(watched: ["1:1", "1:2", "1:3", "2:1", "2:2"]), .caughtUp)
    }

    func testSeriesFinishesOnlyWithCompleteAiredCoverage() throws {
        let done: Set<String> = ["1:1", "1:2", "2:1"]
        let ended = try XCTUnwrap(SeriesWatchCoverage(seasonCounts: [1: 2, 2: 1],
                                                      lastAiredSeason: 2, lastAiredEpisode: 1,
                                                      hasEnded: true))
        XCTAssertEqual(ended.state(watched: done), .finished)
        XCTAssertEqual(ended.state(watched: ["1:1", "2:1"]), .remaining(1))
        let pending = try XCTUnwrap(SeriesWatchCoverage(seasonCounts: [1: 2, 2: 3],
                                                        lastAiredSeason: 2, lastAiredEpisode: 1,
                                                        hasEnded: true))
        XCTAssertEqual(pending.state(watched: done), .caughtUp)
        XCTAssertNil(SeriesWatchCoverage(seasonCounts: [2: 1], lastAiredSeason: 2, lastAiredEpisode: 1, hasEnded: true))
        XCTAssertNil(SeriesWatchCoverage(seasonCounts: [1: 1], lastAiredSeason: 1, lastAiredEpisode: 2, hasEnded: false))
    }

    func testSeriesCardHistoryIndexDeduplicatesAndTracksUnwatch() {
        var history = WatchedHistory()
        history.trakt.shows = [.init(item: show, episodes: ["1:1", "1:2"], lastWatchedAt: nil)]
        history.local.shows = [.init(item: show, episodes: ["1:2", "2:1"], lastWatchedAt: nil)]
        let keys = WatchedHistory.keys(show)
        for key in keys { XCTAssertEqual(history.watchedSeriesIndex()[key], ["1:1", "1:2", "2:1"]) }
        history.set(false, item: show, episodes: [(1, 2)], alsoTrakt: true)
        for key in keys { XCTAssertEqual(history.watchedSeriesIndex()[key], ["1:1", "2:1"]) }
    }

    func testMatchesByEitherID() {
        var history = WatchedHistory()
        history.trakt.movies = [.init(item: movie, lastWatchedAt: nil)]
        history.trakt.shows = [.init(item: show, episodes: ["1:1", "1:2", "2:3"], lastWatchedAt: nil)]
        // Same title known only by its TMDB id (an addon or TMDB row).
        XCTAssertTrue(history.isMovieWatched(MediaItem(kind: .movie, tmdbID: 70160, title: "x")))
        XCTAssertFalse(history.isMovieWatched(MediaItem(kind: .series, tmdbID: 70160, title: "x")))
        XCTAssertTrue(history.isEpisodeWatched(MediaItem(kind: .series, imdbID: "tt0944947", title: "x"), season: 2, episode: 3))
        XCTAssertFalse(history.isEpisodeWatched(show, season: 2, episode: 1))
        XCTAssertEqual(history.furthestEpisode(of: show)?.season, 2)
        XCTAssertEqual(history.furthestEpisode(of: show)?.episode, 3)
    }

    func testMarkingUpdatesBothCopiesAndUnwatchingClears() {
        var history = WatchedHistory()
        history.set(true, item: show, episodes: [(season: 1, episode: 4)], alsoTrakt: true)
        XCTAssertTrue(history.isEpisodeWatched(show, season: 1, episode: 4))
        XCTAssertEqual(history.trakt.shows.first?.episodes, ["1:4"])
        history.set(false, item: show, episodes: [(season: 1, episode: 4)], alsoTrakt: true)
        XCTAssertFalse(history.isEpisodeWatched(show, season: 1, episode: 4))
        history.set(true, item: movie, alsoTrakt: false)
        XCTAssertTrue(history.isMovieWatched(movie))
        XCTAssertTrue(history.trakt.movies.isEmpty)
    }

    func testRecentlyWatchedIsNewestFirstAndUnique() {
        var history = WatchedHistory()
        history.trakt.movies = [.init(item: movie, lastWatchedAt: Date(timeIntervalSince1970: 100))]
        history.trakt.shows = [.init(item: show, episodes: [], lastWatchedAt: Date(timeIntervalSince1970: 200))]
        history.local.movies = [.init(item: movie, lastWatchedAt: Date(timeIntervalSince1970: 50))]
        let recent = history.recentlyWatched()
        XCTAssertEqual(recent.map(\.item.title), ["Game of Thrones", "The Hunger Games"])
    }

    func testDecodesWrappedAndBareListEntries() throws {
        let json = #"""
        [{"watchers": 10, "movie": {"title": "Dune", "year": 2021, "ids": {"trakt": 1, "imdb": "tt1160419", "tmdb": 438631}}},
         {"type": "episode", "episode": {"season": 1, "number": 1}, "show": {"title": "Lost", "ids": {"tmdb": 4607}}},
         {"type": "person", "person": {"name": "Somebody"}},
         {"title": "Arrival", "year": 2016, "ids": {"imdb": "tt2543164"}},
         {"title": null, "ids": {}}]
        """#
        let entries = try JSONDecoder().decode([Lenient<TraktListEntry>].self, from: Data(json.utf8))
        let items = entries.compactMap { $0.value?.item(bare: .movie) }
        XCTAssertEqual(items.map(\.title), ["Dune", "Lost", "Arrival"])
        XCTAssertEqual(items[1].kind, .series)
    }

    func testChartPathsAndTitles() {
        XCTAssertEqual(TraktChart.watched.path(.series), "/shows/watched/weekly")
        XCTAssertEqual(TraktChart.trending.path(.movie), "/movies/trending")
        XCTAssertFalse(TraktChart.boxoffice.supports(.series))
    }

    func testLeftoverPositionsCountAsWatched() {
        let saved = Date(timeIntervalSince1970: 1_000), later = Date(timeIntervalSince1970: 2_000)
        let show = MediaItem(kind: .series, tmdbID: 1, title: "Show"), movie = MediaItem(kind: .movie, tmdbID: 2, title: "Movie")
        var history = WatchedHistory()
        history.set(true, item: show, episodes: [(season: 1, episode: 1)], alsoTrakt: false, at: later)
        history.set(true, item: movie, alsoTrakt: true, at: later)
        XCTAssertTrue(history.isWatched(show, season: 1, episode: 1, since: saved))
        XCTAssertFalse(history.isWatched(show, season: 1, episode: 2, since: saved))
        XCTAssertTrue(history.isWatched(movie, season: nil, episode: nil, since: saved))
        // Started again after it was watched: still in progress.
        let again = Date(timeIntervalSince1970: 3_000)
        XCTAssertFalse(history.isWatched(show, season: 1, episode: 1, since: again))
        XCTAssertFalse(history.isWatched(movie, season: nil, episode: nil, since: again))
    }

    func testUnwatchedByHandIsRemembered() {
        let show = MediaItem(kind: .series, tmdbID: 1, title: "Show")
        var history = WatchedHistory()
        history.set(false, item: show, episodes: [(season: 1, episode: 1)], alsoTrakt: true)
        XCTAssertTrue(history.isMarkedUnwatched(show, season: 1, episode: 1))
        history.set(true, item: show, episodes: [(season: 1, episode: 1)], alsoTrakt: true)
        XCTAssertFalse(history.isMarkedUnwatched(show, season: 1, episode: 1))
    }
}
