import SwiftUI

/// Artwork that has not arrived yet, or is not available. No animation, I/O or fake buttons.
struct ArtworkPlaceholder: View {
    var symbol: String? = nil

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let symbol {
                    Image(systemName: symbol).foregroundStyle(.secondary)
                }
            }
            .accessibilityHidden(true)
    }
}

/// Use the same dimensions as the cards a row or grid will actually show.
struct LoadingCard: View {
    var width: CGFloat
    var aspect = Theme.posterAspect
    var title = true
    var caption = true
    var descriptionLines = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ArtworkPlaceholder()
                .frame(width: width, height: width / aspect)
                .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
            if title {
                Text("Title loading").font(.subheadline).lineLimit(1)
                if caption {
                    Text("Details").font(.caption2).lineLimit(1)
                }
                if descriptionLines > 0 {
                    Text("Description loading")
                        .font(.subheadline)
                        .lineLimit(descriptionLines, reservesSpace: true)
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .redacted(reason: .placeholder)
        .accessibilityHidden(true)
    }
}

struct LoadingPosterGrid: View {
    var count = 8
    var columns: [GridItem]? = nil
    var posterWidth: CGFloat? = nil

    var body: some View {
        LazyVGrid(columns: columns ?? Theme.posterGrid, alignment: .leading, spacing: 22) {
            ForEach(0..<count, id: \.self) { _ in LoadingCard(width: posterWidth ?? Theme.railPosterWidth) }
        }
        .accessibilityHidden(true)
    }
}

struct LoadingCardRail: View {
    var title: String? = nil
    var width: CGFloat
    var aspect = Theme.posterAspect
    var showsTitle = true
    var descriptionLines = 0
    var spacing: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title).font(.title3.weight(.bold)).padding(.horizontal, Theme.gutter)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(0..<5, id: \.self) { _ in
                        LoadingCard(width: width, aspect: aspect, title: showsTitle,
                                    descriptionLines: descriptionLines)
                    }
                }
                .padding(.horizontal, Theme.gutter)
            }
            .scrollDisabled(true)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Static redacted text using the same layout and fonts as the loaded view.
struct LoadingText: View {
    var sample: String
    var font: Font
    var lines = 1
    var centered = false

    var body: some View {
        Text(verbatim: sample)
            .font(font)
            .lineLimit(lines, reservesSpace: true)
            .multilineTextAlignment(centered ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .redacted(reason: .placeholder)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    static let paragraph = "Loading the description and details for this page. Loading the description and details for this page. Loading the description and details for this page. Loading the description and details for this page."
}

extension View {
    @ViewBuilder
    func stableCollapsedLines(_ count: Int, expanded: Bool) -> some View {
        if expanded { self.lineLimit(nil) }
        else { self.lineLimit(count, reservesSpace: true) }
    }
}
