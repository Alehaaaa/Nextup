import Foundation

/// Chooses a question, not a recommendation. It keeps one trait comparable and tests another
/// where possible. If there is no clean contrast, it explores a different known part of the library.
public enum TasteQuestionPicker {
    public struct Question: Equatable, Sendable {
        public let cards: [TasteCandidate]
        public let anchor: TasteFacet?
    }

    private static let context: Set<TasteFacet.Axis> = [.genre, .language, .era, .format]
    private static let clues: Set<TasteFacet.Axis> = [.theme, .blend, .pace, .language, .era]
    private static func ids(_ card: TasteCandidate, axes: Set<TasteFacet.Axis>) -> Set<String> {
        Set(card.facets.filter { axes.contains($0.axis) }.map(\.id))
    }

    public static func deal(_ options: [TasteCandidate], profile: TasteProfile,
                            after previous: TasteCandidate? = nil, response: TasteVote? = nil,
                            recent: [TasteCandidate] = []) -> Question? {
        let eligible = options.filter { !profile.hasSeen($0.id) && $0.id != previous?.id }
        guard !eligible.isEmpty else { return nil }
        let evidence = profile.signals
        let recentClues = Set(recent.suffix(3).flatMap { ids($0, axes: clues) })
        guard let previous, let response, response != .skip else {
            let scored = eligible.map { card in
                let features = ids(card, axes: clues)
                let novel = features.subtracting(recentClues).count
                let familiar = features.filter { evidence[$0] != nil }.count
                return (card, Double(min(5, novel)) + 0.3 * Double(familiar))
            }
            return scored.max { $0.1 < $1.1 }.map { Question(cards: [$0.0], anchor: nil) }
        }

        let reference = ids(previous, axes: clues)
        let referenceContext = ids(previous, axes: context)
        let positive = response == .like || response == .love || response == .pairWinner
        func score(_ card: TasteCandidate) -> Double {
            let features = ids(card, axes: clues)
            let shared = features.intersection(reference)
            let sameContext = ids(card, axes: context).intersection(referenceContext)
            let thematic = shared.filter { $0.hasPrefix("theme:") || $0.hasPrefix("blend:") }
            let changed = features.subtracting(reference)
            let uncertainty = changed.filter { evidence[$0]?.supportingTitles ?? 0 < 2 }.count
            let repeated = features.intersection(recentClues).subtracting(shared).count
            // Positive: carry a suspected reason across a change in setting/genre/era.
            // Negative: hold context steady but swap the likely reason it did not land.
            let signal = positive
                ? 4.0 * Double(min(2, thematic.count)) + Double(shared.count) - Double(max(0, sameContext.count - 1))
                : 2.4 * Double(sameContext.count) - 3.8 * Double(thematic.count) - 0.4 * Double(shared.count)
            return signal + 0.25 * Double(min(5, uncertainty)) - 0.3 * Double(repeated)
        }
        struct Ranked {
            let index: Int
            let card: TasteCandidate
            let value: Double
        }
        var sorted: [Ranked] = []
        for (index, card) in eligible.enumerated() {
            sorted.append(Ranked(index: index, card: card, value: score(card)))
        }
        sorted.sort { lhs, rhs in
            if lhs.value == rhs.value { return lhs.index < rhs.index }
            return lhs.value > rhs.value
        }
        guard let best = sorted.first else { return nil }
        let first = best.card
        let common = ids(first, axes: clues).intersection(reference)
        var anchor: TasteFacet?
        for facet in first.facets where common.contains(facet.id) {
            if facet.axis == .theme { anchor = facet; break }
            if facet.axis == .blend && anchor == nil { anchor = facet }
        }
        // A pair earns its place only if the titles share a genre but split on a specific clue.
        if positive, profile.scoredRounds >= 3, response != .pairWinner, let anchor {
            let genres = ids(first, axes: [.genre])
            for ranked in sorted.dropFirst() {
                let other = ranked.card
                guard other.item.kind == first.item.kind, best.value - ranked.value <= 9 else { continue }
                if !ids(other, axes: [.genre]).isDisjoint(with: genres),
                   !ids(other, axes: clues).contains(anchor.id) {
                    return Question(cards: [first, other], anchor: anchor)
                }
            }
        }
        return Question(cards: [first], anchor: anchor)
    }
}

/// Ranks supported deviations from familiar picks, not global popularity.
public enum TasteShelfPicker {
    public static let minimum = 4

    public static func picks(_ candidates: [TasteCandidate], profile: TasteProfile, pinned: [MediaItem] = [],
                             limit: Int = 12) -> [MediaItem] {
        let signals = profile.signals
        let scored = candidates.compactMap { card -> (TasteCandidate, TasteSignal, Double)? in
            guard card.item.kind == .movie, card.item.posterURL != nil, !profile.hasSeen(card.id) else { return nil }
            let know = card.facets.compactMap { signals[$0.id] }
            let supported = know.filter {
                [.theme, .blend, .pace].contains($0.facet.axis) && $0.supportingTitles >= 2 && $0.affinity >= 0.60
            }
            let specific = supported.max(by: { $0.affinity < $1.affinity })
            // Shows and films rarely share pacing or exact keywords. A genre can bridge
            // that gap only when another dimension agrees (not genre or format alone).
            let crossFormat = know.contains {
                $0.facet.axis != .genre && $0.facet.axis != .format &&
                    $0.supportingTitles >= 2 && $0.affinity >= 0.60
            } ? know.filter {
                $0.facet.axis == .genre && $0.supportingTitles >= 2 && $0.affinity >= 0.65
            }.max(by: { $0.affinity < $1.affinity }) : nil
            guard let strongest = specific ?? crossFormat else { return nil }
            let disagreement = know.filter { [.genre, .theme, .blend, .pace].contains($0.facet.axis) }
                .map { max(0, 0.5 - $0.affinity) }.max() ?? 0
            guard disagreement < 0.19 else { return nil }
            let score = strongest.affinity + 0.035 * Double(min(4, supported.count)) - 1.5 * disagreement - (specific == nil ? 0.08 : 0)
            return (card, strongest, score)
        }.sorted { $0.2 == $1.2 ? $0.0.id < $1.0.id : $0.2 > $1.2 }
        var result: [MediaItem] = []
        var themes: [String: Int] = [:]
        var eligible = scored
        // Preserve the order of up to half of the previously visible, still supported shelf.
        for item in pinned.prefix(max(0, limit / 2)) {
            if let i = eligible.firstIndex(where: { $0.0.item.isSameTitle(as: item) }) {
                let (card, why, _) = eligible.remove(at: i)
                guard !result.contains(where: { $0.isSameTitle(as: card.item) }) else { continue }
                result.append(card.item)
                themes[why.facet.id, default: 0] += 1
            }
        }
        let familyLimit = Set(scored.map { $0.1.facet.id }).count > 1 ? 3 : 5
        for (card, why, _) in eligible where result.count < limit {
            guard themes[why.facet.id, default: 0] < familyLimit,
                  !result.contains(where: { $0.isSameTitle(as: card.item) }) else { continue }
            result.append(card.item)
            themes[why.facet.id, default: 0] += 1
        }
        return result
    }
}
