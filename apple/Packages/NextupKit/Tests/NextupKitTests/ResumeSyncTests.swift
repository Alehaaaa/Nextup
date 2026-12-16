import Foundation
import XCTest
@testable import NextupKit

final class ResumeSyncTests: XCTestCase {
    private func state(_ progress: [WatchProgress] = [], visibility: [ResumeVisibility]? = nil) -> SyncState {
        var state = SyncState(settingsChangedAt: .distantPast, addons: [], favorites: [], watchlist: [],
                              secrets: [:], progress: progress)
        state.resumeVisibility = visibility
        return state
    }

    func testNewestEpisodeDoesNotRewindAfterAStaleSync() throws {
        let title = MediaItem(kind: .series, tmdbID: 27, title: "Test", year: 2026)
        let older = WatchProgress(item: title, season: 1, episode: 8, position: 215.5, duration: 2000,
                                  updatedAt: Date(timeIntervalSince1970: 10))
        let newer = WatchProgress(item: title, season: 2, episode: 1, position: 9.75, duration: 2000,
                                  updatedAt: Date(timeIntervalSince1970: 20))
        let name = "resume-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = WatchProgressStore(store: DefaultsStore(defaults: defaults))

        store.record(newer)
        store.replaceAll([older])
        store.record(older)
        XCTAssertEqual(store.all(), [newer])
        XCTAssertEqual(store.position(for: title, season: 2, episode: 1), 9.75)
        XCTAssertNil(store.position(for: title, season: 2, episode: 2))
        XCTAssertEqual(state([older]).merged(with: state([newer])).progress, [newer])
        XCTAssertEqual(state([newer]).merged(with: state([older])).progress, [newer])
    }

    func testFinishedMoviePreventsOfflineDeviceFromRestoringPartialPosition() throws {
        let title = MediaItem(kind: .movie, tmdbID: 123, title: "Film")
        let start = Date(timeIntervalSince1970: 10)
        let older = WatchProgress(item: title, position: 20, duration: 100, updatedAt: start)
        let finished = WatchProgress(item: title, position: 100, duration: 100, updatedAt: start.addingTimeInterval(1))
        let name = "resume-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = WatchProgressStore(store: DefaultsStore(defaults: defaults))
        store.record(older)
        store.replaceAll(state([older]).merged(with: state([finished])).progress)
        XCTAssertNil(store.position(for: title, season: nil, episode: nil))
        XCTAssertNil(store.position(for: title.id))
        XCTAssertTrue(store.all().isEmpty)
        XCTAssertEqual(store.syncSnapshot(), [finished])
    }

    func testHideAndUndoMergeAcrossAliasesWithoutDestroyingResume() throws {
        let title = MediaItem(kind: .series, tmdbID: 12, title: "Test")
        let alias = MediaItem(kind: .series, tmdbID: 12, imdbID: "tt1234567", title: "Test")
        let started = Date(timeIntervalSince1970: 10)
        let progress = WatchProgress(item: title, season: 1, episode: 1, position: 9.75, duration: 2000, updatedAt: started)
        let hide = ResumeVisibility(item: title, hidden: true, updatedAt: started.addingTimeInterval(1))
        let undo = ResumeVisibility(item: alias, hidden: false, updatedAt: started.addingTimeInterval(2))
        let old = state([progress])
        XCTAssertNil(try JSONDecoder().decode(SyncState.self, from: JSONEncoder().encode(old)).resumeVisibility)
        let hidden = old.merged(with: state(visibility: [hide]))
        XCTAssertEqual(hidden.progress, [progress])
        XCTAssertEqual(hidden.resumeVisibility, [hide])
        let visible = state(visibility: [undo]).merged(with: hidden)
        XCTAssertEqual(visible.progress, [progress])
        XCTAssertEqual(visible.resumeVisibility, [undo])
    }
}
