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

    func testExplicitTrackHintsDistinguishLanguagesAndDeduplicate() throws {
        let tracks = try stream(#"{"title":"Audio: English / Español, ENG • Subtitles: 日本語, Català • English Audio"}"#).traits
        XCTAssertEqual(tracks.audioLanguages, ["en", "es"])
        XCTAssertEqual(tracks.subtitleLanguages, ["ja", "ca"])

        let suffixes = try stream(#"{"title":"French Audio German Subs Korean Audio"}"#).traits
        XCTAssertEqual(suffixes.audioLanguages, ["fr", "ko"])
        XCTAssertEqual(suffixes.subtitleLanguages, ["de"])

        let localized = try stream(#"{"title":"Áudio português • Legendas PT-PT • Audio: Hindi • Sous-titres: français"}"#).traits
        XCTAssertEqual(localized.audioLanguages, ["pt", "hi"])
        XCTAssertEqual(localized.subtitleLanguages, ["pt-PT", "fr"])

        let regional = try stream(#"{"title":"Audio: es-MX, English • 字幕：日本語 + ar"}"#).traits
        XCTAssertEqual(regional.audioLanguages, ["es-MX", "en"])
        XCTAssertEqual(regional.subtitleLanguages, ["ja", "ar"])

        let unknown = try stream(#"{"title":"🇧🇷 🇫🇷 English 1080p Multi Dual Audio"}"#).traits
        XCTAssertTrue(unknown.audioLanguages.isEmpty)
        XCTAssertTrue(unknown.subtitleLanguages.isEmpty)
        XCTAssertTrue(unknown.languages.contains("🇧🇷"))
        XCTAssertTrue(unknown.languages.contains("🇫🇷"))
        XCTAssertTrue(unknown.languages.contains("Dual Audio"))
    }

    func testPortugueseShorthandRemainsSupported() throws {
        let dub = try stream(#"{"name":"Release","description":"DUBLADO • PT-BR 🇧🇷"}"#).traits
        XCTAssertEqual(dub.audioLanguages, ["pt"])
        XCTAssertTrue(dub.subtitleLanguages.isEmpty)
        XCTAssertFalse(dub.languages.contains("🇧🇷"))

        let sub = try stream(#"{"title":"EN Dual Audio + LEGENDADO PT-BR"}"#).traits
        XCTAssertTrue(sub.audioLanguages.isEmpty)
        XCTAssertEqual(sub.subtitleLanguages, ["pt-BR"])
        XCTAssertTrue(sub.languages.contains("Dual Audio"))
    }
}
