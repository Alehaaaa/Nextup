import Foundation

/// A read-only profile: explicit reactions dominate, favorites are a weaker positive clue,
/// and watched history indicates exposure, not a positive review.
public struct MovieDNA: Sendable {
    public struct Trait: Identifiable, Sendable {
        public let facet: TasteFacet
        public let score: Double
        public let support: Int
        public var id: String { facet.id }
    }
    public let traits: [Trait]
    public let ratedTitles: Int
    public let favoriteTitles: Int
    public let watchedSample: Int
    private let negativeSignals: [String: Double]
    public var evidenceCount: Int { ratedTitles + favoriteTitles + watchedSample }
    public var confidence: String {
        ratedTitles >= 15 ? "Established" : ratedTitles >= 5 ? "Developing" : "Early signals"
    }

    public init(profile: TasteProfile, favorites: [TasteCandidate], watched: [TasteCandidate]) {
        let answers = Set(profile.ratingHistory.map(\.id))
        var weights: [String: (TasteFacet, Double, Double, Int)] = [:]
        for (id, signal) in profile.signals {
            weights[id] = (signal.facet, signal.likes, signal.passes, signal.supportingTitles)
        }
        let explicit = answers
        var accepted: [MediaItem] = []
        func add(_ candidates: [TasteCandidate], weight: Double) -> Int {
            var count = 0
            for candidate in candidates {
                guard explicit.isDisjoint(with: candidate.item.playbackKeys(season: nil, episode: nil)),
                      !accepted.contains(where: { $0.isSameTitle(as: candidate.item) }) else { continue }
                accepted.append(candidate.item)
                count += 1
                for facet in candidate.facets {
                    if facet.axis == .format { continue }
                    var entry = weights[facet.id] ?? (facet, 0, 0, 0)
                    entry.1 += weight
                    entry.3 += 1
                    weights[facet.id] = entry
                }
            }
            return count
        }
        ratedTitles = answers.count
        favoriteTitles = add(favorites, weight: 0.65)
        watchedSample = add(watched, weight: 0.12)
        negativeSignals = weights.compactMapValues { entry in
            let (facet, positive, negative, _) = entry
            guard facet.axis != .format, negative > positive else { return nil }
            return 0.5 - (2 + positive) / (4 + positive + negative)
        }
        traits = weights.values.compactMap { facet, positive, negative, count in
            guard facet.axis != .format, count >= 2, positive > negative,
                  positive >= 0.6 else { return nil }
            return Trait(facet: facet, score: (2 + positive) / (4 + positive + negative), support: count)
        }.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.support != b.support { return a.support > b.support }
            return a.id < b.id
        }
    }

    public func affinity(for candidate: TasteCandidate) -> Double {
        let matching = Set(candidate.facets.map(\.id))
        let found = traits.filter { matching.contains($0.id) }
        let positive = found.isEmpty ? 0 : found.reduce(0) { $0 + ($1.score - 0.5) } / Double(found.count)
        let penalties = matching.compactMap { negativeSignals[$0] }
        let negative = penalties.isEmpty ? 0 : penalties.reduce(0, +) / Double(penalties.count)
        return positive - negative
    }
}

/// Color comparison uses perceptual Oklab rather than channel-wise RGB distance.
public struct OrbitColor: Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = min(1, max(0, red)); self.green = min(1, max(0, green)); self.blue = min(1, max(0, blue))
    }
    private var lab: (Double, Double, Double) {
        func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        let r = linear(red), g = linear(green), b = linear(blue)
        let l = cbrt(0.4122214708*r + 0.5363325363*g + 0.0514459929*b)
        let m = cbrt(0.2119034982*r + 0.6806995451*g + 0.1073969566*b)
        let s = cbrt(0.0883024619*r + 0.2817188376*g + 0.6299787005*b)
        return (0.2104542553*l + 0.7936177850*m - 0.0040720468*s,
                1.9779984951*l - 2.4285922050*m + 0.4505937099*s,
                0.0259040371*l + 0.7827717662*m - 0.8086757660*s)
    }
    public func distance(to other: OrbitColor) -> Double {
        let a = lab, b = other.lab
        return sqrt(pow(a.0-b.0, 2) + pow(a.1-b.1, 2) + pow(a.2-b.2, 2))
    }
    /// Weighted artwork coverage, not a guarantee about the movie's cinematography.
    public static func match(_ pixels: [OrbitColor], target: OrbitColor) -> Double {
        guard !pixels.isEmpty else { return 0 }
        return pixels.reduce(0) { $0 + exp(-pow($1.distance(to: target) / 0.16, 2)) } / Double(pixels.count)
    }
}
