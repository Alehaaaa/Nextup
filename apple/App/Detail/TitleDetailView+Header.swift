import SwiftUI
import NextupKit

extension TitleDetailView {

    private var displayedHeaderRatings: [Rating] {
        model.displayedRatings(ratings, catalogScore: detail?.item.rating ?? item.rating)
    }

    private var liveHeaderRatings: HeroRatingsPresentation {
        let scores = displayedHeaderRatings
        if !scores.isEmpty { return .scores(scores) }
        return ratingsLoading && model.hasRatingProvider && model.preferences.syncedRatings.expectsExternalRatings
            ? .placeholder : .none
    }

    @ViewBuilder private var headerRatingsRow: some View {
        if liveHeaderRatings.hasContent { HeroRatingsLine(presentation: liveHeaderRatings) }
    }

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

    @ViewBuilder
    var header: some View {
        if let geometry = spotlightHandoff?.geometry {
            spotlightHeader(geometry: geometry)
        } else {
            standardHeader
        }

    }

    private var standardHeader: some View {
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
                HeroLogo(url: detail?.logoURL, title: item.title, centered: centered,
                         showsLoadingPlaceholder: expectsHeaderMetadata || detail?.logoURL != nil)
                HeroFacts(item: item, detail: detail)
                headerRatingsRow.transaction { $0.animation = nil }
                if !item.overview.isEmpty {
                    Text(item.overview)
                        .heroFont(.subheadline)
                        .foregroundStyle(.secondary)
                        .stableCollapsedLines(3, expanded: overviewExpanded)
                        .multilineTextAlignment(centered ? .center : .leading)
                        .heroFrame(maxWidth: 560, alignment: centered ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture { withAnimation(.smooth) { overviewExpanded.toggle() } }
                        .accessibilityHint("Shows the whole synopsis")
                } else if expectsHeaderMetadata {
                    LoadingText(sample: LoadingText.paragraph, font: .subheadline, lines: 3, centered: centered)
                        .heroFrame(maxWidth: 560, alignment: centered ? .center : .leading)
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

    private func spotlightHeader(geometry: HeroGeometry) -> some View {
        let targetViewport = CGSize(width: viewportWidth > 0 ? viewportWidth : geometry.art.width,
                                    height: viewportHeight > 0 ? viewportHeight : (spotlightHandoff?.viewport.height ?? 0))
        let targetScale = HeroScale.factor(for: targetViewport)
        let targetHeight = max(isCompact ? 480 : 460, (targetViewport.height * (isCompact ? 0.72 : 0.8)).rounded())
        let targetOverlap: CGFloat = isCompact ? 140 : HeroPage.overlap
        let centered = centersHeader
        #if os(iOS)
        let leading = detailVerticalSize == .compact ? CGFloat(72) : Theme.gutter + (centered ? 0 : 12)
        #else
        let leading = Theme.gutter + (centered ? 0 : 12)
        #endif
        let cardItem = arriving ? (spotlightHandoff?.item ?? item) : item
        let totalHeight = targetHeight + targetOverlap
        return GeometryReader { proxy in
            #if os(macOS)
            // SnapPager hosts each page in its own NSHostingView, so only the frames
            // relative to the visible artwork transfer to the destination hosting tree.
            let source = geometry.inHeader(at: geometry.art.origin)
            #else
            let source = geometry.inHeader(at: proxy.frame(in: .global).origin)
            #endif
            SpotlightHeaderLayout(source: source,
                                  progress: spotlightProgress, targetHeight: totalHeight,
                                  bottom: 36 + targetOverlap, spacing: 10 * targetScale,
                                  leading: leading, trailing: Theme.gutter, centered: centered) {
                ZStack {
                    HeroArt(url: item.backdropURL ?? item.posterURL, frozen: spotlightTransitionComplete ? nil : spotlightHandoff?.artSnapshot)
                        .backgroundExtensionEffect()
                    LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .leading, endPoint: .center)
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0.3),
                        .init(color: Theme.background.opacity(0.5), location: 0.62),
                        .init(color: Theme.background.opacity(0.88), location: 0.85),
                        .init(color: Theme.background, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
                HeroLogo(url: detail?.logoURL, title: cardItem.title, centered: centered,
                         frozen: spotlightTransitionComplete ? nil : spotlightHandoff?.logoSnapshot,
                         showsLoadingPlaceholder: expectsHeaderMetadata || detail?.logoURL != nil)
                HeroFacts(item: cardItem, detail: detail)
                    .transaction { $0.animation = nil }
                HeroRatingsLine(presentation: spotlightTransitionComplete
                                ? liveHeaderRatings : spotlightHandoff?.visibleRatings ?? liveHeaderRatings)
                    .transaction { $0.animation = nil }
                Group {
                    if !cardItem.overview.isEmpty {
                        Text(cardItem.overview)
                            .heroFont(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(overviewExpanded ? nil : 3)
                            .multilineTextAlignment(centered ? .center : .leading)
                            .heroFrame(maxWidth: 560, alignment: centered ? .center : .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .onTapGesture { withAnimation(.smooth) { overviewExpanded.toggle() } }
                            .accessibilityHint("Shows the whole synopsis")
                    } else {
                        Color.clear.frame(height: 0)
                    }
                }
                actions.padding(.top, 6 * targetScale)
            }
        }
        .frame(height: geometry.art.height + (totalHeight - geometry.art.height) * spotlightProgress)
        .heroScaled(targetScale)
        .allowsHitTesting(spotlightTransitionComplete)
        .accessibilityHidden(!spotlightTransitionComplete)
    }

}

/// Interpolates the measured source frames to the actual, measured detail content. The same
/// artwork and logo subviews stay mounted at every progress value.
private struct SpotlightHeaderLayout: Layout {
    let source: HeroGeometry
    var progress: CGFloat
    let targetHeight: CGFloat
    let bottom: CGFloat
    let spacing: CGFloat
    let leading: CGFloat
    let trailing: CGFloat
    let centered: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? source.art.width,
               height: mix(source.art.height, targetHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = max(0, bounds.width - leading - trailing)
        let content = Array(subviews.dropFirst())
        let sizes = content.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        var targets = Array(repeating: CGRect.zero, count: sizes.count)
        var y = targetHeight - bottom
        for index in sizes.indices.reversed() {
            let size = sizes[index]
            let x = centered ? leading + (width - size.width) / 2 : leading
            targets[index] = CGRect(x: x, y: y - size.height, width: size.width, height: size.height)
            if size.height > 0 { y -= size.height + spacing }
        }

        let art = interpolate(source.art, CGRect(x: 0, y: 0, width: bounds.width, height: targetHeight))
        place(subviews[0], at: art, in: bounds)
        let ratingOrigin = source.ratings
        let overviewOrigin = source.overview.isEmpty ? CGRect(x: source.facts.midX, y: source.facts.maxY, width: 0, height: 0) : source.overview
        let origins = [source.logo, source.facts, ratingOrigin, overviewOrigin, source.actions]
        for index in content.indices {
            let start = origins[index].offsetBy(dx: source.art.minX, dy: source.art.minY)
            if index == 2 {
                // Place the complete ratings row as one unit. Interpolating its width
                // would repeatedly flip ViewThatFits between chips and a scroll view.
                let end = targets[index]
                let from = progress < 1 && !ratingOrigin.isEmpty ? start : end
                let x = centered ? mix(from.midX, end.midX) : mix(from.minX, end.minX)
                let y = mix(from.midY, end.midY)
                let proposalWidth = progress < 1 && !ratingOrigin.isEmpty ? from.width : end.width
                content[index].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                                     anchor: centered ? .center : .leading,
                                     proposal: ProposedViewSize(width: proposalWidth, height: nil))
                continue
            }
            let target = targets[index]
            var frame = interpolate(start, target)
            if index == content.count - 1 {
                // Home and Details have different accessory buttons. Morph the row's
                // position, not its proposal: compressing the wider detail row into
                // Home's width squeezed the Play capsule mid-flight.
                frame.size = target.size
            }
            place(content[index], at: frame, in: bounds)
        }
    }

    private func place(_ view: LayoutSubview, at frame: CGRect, in bounds: CGRect) {
        view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                   anchor: .topLeading, proposal: ProposedViewSize(width: frame.width, height: frame.height))
    }

    private func mix(_ start: CGFloat, _ end: CGFloat) -> CGFloat { start + (end - start) * progress }

    private func interpolate(_ start: CGRect, _ end: CGRect) -> CGRect {
        CGRect(x: mix(start.minX, end.minX), y: mix(start.minY, end.minY),
               width: max(0, mix(start.width, end.width)), height: max(0, mix(start.height, end.height)))
    }
}
