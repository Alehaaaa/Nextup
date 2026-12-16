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
        let targetViewport = CGSize(width: viewportWidth, height: viewportHeight)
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
                         frozen: spotlightTransitionComplete ? nil : spotlightHandoff?.logoSnapshot)
                HeroFacts(item: cardItem, info: HeroInfo(detail: detail), detailLine: arriving ? nil : facts)
                    .transaction { $0.animation = nil }
                SpotlightClippedSlot(centered: centered) {
                    if !ratings.isEmpty { RatingsRow(ratings: ratings) }
                    else { Color.clear.frame(height: 0) }
                }
                .clipped()
                .accessibilityHidden(arriving)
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


/// The ratings occupy only their interpolated space while the card rearranges.
private struct SpotlightClippedSlot: Layout {
    let centered: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: centered ? bounds.midX : bounds.minX, y: bounds.midY),
                          anchor: centered ? .center : .leading,
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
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
        let ratingOrigin = CGRect(x: source.facts.midX, y: source.facts.maxY, width: 0, height: 0)
        let overviewOrigin = source.overview.isEmpty ? CGRect(x: source.facts.midX, y: source.facts.maxY, width: 0, height: 0) : source.overview
        let origins = [source.logo, source.facts, ratingOrigin, overviewOrigin, source.actions]
        for index in content.indices {
            let start = origins[index].offsetBy(dx: source.art.minX, dy: source.art.minY)
            place(content[index], at: interpolate(start, targets[index]), in: bounds)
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
