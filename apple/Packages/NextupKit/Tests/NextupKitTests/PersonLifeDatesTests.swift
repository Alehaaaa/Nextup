import Foundation
import XCTest
@testable import NextupKit

final class PersonLifeDatesTests: XCTestCase {
    func testAgeBeforeAndOnBirthdayAndAtDeath() throws {
        let born = try XCTUnwrap(PersonLifeDates.parse("1951-07-21"))
        let before = try XCTUnwrap(PersonLifeDates.parse("2014-07-20"))
        let birthday = try XCTUnwrap(PersonLifeDates.parse("2014-07-21"))
        let death = try XCTUnwrap(PersonLifeDates.parse("2014-08-11"))
        XCTAssertEqual(PersonLifeDates.age(born: born, died: nil, now: before), 62)
        XCTAssertEqual(PersonLifeDates.age(born: born, died: nil, now: birthday), 63)
        XCTAssertEqual(PersonLifeDates.age(born: born, died: death, now: Date()), 63)
        XCTAssertNil(PersonLifeDates.age(born: nil, died: death))
        XCTAssertNil(PersonLifeDates.age(born: born, died: death, now: before))
        XCTAssertNil(PersonLifeDates.parse("1960-02-31"))
    }

    func testReferenceLinksOnlyFromValidMetadata() {
        let refs = PersonReference.make(tmdbID: 1, homepage: "https://example.com/", imdb: "nm12345",
            instagram: "../bad", x: "example", facebook: nil, wikidata: "Q42")
        XCTAssertEqual(refs.map(\.kind), [.website, .imdb, .x, .wikidata, .tmdb])
        XCTAssertEqual(refs.first(where: { $0.kind == .imdb })?.url.absoluteString, "https://www.imdb.com/name/nm12345")
        XCTAssertEqual(PersonReference.make(tmdbID: 1, homepage: "javascript:alert(1)", imdb: "nm123/path").map(\.kind), [.tmdb])
    }
}
