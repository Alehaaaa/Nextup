import SwiftUI
import NextupKit
#if os(iOS)
import UIKit
#endif

extension View {
    /// Keep the tile's menu actions and navigation, with the platform's native preview presentation.
    @MainActor
    func titleContextMenu<Actions: View>(
        for item: MediaItem,
        detail: MediaDetail? = nil,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        modifier(TitleContextPresentation(item: item, detail: detail, actions: actions()))
    }
}

private struct TitleContextPresentation<Actions: View>: ViewModifier {
    @Environment(AppModel.self) private var model
    let item: MediaItem
    let detail: MediaDetail?
    let actions: Actions
    #if os(macOS)
    @State private var previewID: String?
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        content.contextMenu {
            actions
        } preview: {
            TitleContextPreview(item: item, initialDetail: detail)
                .environment(model)
        }
        #else
        // macOS ignores custom context-menu previews; a transient native popover
        // preserves the menu (and normal click) without a custom overlay.
        let preview = Binding(
            get: { previewID == item.id },
            set: { if !$0 { previewID = nil } }
        )
        content
            .contextMenu {
                Button("Preview", systemImage: "eye") { previewID = item.id }
                Divider()
                actions
            }
            .accessibilityAction(named: Text("Preview")) { previewID = item.id }
            .popover(isPresented: preview, arrowEdge: .trailing) {
                TitleContextPreview(item: item, initialDetail: detail)
                    .environment(model)
            }
            .onChange(of: item.id) { previewID = nil }
        #endif
    }
}

private struct TitleContextPreview: View {
    @Environment(AppModel.self) private var model
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    let item: MediaItem
    let initialDetail: MediaDetail?
    @State private var update: Update?

    private struct Update {
        let itemID: String
        var detail: MediaDetail?
        var ratings: [Rating]?
    }

    private var current: Update? { update?.itemID == item.id ? update : nil }
    private var detail: MediaDetail? { current?.detail ?? initialDetail }
    private var title: MediaItem {
        guard let detail, !detail.item.title.isEmpty else { return item }
        return detail.item.filled(from: item)
    }

    var body: some View {
        #if os(iOS)
        let width: CGFloat = heightClass == .compact ? 268 : (widthClass == .regular ? 368 : 320)
        let compactHeight = heightClass == .compact
        #else
        let width: CGFloat = 360
        let compactHeight = false
        #endif
        let factLines = typeSize.isAccessibilitySize ? 2 : 1
        let synopsisLines = typeSize.isAccessibilitySize || compactHeight ? 2 : 3
        let genres = detail?.genres.prefix(3).joined(separator: " · ") ?? ""
        let hasDetailLookup = initialDetail == nil && model.tmdb.isConfigured
            && (item.tmdbID != nil || item.imdbID != nil)
        let isLoadingDetail = hasDetailLookup && current == nil
        let isLoadingRatings = current?.ratings == nil
        VStack(alignment: .leading, spacing: 0) {
            ArtworkImage(url: item.backdropURL ?? title.backdropURL ?? item.posterURL ?? title.posterURL,
                         fallbackURL: item.posterURL)
                .frame(width: width, height: width * 9 / 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                metadataLine(isLoading: isLoadingDetail, lines: factLines)
                if hasDetailLookup || !genres.isEmpty {
                    if isLoadingDetail {
                        LoadingText(sample: "Genre · Genre", font: .caption, lines: factLines)
                    } else {
                        Text(genres.isEmpty ? " " : genres)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(factLines, reservesSpace: true)
                            .accessibilityHidden(genres.isEmpty)
                    }
                }
                ratingSlot(isLoading: isLoadingRatings)
                if hasDetailLookup || !title.overview.isEmpty {
                    if title.overview.isEmpty && isLoadingDetail {
                        LoadingText(sample: LoadingText.paragraph, font: .subheadline, lines: synopsisLines)
                    } else {
                        Text(title.overview.isEmpty ? " " : title.overview)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(synopsisLines, reservesSpace: true)
                            .accessibilityHidden(title.overview.isEmpty)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transaction { $0.animation = nil }
        }
        // Width is a preference; the system owns positioning, corner treatment and dismissal.
        .frame(width: width)
        #if os(iOS)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        #endif
        // Only a presented preview loads metadata. Browsing huge lazy grids remains unchanged.
        .task(id: item.id) { await enrich() }
    }

    private func metadataLine(isLoading: Bool, lines: Int) -> some View {
        var facts = [title.kind == .movie ? String(localized: "Movie") : String(localized: "TV Show")]
        if let year = title.year { facts.append(String(year)) }
        if let minutes = detail?.runtimeMinutes, minutes > 0 {
            facts.append(Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .narrow)))
        }
        if let certification = detail?.certification, !certification.isEmpty { facts.append(certification) }
        let known = Text(facts.joined(separator: " · "))
        let placeholder = Text(verbatim: " · 2h 10m · PG-13")
        return Group {
            if isLoading { (known + placeholder).redacted(reason: .placeholder) }
            else { known }
        }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(lines, reservesSpace: true)
            .minimumScaleFactor(lines == 1 ? 0.80 : 1)
            .accessibilityLabel(known)
    }

    private func ratingSlot(isLoading: Bool) -> some View {
        ZStack(alignment: .leading) {
            // Fixed typographic slot, independent of which providers finish first.
            Text("88%").font(.caption.weight(.semibold)).hidden().accessibilityHidden(true)
                .frame(minHeight: 16)
            if !ratings.isEmpty {
                ViewThatFits(in: .horizontal) {
                    ratingLine(limit: 4)
                    ratingLine(limit: 3)
                    ratingLine(limit: 2)
                    ratingLine(limit: 1)
                }
            } else if isLoading {
                LoadingText(sample: "88%    88%    88%", font: .caption.weight(.semibold))
            }
        }
    }

    private var ratings: [Rating] {
        if let values = current?.ratings { return values }
        guard !model.preferences.hiddenRatings.contains(.tmdb), let value = title.rating,
              value.isFinite, (0...10).contains(value), value > 0 else { return [] }
        return [Rating(source: .tmdb, score: value * 10, display: (value / 10).formatted(.percent.precision(.fractionLength(0))))]
    }

    private func ratingLine(limit: Int) -> some View {
        HStack(spacing: 10) {
            ForEach(ratings.prefix(limit)) { rating in
                HStack(spacing: 4) {
                    RatingIcon(rating: rating, size: 15)
                    Text(rating.display).font(.caption.weight(.semibold)).monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(rating.source.title): \(rating.display)")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func enrich() async {
        let tmdb = model.tmdb
        var loaded = initialDetail
        if loaded == nil, tmdb.isConfigured {
            var id = item.tmdbID
            if id == nil, let imdbID = item.imdbID {
                let found = try? await tmdb.find(imdbID: imdbID)
                if found?.kind == item.kind { id = found?.tmdbID }
            }
            if let id, !Task.isCancelled {
                loaded = try? await tmdb.detail(kind: item.kind, tmdbID: id)
            }
        }
        guard !Task.isCancelled else { return }
        update = Update(itemID: item.id, detail: loaded)
        let full = loaded?.item.filled(from: item) ?? item
        let ratings = await model.ratings(for: full)
        guard !Task.isCancelled else { return }
        update = Update(itemID: item.id, detail: loaded, ratings: ratings)
    }
}
