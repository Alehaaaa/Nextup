import Foundation

/// Human-readable, catalog-backed signals, never inferred demographic traits.
public struct TasteFacet: Codable, Hashable, Sendable {
    public enum Axis: String, Codable, Hashable, Sendable {
        case format, genre, blend, theme, era, language, pace
    }
    public let axis: Axis
    public let label: String
    public var id: String { axis.rawValue + ":" + label.lowercased() }

    public init(_ axis: Axis, _ label: String) {
        self.axis = axis
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct TasteCandidate: Identifiable, Equatable, Sendable {
    public let item: MediaItem
    public let facets: [TasteFacet]
    public var id: String { item.id }

    public init(item: MediaItem, facets: [TasteFacet]) {
        self.item = item
        var seen = Set<String>()
        self.facets = facets.filter { !$0.label.isEmpty && seen.insert($0.id).inserted }
    }
}

public enum TasteVote: String, Codable, Sendable {
    case like, pass, love, hate, skip, pairWinner, pairOther

    var evidence: (likes: Double, passes: Double) {
        switch self {
        case .like: (1, 0)
        case .pass: (0, 0.8)
        case .love: (1.8, 0)
        case .hate: (0, 1.65)
        case .skip: (0, 0)
        case .pairWinner: (0.85, 0)
        case .pairOther: (0, 0.30) // Losing a comparison doesn't mean disliking a title.
        }
    }
}

public struct TasteSignal: Sendable {
    public let facet: TasteFacet
    public var likes = 0.0
    public var passes = 0.0
    public var supportingTitles = 0
    /// Beta(2, 2) prior. A single swipe can't imply a strong preference.
    public var affinity: Double { (2 + likes) / (4 + likes + passes) }
}

public struct TasteProfile: Codable, Sendable {
    private struct Answer: Codable, Sendable {
        let id: String
        let facets: [TasteFacet]
        let vote: TasteVote
    }
    private var answers: [Answer] = []
    private var recent: [String] = []
    public private(set) var rounds = 0
    public private(set) var scoredRounds = 0

    public init() {}

    public mutating func record(_ choices: [(TasteCandidate, TasteVote)]) {
        guard !choices.isEmpty else { return }
        rounds += 1
        if choices.contains(where: { $0.1 != .skip }) { scoredRounds += 1 }
        let sharedInPair: Set<String>
        if let winner = choices.first(where: { $0.1 == .pairWinner }),
           let other = choices.first(where: { $0.1 == .pairOther }) {
            sharedInPair = Set(winner.0.facets.map(\.id)).intersection(other.0.facets.map(\.id))
        } else {
            sharedInPair = []
        }
        for (candidate, vote) in choices {
            recent.removeAll { $0 == candidate.id }
            recent.append(candidate.id)
            guard vote != .skip else { continue }
            answers.removeAll { $0.id == candidate.id }
            answers.append(Answer(id: candidate.id, facets: candidate.facets.filter { !sharedInPair.contains($0.id) }, vote: vote))
        }
        if answers.count > 420 { answers.removeFirst(answers.count - 420) }
        if recent.count > 700 { recent.removeFirst(recent.count - 700) }
    }

    public func hasSeen(_ id: String) -> Bool { recent.contains(id) }

    public var signals: [String: TasteSignal] {
        var result: [String: TasteSignal] = [:]
        for vote in answers {
            let evidence = vote.vote.evidence
            for facet in vote.facets {
                var score = result[facet.id] ?? TasteSignal(facet: facet)
                score.likes += evidence.likes
                score.passes += evidence.passes
                if evidence.likes > 0 { score.supportingTitles += 1 }
                result[facet.id] = score
            }
        }
        return result
    }

    /// Changes direct reactions without re-dealing the card or inflating the round counter.
    public mutating func editRating(for id: String, to vote: TasteVote?) -> Bool {
        guard let index = answers.firstIndex(where: { $0.id == id }),
              ![.pairWinner, .pairOther].contains(answers[index].vote) else { return false }
        let answer = answers.remove(at: index)
        if let vote, [.like, .love, .pass, .hate].contains(vote) {
            answers.insert(Answer(id: id, facets: answer.facets, vote: vote), at: index)
        } else {
            scoredRounds = max(0, scoredRounds - 1)
            recent.removeAll { $0 == id }
        }
        return true
    }

    public var ratingHistory: [(id: String, vote: TasteVote)] {
        answers.reversed().map { (id: $0.id, vote: $0.vote) }
    }

    public var positiveIDs: Set<String> {
        Set(answers.filter { $0.vote.evidence.likes > 0 }.map { $0.id })
    }
}
