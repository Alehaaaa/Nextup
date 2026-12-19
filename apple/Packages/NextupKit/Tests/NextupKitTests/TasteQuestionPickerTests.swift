import Foundation
import XCTest
@testable import NextupKit

final class TasteQuestionPickerTests: XCTestCase {
    let obsession = TasteFacet(.theme, "obsessive investigation")
    let puzzle = TasteFacet(.theme, "constructed puzzle")
    let crime = TasteFacet(.genre, "Crime")
    let drama = TasteFacet(.genre, "Drama")
    let patient = TasteFacet(.pace, "long films")

    func card(_ id: Int, _ facets: [TasteFacet], kind: MediaKind = .movie) -> TasteCandidate {
        TasteCandidate(item: MediaItem(kind: kind, tmdbID: id, title: "Film \(id)",
                                       posterURL: URL(string: "https://example.test/\(id).jpg")),
                       facets: facets)
    }

    func testOppositeAnswersDealDifferentNextCards() {
        let start = card(1, [crime, obsession])
        let reinforcement = card(2, [drama, obsession, patient])
        let contrast = card(3, [crime, puzzle])
        let choices = [contrast, reinforcement]
        var liked = TasteProfile()
        var disliked = TasteProfile()
        liked.record([(start, .love)])
        disliked.record([(start, .hate)])
        let yes = TasteQuestionPicker.deal(choices, profile: liked, after: start, response: .love)
        let no = TasteQuestionPicker.deal(choices, profile: disliked, after: start, response: .hate)
        XCTAssertEqual(yes?.cards.first, reinforcement)
        XCTAssertEqual(no?.cards.first, contrast)
        XCTAssertEqual(yes?.anchor, obsession)
        XCTAssertNil(no?.anchor)
    }

    func testSkipIsNeutralAndDoesNotRecycleSameCard() {
        var profile = TasteProfile()
        let start = card(1, [crime, obsession])
        let fresh = card(2, [drama, puzzle])
        profile.record([(start, .skip)])
        XCTAssertEqual(profile.scoredRounds, 0)
        XCTAssertTrue(profile.signals.isEmpty)
        XCTAssertEqual(TasteQuestionPicker.deal([start, fresh], profile: profile, after: start, response: .skip)?.cards,
                       [fresh])
    }

    func testCompellingContrastCanBeatFixedCadence() {
        var profile = TasteProfile()
        let seed = card(1, [crime, obsession])
        for item in [seed, card(2, [drama, obsession]), card(3, [crime, patient])] {
            profile.record([(item, .love)])
        }
        let matches = card(4, [crime, obsession, patient])
        let counterpoint = card(5, [crime, puzzle])
        let noContrast = card(6, [drama, obsession])
        let pair = TasteQuestionPicker.deal([matches, counterpoint], profile: profile, after: seed, response: .love)
        XCTAssertEqual(pair?.cards, [matches, counterpoint])
        XCTAssertEqual(TasteQuestionPicker.deal([noContrast], profile: profile, after: seed,
                                                response: .love)?.cards.count, 1)
    }

    func testShelfRequiresCorroborationAndKeepsStrongPreviousOrder() {
        let liked1 = card(1, [crime, obsession])
        let liked2 = card(2, [drama, obsession])
        let good = (3...8).map { card($0, [drama, obsession]) }
        let generic = card(9, [crime])
        let series = card(10, [obsession], kind: .series)
        var profile = TasteProfile()
        profile.record([(liked1, .love)])
        XCTAssertTrue(TasteShelfPicker.picks(good, profile: profile).isEmpty)
        profile.record([(liked2, .love)])
        let pins = [good[2].item, good[0].item]
        let picks = TasteShelfPicker.picks(good + [liked1, generic, series, good[0]], profile: profile, pinned: pins)
        XCTAssertEqual(Array(picks.prefix(2)), pins)
        XCTAssertGreaterThanOrEqual(picks.count, TasteShelfPicker.minimum)
        XCTAssertFalse(picks.contains(liked1.item))
        XCTAssertFalse(picks.contains(generic.item))
        XCTAssertFalse(picks.contains(series.item))
        XCTAssertEqual(Set(picks.map(\.id)).count, picks.count)
    }

    func testCorrectingARatingChangesEvidenceWithoutAnotherRound() {
        let film = card(1, [obsession])
        var profile = TasteProfile()
        profile.record([(film, .love)])
        XCTAssertTrue(profile.editRating(for: film.id, to: .hate))
        XCTAssertEqual(profile.rounds, 1)
        XCTAssertEqual(profile.signals[obsession.id]?.supportingTitles, 0)
        XCTAssertFalse(profile.positiveIDs.contains(film.id))
        XCTAssertTrue(profile.editRating(for: film.id, to: nil))
        XCTAssertFalse(profile.hasSeen(film.id))
        XCTAssertEqual(profile.scoredRounds, 0)
    }

    func testNewVotesReplaceOldRecommendations() {
        let library = (10...15).map { card($0, [obsession]) } + (20...25).map { card($0, [puzzle]) }
        var profile = TasteProfile()
        for id in 1...3 { profile.record([(card(id, [obsession]), .like)]) }
        let first = TasteShelfPicker.picks(library, profile: profile)
        XCTAssertGreaterThanOrEqual(first.count, TasteShelfPicker.minimum)
        for id in 4...6 { profile.record([(card(id, [obsession]), .hate)]) }
        for id in 7...9 { profile.record([(card(id, [puzzle]), .love)]) }
        let updated = TasteShelfPicker.picks(library, profile: profile)
        XCTAssertGreaterThanOrEqual(updated.count, TasteShelfPicker.minimum)
        XCTAssertTrue(Set(first.map(\.id)).isDisjoint(with: updated.map(\.id)))
    }

    func testSeriesTasteCanRecommendFilmsButNotFromGenreAlone() {
        let era = TasteFacet(.era, "2000s")
        var profile = TasteProfile()
        for id in 1...3 { profile.record([(card(id, [crime, era], kind: .series), .like)]) }
        let fitting = (10...15).map { card($0, [crime, era]) }
        let generic = card(30, [crime])
        let picks = TasteShelfPicker.picks(fitting + [generic], profile: profile)
        XCTAssertGreaterThanOrEqual(picks.count, TasteShelfPicker.minimum)
        XCTAssertFalse(picks.contains(generic.item))
    }

    func testShelfLearnsBeyondSingleFavourite() {
        var profile = TasteProfile()
        for item in [card(1, [obsession]), card(2, [obsession]), card(3, [puzzle]), card(4, [puzzle])] {
            profile.record([(item, .love)])
        }
        let a = (10...18).map { card($0, [obsession]) }
        let b = (20...28).map { card($0, [puzzle]) }
        let shelf = TasteShelfPicker.picks(a + b, profile: profile)
        XCTAssertEqual(shelf.filter { $0.tmdbID ?? 0 < 20 }.count, 3)
        XCTAssertEqual(shelf.filter { $0.tmdbID ?? 0 >= 20 }.count, 3)
    }
}
