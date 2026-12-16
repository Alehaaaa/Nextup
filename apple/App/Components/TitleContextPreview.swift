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
                    .accessibilityAction(.escape) { previewID = nil }
                    .onExitCommand { previewID = nil }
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
        #else
        let width: CGFloat = 360
        #endif
        VStack(alignment: .leading, spacing: 0) {
            if let artwork = title.backdropURL ?? title.posterURL {
                HeroArt(url: artwork)
                    .frame(width: width, height: width * 9 / 16)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Text(facts)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if !ratings.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        ratingLine(limit: 4)
                        ratingLine(limit: 3)
                        ratingLine(limit: 2)
                        ratingLine(limit: 1)
                    }
                }
                if !title.overview.isEmpty {
                    Text(title.overview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 3)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Width is a preference; the system owns positioning, corner treatment and dismissal.
        .frame(width: width)
        #if os(iOS)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        #endif
        // Only a presented preview loads metadata. Browsing huge lazy grids remains unchanged.
        .task(id: item.id) { await enrich() }
    }

    private var facts: String {
        var facts = [title.kind == .movie ? String(localized: "Movie") : String(localized: "TV Show")]
        if let year = title.year { facts.append(String(year)) }
        facts += detail?.genres.prefix(2) ?? []
        if let minutes = detail?.runtimeMinutes, minutes > 0 {
            facts.append(Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
        }
        if let certification = detail?.certification { facts.append(certification) }
        // Like the title page, keep the catalog score when no enabled rating chip exists.
        if ratings.isEmpty, let value = title.rating, value.isFinite, (0...10).contains(value), value > 0 {
            facts.append("★ " + value.formatted(.number.precision(.fractionLength(1))))
        }
        return facts.joined(separator: " · ")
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
