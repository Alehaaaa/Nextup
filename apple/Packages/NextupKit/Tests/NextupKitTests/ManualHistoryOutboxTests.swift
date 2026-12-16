import XCTest
@testable import NextupKit

final class ManualHistoryOutboxTests: XCTestCase {
    let item = MediaItem(kind: .series, tmdbID: 693, imdbID: "tt0410975", title: "Test show")

    func edit(_ episode: Int, _ watched: Bool, account: String = "A",
              tracker: HistoryTracker = .trakt, time: TimeInterval = 10) -> ManualHistoryEdit {
        ManualHistoryEdit(tracker: tracker, account: account, item: item, season: 8, episode: episode,
                          watched: watched, at: Date(timeIntervalSince1970: time))
    }

    func testLatestEditWinsWhileTrackerAndAccountStayIsolated() {
        let marks = (1...23).map { edit($0, false) }
        let oneThroughSeven = (1...7).map { edit($0, true, time: 11) }
        let other = edit(2, false, account: "B")
        let simkl = edit(2, false, tracker: .simkl)
        let result = ManualHistoryEdit.merging(marks + [other, simkl], oneThroughSeven)
        XCTAssertEqual(result.count, 25)
        XCTAssertEqual(result.filter { $0.tracker == .trakt && $0.account == "A" && $0.watched }.count, 7)
        XCTAssertEqual(result.filter { $0.tracker == .trakt && $0.account == "A" && !$0.watched }.count, 16)
        XCTAssertTrue(result.contains(other))
        XCTAssertTrue(result.contains(simkl))
    }

    func testPendingQueueSurvivesFreshStoreAndReceiptsDoNotRemoveNewerEdits() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ManualHistoryOutboxStore(directory: dir)
        XCTAssertTrue(try store.load().isEmpty)
        let pending = [edit(8, false)]
        try store.save(pending)
        let fresh = ManualHistoryOutboxStore(directory: dir)
        XCTAssertEqual(try fresh.load(), pending)
        let sent = Set(pending.map(\.id))
        let new = edit(8, true, time: 12)
        let afterReply = try ManualHistoryEdit.merging(fresh.load(), [new]).filter { !sent.contains($0.id) }
        XCTAssertEqual(afterReply, [new])
    }

    func testBundlesExplicitEpisodesAndStableTimestamps() throws {
        let edits = (8...23).map { edit($0, false, tracker: .simkl) }
        let data = try ManualHistoryEdit.payload(edits, tracker: .simkl, watched: false)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let shows = try XCTUnwrap(json["shows"] as? [[String: Any]])
        XCTAssertEqual(shows.count, 1)
        XCTAssertEqual(shows[0]["use_tmdb_seasons"] as? Bool, true)
        let seasons = try XCTUnwrap(shows[0]["seasons"] as? [[String: Any]])
        XCTAssertEqual(seasons[0]["number"] as? Int, 8)
        let episodes = try XCTUnwrap(seasons[0]["episodes"] as? [[String: Any]])
        XCTAssertEqual(episodes.compactMap { $0["number"] as? Int }, Array(8...23))
        XCTAssertNil(episodes.first?["watched_at"])
        let watch = [edit(7, true, time: 1500)]
        XCTAssertEqual(try ManualHistoryEdit.payload(watch, tracker: .trakt, watched: true),
                       try ManualHistoryEdit.payload(watch, tracker: .trakt, watched: true))
    }

    func testUnsafeOrUnconfirmedWritesAreNotAcknowledged() throws {
        XCTAssertThrowsError(try ManualHistoryEdit.validateResponse(Data(#"{"deleted":{"episodes":15},"not_found":{"episodes":[{"id":7}]}}"#.utf8)))
        XCTAssertThrowsError(try ManualHistoryEdit.validateResponse(Data(#"{"success":true}"#.utf8)))
        XCTAssertNoThrow(try ManualHistoryEdit.validateResponse(Data(#"{"deleted":{"episodes":0},"not_found":{"episodes":[]}}"#.utf8)))
        let movie = MediaItem(kind: .movie, tmdbID: 33, title: "Test movie")
        let remove = ManualHistoryEdit(tracker: .simkl, account: "A", item: movie,
                                       season: nil, episode: nil, watched: false, at: Date())
        XCTAssertThrowsError(try ManualHistoryEdit.payload([remove], tracker: .simkl, watched: false))
    }

    func testCancelsUnsentSimklMovieAddWithoutTouchingOtherConnections() {
        let movie = MediaItem(kind: .movie, tmdbID: 33, title: "Test movie")
        let sameID = ManualHistoryEdit(tracker: .simkl, account: "A", item: movie,
                                       season: nil, episode: nil, watched: true, at: Date())
        let otherAccount = ManualHistoryEdit(tracker: .simkl, account: "B", item: movie,
                                             season: nil, episode: nil, watched: true, at: Date())
        XCTAssertEqual(ManualHistoryEdit.cancellingSimklMovieAdd([sameID, otherAccount], item: movie, account: "A"),
                       [otherAccount])
    }

    func testPendingTraktResetSurvivesAStalePullBeforeSend() {
        let stale = WatchedHistory.Snapshot(shows: [.init(item: item, episodes: ["8:7", "8:8"], lastWatchedAt: nil)])
        let effective = WatchedHistory.applyingPendingTrakt([edit(8, false), edit(6, true)], to: stale)
        XCTAssertEqual(Set(effective.shows[0].episodes), ["8:6", "8:7"])
    }
}
