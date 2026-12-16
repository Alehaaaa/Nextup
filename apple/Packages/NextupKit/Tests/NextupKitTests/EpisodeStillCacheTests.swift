import Foundation
import XCTest
@testable import NextupKit

final class EpisodeStillCacheTests: XCTestCase {
    func testStillSurvivesRecreationButNotAnEpisodeOrAccountChange() throws {
        var cache = EpisodeStillCache()
        let url = try XCTUnwrap(URL(string: "https://example.com/still.jpg"))
        let now = Date(timeIntervalSince1970: 100)
        func key(_ episode: Int, _ accounts: Int) -> EpisodeStillCache.Key {
            .init(title: "tmdb:3", season: 2, episode: episode, accounts: accounts)
        }
        cache.remember(url, for: key(4, 1), at: now)
        XCTAssertEqual(cache[key(4, 1)]?.url, url)
        XCTAssertEqual(cache[key(4, 1)]?.isFresh(at: now.addingTimeInterval(30)), true)
        XCTAssertEqual(cache[key(4, 1)]?.isFresh(at: now.addingTimeInterval(1200)), false)
        XCTAssertNil(cache[key(5, 1)])
        XCTAssertNil(cache[key(4, 2)])
    }

    func testMissingStillExpiresSoonAndCacheIsBounded() {
        var cache = EpisodeStillCache(capacity: 1)
        let a = EpisodeStillCache.Key(title: "tmdb:3", season: 2, episode: 4, accounts: 0)
        let b = EpisodeStillCache.Key(title: "tmdb:3", season: 2, episode: 5, accounts: 0)
        let now = Date(timeIntervalSince1970: 100)
        cache.remember(nil, for: a, at: now)
        XCTAssertNotNil(cache[a])
        XCTAssertEqual(cache[a]?.isFresh(at: now.addingTimeInterval(60)), false)
        cache.remember(nil, for: b, at: now)
        XCTAssertNil(cache[a])
        XCTAssertNotNil(cache[b])
    }
}
