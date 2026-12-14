import Foundation
import XCTest
@testable import NextupKit

final class SourceHandoffTests: XCTestCase {
    private func stream(_ json: String) throws -> StremioStream {
        try JSONDecoder().decode(StremioStream.self, from: Data(json.utf8))
    }

    func testExternalHandoffRequiresUncredentialedDirectHTTPS() throws {
        let direct = try stream(#"{"url":"https://videos.example.org/episode.mp4"}"#)
        XCTAssertEqual(direct.externalPlaybackURL?.absoluteString, "https://videos.example.org/episode.mp4")
        let blocked = [
            #"{"infoHash":"torrents-are-not-unlocked"}"#,
            #"{"url":"http://videos.example.org/episode.mp4"}"#,
            #"{"url":"https://alice:secret@videos.example.org/episode.mp4"}"#,
            #"{"url":"https://videos.example.org/episode.mp4?signature=secret"}"#,
            #"{"url":"https://videos.example.org/episode.mp4#token"}"#,
            #"{"url":"https://videos.example.org/token/secret/episode.mp4"}"#,
            #"{"url":"https://videos.example.org/episode.mp4","behaviorHints":{"notWebReady":true}}"#,
            #"{"url":"https://videos.example.org/episode.mp4","behaviorHints":{"proxyHeaders":{"request":{"Authorization":"private"}}}}"#,
            #"{"url":"https://videos.example.org/episode.mp4","proxyHeaders":{"request":{"Cookie":"private"}}}"#,
            #"{"url":"https://videos.example.org/episode.mp4","ytId":"another-source"}"#,
            #"{"url":"https://videos.example.org/episode.mp4","externalUrl":"https://videos.example.org/player"}"#,
        ]
        for json in blocked { XCTAssertNil(try stream(json).externalPlaybackURL, json) }
    }

    func testPortugueseTrackHintsDistinguishDubSubtitlesAndUnknown() throws {
        let dub = try stream(#"{"name":"Release","description":"DUBLADO • PT-BR 🇧🇷"}"#).traits
        XCTAssertTrue(dub.hasPortugueseAudio)
        XCTAssertFalse(dub.hasPortugueseSubtitles)
        XCTAssertFalse(dub.languages.contains("🇧🇷"))

        let sub = try stream(#"{"title":"EN Dual Audio + LEGENDADO PT-BR"}"#).traits
        XCTAssertFalse(sub.hasPortugueseAudio)
        XCTAssertTrue(sub.hasPortugueseSubtitles)
        XCTAssertTrue(sub.languages.contains("Dual Audio"))

        let mixed = try stream(#"{"title":"Áudio português • Legendas PT-PT"}"#).traits
        XCTAssertTrue(mixed.hasPortugueseAudio)
        XCTAssertTrue(mixed.hasPortugueseSubtitles)

        let unknown = try stream(#"{"name":"🇧🇷 1080p"}"#).traits
        XCTAssertFalse(unknown.hasPortugueseAudio)
        XCTAssertFalse(unknown.hasPortugueseSubtitles)
        XCTAssertTrue(unknown.languages.contains("🇧🇷"))
    }
}
