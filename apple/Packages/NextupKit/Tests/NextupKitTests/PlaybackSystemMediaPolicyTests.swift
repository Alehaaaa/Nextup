import XCTest
@testable import NextupKit

final class PlaybackSystemMediaPolicyTests: XCTestCase {
    func testPlayingResumesOnlyWhenAllowed() {
        var p = PlaybackSystemMediaPolicy()
        p.interruptionBegan(wasPlaying: true)
        XCTAssertTrue(p.mustStayPaused)
        XCTAssertTrue(p.interruptionEnded(shouldResume: true, canResume: true))
        XCTAssertFalse(p.mustStayPaused)
        XCTAssertFalse(p.interruptionEnded(shouldResume: true, canResume: true))
    }

    func testAlreadyPausedOrBackgroundDoesNotResume() {
        for (playing, allowed, foreground) in [(false, true, true), (true, false, true), (true, true, false)] {
            var p = PlaybackSystemMediaPolicy()
            p.interruptionBegan(wasPlaying: playing)
            XCTAssertFalse(p.interruptionEnded(shouldResume: allowed, canResume: foreground))
        }
    }

    func testRemovalCancelsResumeInEitherNotificationOrder() {
        for routeFirst in [false, true] {
            var p = PlaybackSystemMediaPolicy()
            if routeFirst { p.routeDisconnected() }
            p.interruptionBegan(wasPlaying: true)
            if !routeFirst { p.routeDisconnected() }
            XCTAssertFalse(p.interruptionEnded(shouldResume: true, canResume: true))
            XCTAssertTrue(p.mustStayPaused)
            p.userPlayed()
            XCTAssertFalse(p.mustStayPaused)
        }
    }

    func testExplicitPauseDuringInterruptionCancelsResume() {
        var p = PlaybackSystemMediaPolicy()
        p.interruptionBegan(wasPlaying: true)
        p.userPaused()
        p.interruptionBegan(wasPlaying: true) // duplicate notification must not undo the pause
        XCTAssertFalse(p.interruptionEnded(shouldResume: true, canResume: true))
    }
}
