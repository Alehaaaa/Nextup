import Foundation
import XCTest
@testable import NextupKit

final class DirectorDiscoveryTests: XCTestCase {
    func testRotationWrapsAndIsBounded() {
        let follows = (1...5).map { TMDBRef(id: $0, name: "Director \($0)") }
        XCTAssertEqual(DirectorDiscovery.candidates(follows, rotation: 4).map(\.id), [5, 1, 2])
        XCTAssertEqual(DirectorDiscovery.candidates(follows, rotation: 5).map(\.id), [1, 2, 3])
        XCTAssertEqual(DirectorDiscovery.candidates([], rotation: 22), [])
        XCTAssertEqual(DirectorDiscovery.candidates(follows, rotation: 0, limit: 0), [])
    }

    func testUnfollowSurvivesAnOlderDeviceAndMergesOtherDirectors() {
        let director = TMDBRef(id: 1, name: "Director One")
        let then = Date(timeIntervalSince1970: 10)
        let follow = DirectorFollow(director: director, isFollowing: true, updatedAt: then)
        let unfollow = DirectorFollow(director: director, isFollowing: false, updatedAt: then.addingTimeInterval(1))
        let other = DirectorFollow(director: TMDBRef(id: 2, name: "Director Two"), isFollowing: true, updatedAt: then)
        XCTAssertEqual(DirectorFollow.merged([other, unfollow, follow]), [unfollow, other])
        XCTAssertEqual(DirectorFollow.merged([follow, other, unfollow]), [unfollow, other])
        let tied = DirectorFollow(director: director, isFollowing: true, updatedAt: unfollow.updatedAt)
        XCTAssertEqual(DirectorFollow.merged([unfollow, tied]), [unfollow])
        XCTAssertEqual(DirectorFollow.merged([tied, unfollow]), [unfollow])
    }

    func testOnlyReleasedNonAdultDirectedFilmsAndNoDuplicateCredits() throws {
        let raw = """
        {"cast":[{"id":2,"title":"Actor Only","job":"Director","release_date":"2022-02-01"}],
         "crew":[
            {"id":1,"title":"Directed","job":"Director","release_date":"2022-02-01","vote_count":15},
            {"id":1,"title":"Directed","job":"Director","release_date":"2022-02-01","vote_count":15},
            {"id":3,"title":"Wrote","job":"Screenplay","release_date":"2022-02-01","vote_count":900},
            {"id":4,"title":"Assistant","job":"Assistant Director","release_date":"2022-02-01"},
            {"id":5,"title":"Future","job":"Director","release_date":"2027-02-01","vote_count":50},
            {"id":6,"title":"Adult","job":"Director","release_date":"2022-02-01","adult":true},
            {"id":7,"title":"Unconfirmed","job":"Director","release_date":""},
            {"id":8,"title":"More Popular","job":"Director","release_date":"2023-02-01","vote_count":40}
         ]}
        """
        let credits = try JSONDecoder().decode(DirectorDiscovery.Credits.self, from: Data(raw.utf8))
        let today = try XCTUnwrap(TMDBClient.dateFormatter.date(from: "2026-12-16"))
        XCTAssertEqual(credits.movies(releasedBy: today).map(\.tmdbID), [8, 1])
        XCTAssertEqual(credits.movies(releasedBy: today, asActor: true).map(\.tmdbID), [2])
    }

    func testLocalAndRemoteWatchedHistoryDoesNotHideARemake() {
        let watchedHere = MediaItem(kind: .movie, tmdbID: 1, title: "Same Title")
        let watchedOnTrakt = MediaItem(kind: .movie, tmdbID: 2, title: "Watched on Trakt")
        let unwatchedRemake = MediaItem(kind: .movie, tmdbID: 3, title: "Same Title")
        let history = WatchedHistory(trakt: .init(movies: [.init(item: watchedOnTrakt, lastWatchedAt: nil)]),
                                     local: .init(movies: [.init(item: watchedHere, lastWatchedAt: nil)]))
        XCTAssertEqual(DirectorDiscovery.unwatched([watchedHere, unwatchedRemake, watchedOnTrakt], history: history),
                       [unwatchedRemake])
    }
}
