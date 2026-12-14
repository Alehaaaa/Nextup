import SwiftUI
import NextupKit
#if os(iOS)
import UIKit
#endif

extension View {
    /// One shared presentation for long-press title actions across the app.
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
    #if os(iOS)
    @Environment(TitlePreviewPresenter.self) private var presenter: TitlePreviewPresenter?
    #endif
    let item: MediaItem
    let detail: MediaDetail?
    let actions: Actions

    func body(content: Content) -> some View {
        #if os(iOS)
        if let presenter {
            content
                .disabled(presenter.entry != nil)
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.43, maximumDistance: 12)
                    .onEnded { _ in
                        presenter.present(item: item, detail: detail, actions: actions)
                    })
                .accessibilityAction(named: Text("Preview Title")) {
                    presenter.present(item: item, detail: detail, actions: actions)
                }
        } else {
            content.contextMenu { actions }
        }
        #else
        content.contextMenu { actions }
        #endif
    }
}

#if os(iOS)
/// The scene owns the preview, so position is independent of which tile was pressed.
@MainActor @Observable
final class TitlePreviewPresenter {
    struct Entry {
        let item: MediaItem
        let detail: MediaDetail?
        let actions: AnyView
    }

    private(set) var entry: Entry?

    func present<Actions: View>(item: MediaItem, detail: MediaDetail?, actions: Actions) {
        guard entry == nil else { return }
        entry = Entry(item: item, detail: detail, actions: AnyView(actions))
    }

    func dismiss() { entry = nil }
}

enum TitlePreviewLayout {
    static func width(available: CGFloat) -> CGFloat {
        min(460, max(0, available - 32))
    }
}

struct CenteredTitlePreview: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let entry: TitlePreviewPresenter.Entry
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(reduceTransparency ? 0.78 : 0.52)
                .ignoresSafeArea()
                .accessibilityHidden(true)
                .onTapGesture(perform: dismiss)
            GeometryReader { viewport in
                let width = TitlePreviewLayout.width(available: viewport.size.width)
                ScrollView {
                    VStack(spacing: 10) {
                        TitleContextPreview(item: entry.item, initialDetail: entry.detail, dismiss: dismiss)
                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        actionPanel
                    }
                    .frame(width: width)
                    .padding(.vertical, 12)
                }
                // Center when the card fits; keep the artwork, close control and all actions
                // reachable when landscape, a short window or larger text needs scrolling.
                .defaultScrollAnchor(.top, for: .initialOffset)
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .frame(width: width)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, dismiss)
    }

    private var actionPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            entry.actions
        }
        .buttonStyle(TitlePreviewActionStyle())
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .background {
            if reduceTransparency {
                RoundedRectangle(cornerRadius: 23, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            } else {
                Color.clear.glassEffect(.regular, in: .rect(cornerRadius: 23))
            }
        }
    }
}

private struct TitlePreviewActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        configuration.label
            .labelStyle(TitlePreviewActionLabelStyle(iconColor: destructive ? .red : Theme.accent))
            .foregroundStyle(destructive ? Color.red : Color.primary)
            .font(.body)
            .padding(.horizontal, 17)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.10))
                }
            }
    }
}

private struct TitlePreviewActionLabelStyle: LabelStyle {
    let iconColor: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon
                .foregroundStyle(iconColor)
                .frame(width: 24)
            configuration.title
        }
    }
}

private struct TitleContextPreview: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem
    let initialDetail: MediaDetail?
    let dismiss: () -> Void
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
        VStack(alignment: .leading, spacing: 0) {
            HeroArt(url: title.backdropURL ?? title.posterURL)
                .aspectRatio(Theme.wideAspect, contentMode: .fit)
                .accessibilityHidden(true)
                .overlay(alignment: .topTrailing) {
                    Button(action: dismiss) {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close Preview")
                    .padding(9)
                }
            VStack(alignment: .leading, spacing: 6) {
                Text(title.title)
                    .font(.title3.bold())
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
                        .lineLimit(3)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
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
#endif
