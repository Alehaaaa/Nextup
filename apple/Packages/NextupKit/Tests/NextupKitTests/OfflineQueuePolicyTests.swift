import XCTest
@testable import NextupKit

final class OfflineQueuePolicyTests: XCTestCase {
    func testBudgetCountsCommittedAndUnknownSizesWithoutOverflow() {
        let gb = OfflineQueuePolicy.gigabyte
        XCTAssertEqual(OfflineQueuePolicy.reservation(expected: -1), gb)
        XCTAssertEqual(OfflineQueuePolicy.reservation(expected: 0, received: 3 * gb), 3 * gb)
        XCTAssertEqual(OfflineQueuePolicy.reservation(expected: 10, received: 12), 12)
        XCTAssertTrue(OfflineQueuePolicy.fits(gb, committed: [3 * gb, gb], budgetGB: 5))
        XCTAssertFalse(OfflineQueuePolicy.fits(gb + 1, committed: [3 * gb, gb], budgetGB: 5))
        XCTAssertFalse(OfflineQueuePolicy.fits(1, committed: [Int64.max, Int64.max], budgetGB: 5))
        XCTAssertTrue(OfflineQueuePolicy.fits(Int64.max, committed: [Int64.max], budgetGB: 0))
    }

    func testDiskReserveAndCleanupGrace() {
        let gb = OfflineQueuePolicy.gigabyte
        XCTAssertTrue(OfflineQueuePolicy.hasDiskSpace(for: gb, free: 2 * gb))
        XCTAssertFalse(OfflineQueuePolicy.hasDiskSpace(for: gb, free: gb))
        XCTAssertTrue(OfflineQueuePolicy.hasDiskSpace(for: gb, free: nil))
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(OfflineQueuePolicy.cleanupIsDue(watchedSince: nil, now: now))
        XCTAssertFalse(OfflineQueuePolicy.cleanupIsDue(watchedSince: now.addingTimeInterval(-86_399), now: now))
        XCTAssertTrue(OfflineQueuePolicy.cleanupIsDue(watchedSince: now.addingTimeInterval(-86_400), now: now))
    }

    func testEpisodeWindowStopsAtUnairedAndIgnoresWrongSeasonAndDuplicates() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let entries = [
            Episode(season: 2, number: 6, title: "Later"),
            Episode(season: 2, number: 2, title: "Already past"),
            Episode(season: 0, number: 4, title: "Special"),
            Episode(season: 2, number: 5, title: "Not yet", airDate: now.addingTimeInterval(10)),
            Episode(season: 2, number: 4, title: "Just aired", airDate: now),
            Episode(season: 2, number: 3, title: "First"),
            Episode(season: 2, number: 3, title: "Duplicate")
        ]
        let selection = OfflineQueuePolicy.airedEpisodes(entries, season: 2, after: 2, asOf: now)
        XCTAssertEqual(selection.episodes.map(\.number), [3, 4])
        XCTAssertTrue(selection.reachedFuture)
    }
}
