import XCTest
@testable import NextupKit

final class ClipDiscoveryPolicyTests: XCTestCase {
    private func title(_ id: Int, kind: MediaKind = .movie, imdb: String? = nil) -> MediaItem {
        MediaItem(kind: kind, tmdbID: id, imdbID: imdb, title: "Title \(id)")
    }

    func testQueueRetainsWholePageAndDeduplicatesAcrossMetadataAliases() {
        var queue = ClipTitleQueue()
        let feedback = ClipFeedback()
        queue.enqueue((1...60).map { title($0) }, scope: .forYou, feedback: feedback)
        XCTAssertEqual(queue.take(12, feedback: feedback).map(\.tmdbID), Array(1...12).map(Optional.some))
        XCTAssertEqual(queue.count, 48)
        queue.enqueue([title(1, imdb: "tt1234567"), title(61), title(1, kind: .series)], scope: .forYou, feedback: feedback)
        XCTAssertEqual(queue.count, 50)
        XCTAssertEqual(queue.take(100, feedback: feedback).last?.kind, .series)
        XCTAssertTrue(queue.isEmpty)
    }

    func testFeedbackIsExplicitAndAppliesToPendingTitles() throws {
        let a = title(1), b = title(2), series = title(3, kind: .series)
        var feedback = ClipFeedback(), queue = ClipTitleQueue()
        queue.enqueue([a, b, series], scope: .movies, feedback: feedback)
        feedback.record(title(1, imdb: "tt1234567"), interested: false)
        XCTAssertEqual(queue.take(10, feedback: feedback), [b])
        feedback.record(a, interested: true)
        XCTAssertFalse(feedback.excludes(a))
        XCTAssertEqual(feedback.preferred, [a])
        XCTAssertEqual(try JSONDecoder().decode(ClipFeedback.self, from: JSONEncoder().encode(feedback)), feedback)
    }

    func testNewPersonalizedSeedsBlendIntoRemainingQueueWithoutDiscardingIt() {
        var queue = ClipTitleQueue()
        let feedback = ClipFeedback()
        queue.enqueue([title(1), title(2), title(3), title(4)], scope: .forYou, feedback: feedback)
        _ = queue.take(1, feedback: feedback)
        queue.blendInPersonalized([title(1), title(5), title(6)], feedback: feedback)
        XCTAssertEqual(queue.take(10, feedback: feedback).map(\.tmdbID),
                       [2, 5, 3, 6, 4].map(Optional.some))
    }

    func testPersonalizedAndDiscoveryAreInterleaved() {
        let result = ClipDiscoveryPolicy.blend(personalized: [title(1), title(2)],
                                               discovery: [title(3), title(4), title(5)])
        XCTAssertEqual(result.map(\.tmdbID), [3, 1, 4, 2, 5].map(Optional.some))
        XCTAssertEqual(ClipDiscoveryPolicy.blend(personalized: [], discovery: [title(3)]), [title(3)])
    }

    func testTrailersOnlyAvoidsScenesAndInterviewsWithStablePriority() throws {
        let json = """
        [
          {"key":"aaaaaaaaaaa","name":"Cast Interview","site":"YouTube","type":"Clip","official":true},
          {"key":"bbbbbbbbbbb","name":"Bridge Scene","site":"YouTube","type":"Clip","official":true},
          {"key":"ccccccccccc","name":"Trailer","site":"YouTube","type":"Trailer","official":false},
          {"key":"ddddddddddd","name":"Official Teaser","site":"YouTube","type":"Teaser","official":true},
          {"key":"eeeeeeeeeee","name":"Official Trailer","site":"YouTube","type":"Trailer","official":true},
          {"key":"bbbbbbbbbbb","name":"Duplicate","site":"YouTube","type":"Clip","official":true}
        ]
        """
        let videos = try JSONDecoder().decode([TMDBClient.Video].self, from: Data(json.utf8))
        XCTAssertEqual(ClipDiscoveryPolicy.bestVideos(videos, trailersOnly: false).map(\.key),
                       ["bbbbbbbbbbb", "eeeeeeeeeee", "ccccccccccc", "ddddddddddd"])
        XCTAssertEqual(ClipDiscoveryPolicy.bestVideos(videos, trailersOnly: true).map(\.key),
                       ["ddddddddddd", "eeeeeeeeeee", "ccccccccccc"])
    }
}
