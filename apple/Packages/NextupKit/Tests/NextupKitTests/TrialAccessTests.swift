import XCTest
@testable import NextupKit

final class TrialAccessTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    func testExactExpiryAndCredentialsStaySeparate() {
        let pilot = MemorySecretStore()
        let personal = MemorySecretStore([
            SecretKey.allDebridToken: "fixture-personal-ad",
            SecretKey.omdbKey: "fixture-personal-omdb"
        ])
        let clock = Clock()
        let start = clock.now
        let trial = TrialAccess(store: pilot, now: { clock.now })
        XCTAssertEqual(trial.status, .notStarted)
        XCTAssertNil(trial.allDebridKey())
        XCTAssertFalse(trial.activate(allDebrid: "   ", omdb: nil))
        XCTAssertTrue(trial.activate(allDebrid: "fixture-trial-ad", omdb: "fixture-trial-omdb"))
        let relaunched = TrialAccess(store: pilot, now: { clock.now })
        let end = start.addingTimeInterval(TrialAccess.duration)
        XCTAssertEqual(relaunched.status, .active(until: end))
        clock.now = end.addingTimeInterval(-0.001)
        XCTAssertEqual(relaunched.allDebridKey(), "fixture-trial-ad")
        XCTAssertEqual(relaunched.omdbKey(), "fixture-trial-omdb")
        XCTAssertFalse(relaunched.activate(allDebrid: "replacement", omdb: nil))
        for key in SecretKey.synced { XCTAssertNil(pilot.string(for: key)) }
        clock.now = end
        XCTAssertNil(relaunched.allDebridKey())
        XCTAssertEqual(relaunched.status, .expired)
        XCTAssertNil(pilot.string(for: "trial.alldebrid"))
        XCTAssertNil(pilot.string(for: "trial.omdb"))
        clock.now = start
        XCTAssertEqual(TrialAccess(store: pilot, now: { clock.now }).status, .expired)
        XCTAssertFalse(relaunched.activate(allDebrid: "replacement", omdb: nil))
        XCTAssertEqual(personal.string(for: SecretKey.allDebridToken), "fixture-personal-ad")
        XCTAssertEqual(personal.string(for: SecretKey.omdbKey), "fixture-personal-omdb")
    }

    func testOMDbOptionalAndClockBeforeStartFailsClosed() {
        let clock = Clock()
        let trial = TrialAccess(store: MemorySecretStore(), now: { clock.now })
        XCTAssertTrue(trial.activate(allDebrid: "fixture", omdb: " "))
        XCTAssertNil(trial.omdbKey())
        clock.now = clock.now.addingTimeInterval(-1)
        XCTAssertEqual(trial.status, .expired)
        XCTAssertNil(trial.allDebridKey())
    }

    func testPreviouslyCreatedAllDebridClientRejectsExpiredAccessBeforeNetwork() async {
        let clock = Clock()
        let trial = TrialAccess(store: MemorySecretStore(), now: { clock.now })
        XCTAssertTrue(trial.activate(allDebrid: "fixture", omdb: nil))
        let retained = AllDebridClient(keyProvider: { trial.allDebridKey() })
        clock.now = clock.now.addingTimeInterval(TrialAccess.duration)
        do {
            _ = try await retained.account()
            XCTFail("An expired client accepted a new request")
        } catch let error as DebridError {
            XCTAssertEqual(error.errorDescription, "AllDebrid access is no longer available.")
        } catch {
            XCTFail("Unexpected error")
        }
    }
}
