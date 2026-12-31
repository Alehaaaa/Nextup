import XCTest
@testable import NextupKit

final class PlayerChromeLayoutTests: XCTestCase {
    func testLandscapeTimelineMovesSubtitlesAboveButtons() {
        let phone = PlayerChromeLayout.subtitlePositionLimit(timelineTop: 292, playerHeight: 390)
        XCTAssertEqual(phone, 72)
        XCTAssertEqual(PlayerChromeLayout.subtitlePosition(preferred: 100, limit: phone), 72)
        let tablet = PlayerChromeLayout.subtitlePositionLimit(timelineTop: 712, playerHeight: 820)
        XCTAssertEqual(tablet, 85)
    }

    func testExplicitRaisedPlacementAndControlHidingRestorePreference() {
        XCTAssertEqual(PlayerChromeLayout.subtitlePosition(preferred: 65, limit: 72), 65)
        XCTAssertEqual(PlayerChromeLayout.subtitlePosition(preferred: 95, limit: nil), 95)
        XCTAssertEqual(PlayerChromeLayout.subtitlePosition(preferred: 100, limit: .infinity), 100)
    }

    func testUnmeasuredAndInvalidGeometryDoesNotOverrideSubtitles() {
        XCTAssertNil(PlayerChromeLayout.subtitlePositionLimit(timelineTop: 0, playerHeight: 0))
        XCTAssertNil(PlayerChromeLayout.subtitlePositionLimit(timelineTop: 10, playerHeight: .infinity))
        XCTAssertNil(PlayerChromeLayout.subtitlePositionLimit(timelineTop: 400, playerHeight: 390))
        XCTAssertNil(PlayerChromeLayout.subtitlePositionLimit(timelineTop: 100, playerHeight: 390, gap: -1))
        XCTAssertEqual(PlayerChromeLayout.subtitlePositionLimit(timelineTop: 3, playerHeight: 100), 0)
    }
}
