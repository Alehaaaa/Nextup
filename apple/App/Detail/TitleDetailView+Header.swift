import SwiftUI
import NextupKit

extension TitleDetailView {
    /// How far the artwork carries on behind the first section before it fades out.
    var headerOverlap: CGFloat { isCompact && !arriving ? 140 : HeroPage.overlap }

    /// Most of the window, so the art leads and only the top of the next section peeks in.
    var headerHeight: CGFloat {
        let fallback: CGFloat = isCompact ? 560 : 600
        guard viewportHeight > 0 else { return fallback }
        if arriving { return HeroPage.height(forViewport: headerViewport.height) }
        return max(isCompact ? 480 : 460, (viewportHeight * (isCompact ? 0.72 : 0.8)).rounded())
    }

    /// The TV app's product page: full-bleed art, and in the lower left the title card with its
    /// facts, synopsis and buttons. The art runs on under the next section, which draws on top.
    /// On the iPhone the title card is centred under the art, as in the TV app there and in the
    /// Home spotlight it arrives from; wider windows keep it in the lower left.
    var centersHeader: Bool {
        #if os(iOS)
        isCompact && detailVerticalSize != .compact
        #else
        isCompact
        #endif
    }

    var header: some View {
        let viewport = headerViewport
        let scale = HeroScale.factor(for: CGSize(width: viewport.width, height: arriving ? headerHeight / 0.8 : viewport.height))
        #if os(iOS)
        let leading = detailVerticalSize == .compact ? CGFloat(72) : Theme.gutter + (centersHeader ? 0 : 12)
        #else
        let leading = Theme.gutter + (isCompact ? 0 : 12)
        #endif
        let centered = centersHeader
        return ZStack(alignment: .bottomLeading) {
            HeroArt(url: item.backdropURL ?? item.posterURL)
                .frame(maxWidth: .infinity)
                .frame(height: headerHeight + headerOverlap)
                .clipped()
                .backgroundExtensionEffect()
            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .leading, endPoint: .center)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.3),
                .init(color: Theme.background.opacity(0.5), location: 0.62),
                .init(color: Theme.background.opacity(0.88), location: 0.85),
                .init(color: Theme.background, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            VStack(alignment: centered ? .center : .leading, spacing: 10 * scale) {
                HeroLogo(url: detail?.logoURL, title: item.title, centered: centered)
                // One over the other, so the line changes in place.
                ZStack(alignment: centered ? .center : .leading) {
                if arriving {
                    HeroFacts(item: item, info: HeroInfo(detail: detail)).transition(.opacity)
                } else {
                    HStack(spacing: 6 * scale) {
                        Text(facts).lineLimit(1)
                        if let rating = detail?.certification {
                            CertificationBadge(text: rating)
                        }
                    }
                    .heroFont(.subheadline, .medium)
                    .transition(.opacity)
                }
                }
                if !ratings.isEmpty, !arriving { RatingsRow(ratings: ratings).transition(.opacity) }
                if !item.overview.isEmpty {
                    Text(item.overview)
                        .heroFont(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(overviewExpanded ? nil : 3)
                        .multilineTextAlignment(centered ? .center : .leading)
                        .heroFrame(maxWidth: 560, alignment: centered ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture { withAnimation(.smooth) { overviewExpanded.toggle() } }
                        .accessibilityHint("Shows the whole synopsis")
                }
                actions
                    .padding(.top, 6 * scale)
            }
            .heroScaled(scale)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            .padding(.leading, leading)
            .padding(.trailing, Theme.gutter)
            .padding(.bottom, (arriving ? 56 : 36) + headerOverlap)
        }
        .frame(height: headerHeight + headerOverlap)
        .frame(maxWidth: .infinity)
    }

    var facts: String {
        var parts: [String] = [item.kind == .movie ? "Movie" : "TV Show"]
        parts += (detail?.genres ?? []).prefix(2)
        if let year = item.year { parts.append(String(year)) }
        if item.kind == .series, let seasons = detail?.seasons.count, seasons > 0 {
            parts.append(seasons == 1 ? "1 Season" : "\(seasons) Seasons")
        } else if let runtime = Format.runtime(detail?.runtimeMinutes) {
            parts.append(runtime)
        }
        if ratings.isEmpty, let rating = item.rating, rating > 0 { parts.append(String(format: "★ %.1f", rating)) }
        if item.kind == .series, let status = detail?.status, status == "Ended" || status == "Canceled" { parts.append(status) }
        return parts.joined(separator: " · ")
    }
}
