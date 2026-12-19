import SwiftUI

extension View {
    /// The TV app's white Play capsule, on the system's prominent Liquid Glass.
    func heroPlayStyle() -> some View {
        self
            .buttonStyle(.glassProminent)
            .tint(.white)
            .foregroundStyle(.black)
            .buttonBorderShape(.capsule)
    }

    /// A plain, untinted Liquid Glass circle for an icon button beside Play.
    func heroCircleStyle() -> some View {
        self
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
    }
}

extension View {
    /// Keep a state swap perceptible but quicker than the default native symbol replacement.
    func quickIconSwap() -> some View { modifier(QuickIconSwap()) }
}

private struct QuickIconSwap: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.contentTransition(reduceMotion ? .identity : .symbolEffect(.replace, options: .speed(1.7)))
    }
}

/// The icon inside a round hero button, sized so every circle matches.
struct HeroIcon: View {
    let systemName: String
    var body: some View {
        Image(systemName: systemName)
            .quickIconSwap()
            .heroFont(.headline)
            .heroFrame(width: 40, height: 40)
            .contentShape(.circle)
    }
}

/// How much a title card (logo, facts, synopsis, buttons) grows with the window: its designed size
/// up to about a 1280 × 800 window, then in step with the window up to 1.7×, so it keeps the same
/// share of the art on a large display.
enum HeroScale {
    static func factor(for size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        return min(max(min(size.width / 1280, size.height / 800), 1), 1.7)
    }
}

extension EnvironmentValues {
    /// The size of the title card this view is part of. Everything in the card is laid out at this
    /// size (fonts, icons, frames, spacing) rather than drawn small and stretched, so text stays sharp.
    @Entry var heroScale: CGFloat = 1
}

extension View {
    func heroScaled(_ factor: CGFloat) -> some View { environment(\.heroScale, factor) }

    /// A system text style at the title card's size.
    func heroFont(_ style: Font.TextStyle, _ weight: Font.Weight? = nil) -> some View {
        modifier(HeroFont(style: style, weight: weight))
    }

    /// A frame in the card's designed points.
    func heroFrame(width: CGFloat? = nil, height: CGFloat? = nil) -> some View {
        modifier(HeroFrame(width: width, height: height))
    }

    func heroFrame(maxWidth: CGFloat, maxHeight: CGFloat? = nil, alignment: Alignment) -> some View {
        modifier(HeroMaxFrame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: alignment))
    }

    /// The label of a large Play capsule. The button's own margins don't grow, so the label makes up for them.
    func heroPlayLabel() -> some View { modifier(HeroPlayLabel()) }
}

private struct HeroFont: ViewModifier {
    @Environment(\.heroScale) private var scale
    let style: Font.TextStyle
    let weight: Font.Weight?

    func body(content: Content) -> some View { content.font(font) }

    private var font: Font {
        // At the designed size this is the text style itself, so it keeps following Dynamic Type.
        guard scale != 1 else { return weight.map { .system(style, weight: $0) } ?? .system(style) }
        return .system(size: pointSize * scale, weight: weight ?? (style == .headline ? Self.headlineWeight : .regular))
    }

    #if os(macOS)
    private static let headlineWeight = Font.Weight.bold
    private var pointSize: CGFloat {
        let native: NSFont.TextStyle
        switch style {
        case .largeTitle: native = .largeTitle
        case .title: native = .title1
        case .title2: native = .title2
        case .title3: native = .title3
        case .headline: native = .headline
        case .subheadline: native = .subheadline
        case .callout: native = .callout
        case .footnote: native = .footnote
        case .caption: native = .caption1
        case .caption2: native = .caption2
        default: native = .body
        }
        return NSFont.preferredFont(forTextStyle: native).pointSize
    }
    #else
    private static let headlineWeight = Font.Weight.semibold
    private var pointSize: CGFloat {
        let native: UIFont.TextStyle
        switch style {
        case .largeTitle: native = .largeTitle
        case .title: native = .title1
        case .title2: native = .title2
        case .title3: native = .title3
        case .headline: native = .headline
        case .subheadline: native = .subheadline
        case .callout: native = .callout
        case .footnote: native = .footnote
        case .caption: native = .caption1
        case .caption2: native = .caption2
        default: native = .body
        }
        return UIFont.preferredFont(forTextStyle: native).pointSize
    }
    #endif
}

private struct HeroFrame: ViewModifier {
    @Environment(\.heroScale) private var scale
    let width: CGFloat?
    let height: CGFloat?
    func body(content: Content) -> some View { content.frame(width: width.map { $0 * scale }, height: height.map { $0 * scale }) }
}

private struct HeroMaxFrame: ViewModifier {
    @Environment(\.heroScale) private var scale
    let maxWidth: CGFloat
    let maxHeight: CGFloat?
    let alignment: Alignment
    func body(content: Content) -> some View {
        content.frame(maxWidth: maxWidth * scale, maxHeight: maxHeight.map { $0 * scale }, alignment: alignment)
    }
}

private struct HeroPlayLabel: ViewModifier {
    @Environment(\.heroScale) private var scale
    func body(content: Content) -> some View {
        content.frame(minWidth: 110 * scale + (scale - 1) * 32, minHeight: 26 * scale + (scale - 1) * 14)
    }
}

/// The outlined age rating beside a title's facts.
struct CertificationBadge: View {
    @Environment(\.heroScale) private var scale
    let text: String

    var body: some View {
        Text(text)
            .heroFont(.caption2, .semibold)
            .padding(.horizontal, 4 * scale)
            .padding(.vertical, scale)
            .overlay(RoundedRectangle(cornerRadius: 3 * scale).strokeBorder(.secondary, lineWidth: 1))
    }
}


/// The same scrim on Home and Details keeps bright artwork from washing out navigation or text.
struct HeroArtworkContrast: View {
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(stops: [
                .init(color: .black.opacity(0.62), location: 0),
                .init(color: .black.opacity(0.26), location: 0.48),
                .init(color: .clear, location: 0.76)
            ], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.3),
                .init(color: Theme.background.opacity(0.5), location: 0.62),
                .init(color: Theme.background.opacity(0.88), location: 0.85),
                .init(color: Theme.background, location: 1)
            ], startPoint: .top, endPoint: .bottom)
            #if os(macOS)
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.18), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 106)
            #endif
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
