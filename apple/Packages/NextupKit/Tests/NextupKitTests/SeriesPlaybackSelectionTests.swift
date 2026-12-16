import XCTest
@testable import NextupKit

final class SeriesPlaybackSelectionTests: XCTestCase {
    let show = MediaItem(kind: .series, tmdbID: 1, imdbID: "tt1234567", title: "Test Series")
    var seasons: [SeasonSummary] {
        (1...8).map { SeasonSummary(number: $0, name: "Season \($0)", episodeCount: 23) }
    }

    func testResetThenMarkThroughWithStaleTrackerAndStaleResume() {
        let before = Date(timeIntervalSince1970: 100)
        let reset = Date(timeIntervalSince1970: 200)
        let stale = WatchedHistory.Snapshot(shows: [.init(
            item: show, episodes: (1...23).map { "8:\($0)" }, lastWatchedAt: before)])
        var history = WatchedHistory(trakt: stale)
        history.set(false, item: show, episodes: (1...23).map { (8, $0) }, alsoTrakt: true, at: reset)
        history.set(true, item: show, episodes: (1...7).map { (8, $0) }, alsoTrakt: true,
                    at: reset.addingTimeInterval(1))
        history.trakt = stale
        let old = WatchProgress(item: show, season: 8, episode: 20, position: 100, duration: 200, updatedAt: before)
        XCTAssertFalse(history.isEpisodeWatched(show, season: 8, episode: 8))
        XCTAssertFalse(history.isWatched(show, season: 8, episode: 8, since: before))
        XCTAssertEqual(history.watchedSeriesIndex()["imdb:tt1234567"]?.count, 7)
        XCTAssertEqual(SeriesPlaybackSelection.resolve(item: show, seasons: seasons, history: history, progress: old),
                       .next(season: 8, episode: 8))
        let new = WatchProgress(item: show, season: 8, episode: 8, position: 100, duration: 200,
                                updatedAt: reset.addingTimeInterval(10))
        XCTAssertEqual(SeriesPlaybackSelection.resolve(item: show, seasons: seasons, history: history, progress: new),
                       .resume(season: 8, episode: 8))
    }

    func testWatchedFinaleDoesNotSkipTheNextUnwatchedEpisode() {
        var history = WatchedHistory(trakt: .init(shows: [
            .init(item: show, episodes: (1...7).map { "8:\($0)" } + ["8:23"], lastWatchedAt: nil)
        ]))
        XCTAssertEqual(SeriesPlaybackSelection.resolve(item: show, seasons: seasons, history: history, progress: nil),
                       .next(season: 8, episode: 8))
        history.set(false, item: show, episodes: (8...22).map { (8, $0) }, alsoTrakt: true)
        XCTAssertEqual(SeriesPlaybackSelection.resolve(item: show, seasons: seasons, history: history, progress: nil),
                       .next(season: 8, episode: 8))
        history.set(true, item: show, episodes: (8...23).map { (8, $0) }, alsoTrakt: true)
        XCTAssertEqual(SeriesPlaybackSelection.resolve(item: show, seasons: seasons, history: history, progress: nil),
                       .replay(season: 1))
    }

    func testFinishedEpisodeRollsOverWithoutGuessingAnEpisodePastTheFinale() {
        let history = WatchedHistory()
        let old = WatchProgress(item: show, season: 7, episode: 23, position: 1, duration: 1)
        XCTAssertEqual(SeriesPlaybackSelection.resolve(item: show, seasons: seasons, history: history, progress: old),
                       .next(season: 8, episode: 1))
        let done = WatchProgress(item: show, season: 8, episode: 23, position: 1, duration: 1)
        XCTAssertEqual(SeriesPlaybackSelection.resolve(item: show, seasons: seasons, history: history, progress: done),
                       .replay(season: 1))
        XCTAssertEqual(SeriesPlaybackSelection.resolve(item: show, seasons: seasons, history: history, progress: nil),
                       .start(season: 1))
    }

    func testManualResetClearsOnlyAffectedSeekPositions() {
        let name = "nextup.tests.manual-reset.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let progress = WatchProgressStore(store: DefaultsStore(defaults: defaults))
        progress.record(.init(item: show, season: 7, episode: 23, position: 100, duration: 200))
        progress.record(.init(item: show, season: 8, episode: 8, position: 110, duration: 200))
        progress.record(.init(item: show, season: 8, episode: 9, position: 90, duration: 200))
        progress.clearPositions(for: show, season: 8, episodes: [8])
        XCTAssertNil(progress.position(for: show, season: 8, episode: 8))
        XCTAssertEqual(progress.position(for: show, season: 7, episode: 23), 100)
        XCTAssertEqual(progress.position(for: show, season: 8, episode: 9), 90)
    }
}
