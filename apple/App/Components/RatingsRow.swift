import SwiftUI
import NextupKit

/// The exact ratings content drawn on Home, carried across with its measured frame.
enum HeroRatingsPresentation {
    case none, placeholder, scores([Rating])

    var hasContent: Bool {
        if case .none = self { return false }
        return true
    }
}

extension RatingPreferences {
    var expectsExternalRatings: Bool {
        RatingSource.allCases.contains { $0 != .tmdb && !hidden.contains($0) }
    }
}

struct HeroRatingsLine: View {
    let presentation: HeroRatingsPresentation
    @Environment(\.heroScale) private var scale

    var body: some View {
        switch presentation {
        case .none:
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
        case .placeholder:
            HStack(spacing: 12 * scale) {
                ForEach(0..<3) { _ in
                    Capsule().fill(.primary.opacity(0.14)).frame(width: 44 * scale, height: 12 * scale)
                }
            }
            .frame(height: 18 * scale)
            .accessibilityHidden(true)
        case .scores(let ratings):
            RatingsRow(ratings: ratings)
        }
    }
}

/// The title's scores in the user's order, each after its service's own icon (IMDb, the
/// Tomatometer's tomato or splat, the Popcornmeter's bucket, Metacritic in its score colour, ...),
/// all drawn the same size.
struct RatingsRow: View {
    let ratings: [Rating]
    @Environment(\.heroScale) private var scale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            chips
            ScrollView(.horizontal, showsIndicators: false) { chips }
        }
    }

    private var chips: some View {
        HStack(spacing: 16 * scale) {
            ForEach(ratings) { rating in
                HStack(spacing: 6 * scale) {
                    RatingIcon(rating: rating, size: 18 * scale)
                    Text(rating.display).monospacedDigit().heroFont(.subheadline, .bold)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(rating.source.title): \(rating.display)")
            }
        }
        .fixedSize()
    }
}

/// A rating service's icon at a fixed size. Rotten Tomatoes' icons follow its rules: the fresh
/// tomato or full popcorn at 60% and up, the splat or tipped bucket below, and the Certified Fresh
/// and Verified Hot badges (a little larger, as they carry text) only when Rotten Tomatoes has
/// designated the title. Metacritic follows its own colours: green 61 and up, yellow 40 to 60, red below.
struct RatingIcon: View {
    let source: RatingSource
    var score: Double = 100
    var certified = false
    var size: CGFloat = 18

    init(rating: Rating, size: CGFloat = 18) {
        source = rating.source
        score = rating.score
        certified = rating.certified
        self.size = size
    }

    init(source: RatingSource, size: CGFloat = 18) {
        self.source = source
        self.size = size
    }

    var body: some View {
        let badge = certified && (source == .rottenTomatoes || source == .rottenTomatoesAudience)
        Image(Self.asset(source, score: score, certified: certified))
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: badge ? size * 1.4 : size, height: badge ? size * 1.4 : size)
            .padding(.vertical, badge ? -size * 0.2 : 0)
            .accessibilityHidden(true)
    }

    static func asset(_ source: RatingSource, score: Double, certified: Bool) -> String {
        let fresh = score >= 60
        switch source {
        case .imdb: return "rating-imdb"
        case .rottenTomatoes:
            return certified ? "rating-rt-certified-fresh" : fresh ? "rating-rt-fresh" : "rating-rt-rotten"
        case .rottenTomatoesAudience:
            return certified ? "rating-rt-verified-hot" : fresh ? "rating-rt-hot" : "rating-rt-stale"
        case .metacritic, .metacriticUser:
            return score >= 61 ? "rating-metacritic-good" : score >= 40 ? "rating-metacritic-mixed" : "rating-metacritic-poor"
        case .letterboxd: return "rating-letterboxd"
        case .trakt: return "rating-trakt"
        case .tmdb: return "rating-tmdb"
        }
    }
}
