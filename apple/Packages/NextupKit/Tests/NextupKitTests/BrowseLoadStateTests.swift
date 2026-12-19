import Foundation
import XCTest
@testable import NextupKit

final class BrowseLoadStateTests: XCTestCase {
    private let a = MediaItem(kind: .movie, tmdbID: 1, title: "First")
    private let b = MediaItem(kind: .movie, tmdbID: 2, title: "Second")

    func testURLCancellationPreservesGridAndPagination() throws {
        var state = BrowseLoadState<String>()
        let initial = state.refresh(for: "trakt")
        state.complete(initial, result: .init(items: [a, a], hasMore: true))
        let refresh = state.refresh(for: "trakt")
        XCTAssertEqual(state.items, [a])
        XCTAssertEqual(refresh.offset, 0)
        state.fail(refresh, error: URLError(.cancelled))
        XCTAssertEqual(state.items, [a])
        XCTAssertNil(state.issue)
        XCTAssertFalse(state.isLoading)
        let next = try XCTUnwrap(state.next(for: "trakt"))
        XCTAssertEqual(next.offset, 2)
        XCTAssertEqual(next.page, 2)
    }

    func testColdCancellationOffersRetryInsteadOfEmptyResult() {
        var state = BrowseLoadState<String>()
        let first = state.refresh(for: "trakt")
        state.fail(first, error: URLError(.cancelled))
        XCTAssertEqual(state.issue, .interrupted)
        XCTAssertFalse(state.isLoading)
        let retry = state.refresh(for: "trakt")
        state.complete(retry, result: .init(items: [b], hasMore: false))
        XCTAssertEqual(state.items, [b])
        XCTAssertNil(state.issue)
    }

    func testOlderRequestsCannotOverwriteNewScopeOrClearItsSpinner() {
        var state = BrowseLoadState<String>()
        let stale = state.refresh(for: "old account")
        let current = state.refresh(for: "new account")
        XCTAssertTrue(state.items.isEmpty)
        state.fail(stale, error: URLError(.cancelled))
        state.complete(stale, result: .init(items: [a], hasMore: false))
        XCTAssertTrue(state.isLoading)
        XCTAssertTrue(state.items.isEmpty)
        state.complete(current, result: .init(items: [b], hasMore: false))
        XCTAssertEqual(state.items, [b])
    }

    func testRealFailurePreservesGridUntilSuccessfulReplacement() {
        var state = BrowseLoadState<String>()
        let first = state.refresh(for: "trakt")
        state.complete(first, result: .init(items: [a], hasMore: true))
        let failed = state.refresh(for: "trakt")
        state.fail(failed, error: URLError(.notConnectedToInternet))
        XCTAssertEqual(state.items, [a])
        XCTAssertEqual(state.issue, .failed)
        let retry = state.refresh(for: "trakt")
        state.complete(retry, result: .init(items: [b], hasMore: false))
        XCTAssertEqual(state.items, [b])
        XCTAssertNil(state.issue)
    }
}
