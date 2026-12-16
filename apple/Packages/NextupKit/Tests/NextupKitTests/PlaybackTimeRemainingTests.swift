import Foundation
import XCTest
@testable import NextupKit

final class PlaybackTimeRemainingTests: XCTestCase {
    func testUsesExactLocalDurationAndNeverShowsZeroWhilePlaying() {
        XCTAssertEqual(PlaybackTimeRemaining.minutes(position: 600, duration: 4800), 70)
        XCTAssertEqual(PlaybackTimeRemaining.minutes(position: 3600, duration: 5520), 32)
        XCTAssertEqual(PlaybackTimeRemaining.minutes(position: 59, duration: 60), 1)
        XCTAssertNil(PlaybackTimeRemaining.minutes(position: 60, duration: 60))
        XCTAssertNil(PlaybackTimeRemaining.minutes(position: -.infinity, duration: 60))
        XCTAssertNil(PlaybackTimeRemaining.minutes(position: 0, duration: .infinity))
    }

    func testTrackerRequiresAnActualRuntime() {
        XCTAssertEqual(PlaybackTimeRemaining.minutes(progress: 0.5, runtimeMinutes: 64), 32)
        XCTAssertNil(PlaybackTimeRemaining.minutes(progress: 0.5, runtimeMinutes: nil))
        XCTAssertNil(PlaybackTimeRemaining.minutes(progress: 0.5, runtimeMinutes: 0))
        XCTAssertNil(PlaybackTimeRemaining.minutes(progress: .nan, runtimeMinutes: 64))
        XCTAssertNil(PlaybackTimeRemaining.minutes(progress: 1, runtimeMinutes: 64))
    }
}
