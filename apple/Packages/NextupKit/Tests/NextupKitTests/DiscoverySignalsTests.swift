import Foundation
import XCTest
@testable import NextupKit

final class DiscoverySignalsTests: XCTestCase {
    private let drama = TasteFacet(.genre, "Drama")
    private let comedy = TasteFacet(.genre, "Comedy")
    private func title(_ id: Int, _ facets: [TasteFacet], imdb: String? = nil) -> TasteCandidate {
        TasteCandidate(item: MediaItem(kind: .movie, tmdbID: id, imdbID: imdb, title: "Movie \(id)", year: 2000), facets: facets)
    }

    func testExplicitRatingsDominateAndPassiveDuplicatesDoNotInflate() {
        var profile = TasteProfile()
        let loved = title(1, [drama])
        let liked = title(2, [drama])
        let hated = title(3, [comedy])
        profile.record([(loved, .love)])
        profile.record([(liked, .like)])
        profile.record([(hated, .hate)])
        let extra = title(4, [drama])
        let dna = MovieDNA(profile: profile, favorites: [loved, hated, extra, extra], watched: [extra, dislikedAlias(hated), title(5, [comedy])])
        XCTAssertEqual(dna.ratedTitles, 3)
        XCTAssertEqual(dna.favoriteTitles, 1)
        XCTAssertEqual(dna.watchedSample, 1)
        XCTAssertEqual(dna.traits.first?.facet, drama)
        XCTAssertFalse(dna.traits.contains { $0.facet == comedy })
        XCTAssertGreaterThan(dna.affinity(for: liked), dna.affinity(for: hated))
        XCTAssertEqual(dna.confidence, "Early signals")
    }
    private func dislikedAlias(_ card: TasteCandidate) -> TasteCandidate {
        title(card.item.tmdbID!, card.facets, imdb: "tt1234567")
    }
    func testSkippedTitlesAndSingleFacetDoNotCreateStrongProfile() {
        var profile = TasteProfile()
        profile.record([(title(1, [drama]), .skip)])
        let dna = MovieDNA(profile: profile, favorites: [title(2, [drama])], watched: [])
        XCTAssertEqual(dna.ratedTitles, 0)
        XCTAssertTrue(dna.traits.isEmpty)
    }
    func testUniverseProgressExcludesUnreleasedAndUnannouncedFilms() {
        let now = Date(timeIntervalSince1970: 1_000)
        let past = title(1, [drama]).item
        let upcoming = title(2, [drama]).item
        let tba = title(3, [drama]).item
        let collection = CollectionDetail(ref: TMDBRef(id: 1, name: "Collection"), overview: "",
                                          parts: [past, upcoming, tba],
                                          releaseDates: [1: Date(timeIntervalSince1970: 999), 2: Date(timeIntervalSince1970: 1001)])
        XCTAssertEqual(collection.releasedParts(asOf: now), [past])
    }
    func testOrbitScoreUsesColorCoverage() {
        let red = OrbitColor(1, 0, 0), blue = OrbitColor(0, 0, 1)
        XCTAssertEqual(red.distance(to: red), 0, accuracy: 1e-10)
        XCTAssertGreaterThan(red.distance(to: blue), 0.3)
        XCTAssertGreaterThan(OrbitColor.match([red, red, blue], target: red),
                             OrbitColor.match([blue, blue, red], target: red))
        XCTAssertEqual(OrbitColor.match([], target: red), 0)
    }
}
