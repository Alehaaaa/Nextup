import SwiftUI
import NextupKit

struct ArtworkImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var fallbackURL: URL? = nil
    var keepsFallbackSharp = false

    var body: some View {
        // The image is an overlay on a shape that takes exactly the offered size. A filled image
        // laid out directly would report its own (wider) size and push the whole page past the
        // screen edges.
        Rectangle()
            .fill(.clear)
            .overlay {
                HeroImage(url: url, contentMode: contentMode, showsCachedPreview: true, previewURL: fallbackURL, keepsFallbackSharp: keepsFallbackSharp) { failed in
                    if failed, let fallbackURL, fallbackURL != url {
                        HeroImage(url: fallbackURL, contentMode: contentMode, showsCachedPreview: true) { _ in
                            ArtworkPlaceholder()
                        }
                    } else {
                        ArtworkPlaceholder(symbol: failed && url != nil ? "film" : nil)
                    }
                }
            }
            .clipped()
    }
}

/// How a Home row draws its titles.
enum RailStyle: Hashable {
    case poster
    case wide
    case top10
}

private struct CardShape: ViewModifier {
    func body(content: Content) -> some View {
        content.clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
}

/// Shares the same watched treatment across artwork sizes. Completion darkens the
/// image only; subtitles, download overlays and playback progress stay legible.
struct CardWatchState {
    var dimmed = false
    var remaining: Int? = nil
    var coverageID: Int? = nil
    var finishedSeries = false

    @MainActor
    init(item: MediaItem, model: AppModel?, titleLevel: Bool, showsRemainingEpisodes: Bool = true) {
        guard titleLevel, let model else { return }
        if item.kind == .movie {
            dimmed = model.isMovieWatched(item)
            return
        }
        guard let id = item.tmdbID else { return }
        let seen = model.watchedCardEpisodes(for: item)
        guard !seen.isEmpty else { return }
        coverageID = id
        switch model.seriesCardCoverage[id]?.value?.state(watched: seen) {
        case .remaining(let count):
            if showsRemainingEpisodes { remaining = count }
        case .caughtUp:
            dimmed = true
        case .finished:
            dimmed = true
            finishedSeries = true
        case nil: break
        }
    }

    var subtitle: LocalizedStringKey? {
        guard let remaining else { return nil }
        return remaining == 1 ? "1 episode left" : "\(remaining) episodes left"
    }

    func accessibilityState(subtitleVisible: Bool, watchlisted: Bool = false) -> Text {
        if watchlisted {
            if finishedSeries { return Text("Finished series, on Watchlist") }
            if dimmed { return Text("Watched, on Watchlist") }
            return Text("On Watchlist")
        }
        if dimmed { return finishedSeries ? Text("Finished series") : Text("Watched") }
        if !subtitleVisible, let subtitle { return Text(subtitle) }
        return Text(verbatim: "")
    }
}

private struct CardStatusBadge: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 23, height: 23)
            .background(.black.opacity(0.65), in: Circle())
            .overlay { Circle().strokeBorder(.white.opacity(0.24), lineWidth: 1) }
            .padding(7)
            .allowsHitTesting(false)
            .accessibilityHidden(true) // The card already announces its status.
    }
}

private extension View {
    func watchedArtwork(_ state: CardWatchState) -> some View {
        overlay {
            if state.dimmed {
                Color.black.opacity(0.49)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topTrailing) {
            if state.dimmed { CardStatusBadge(symbol: "checkmark") }
        }
    }

    func watchlistBadge(_ isWatchlisted: Bool, aboveProgress: Bool = false) -> some View {
        overlay(alignment: .bottomTrailing) {
            if isWatchlisted {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.65), radius: 2, x: 0, y: 1)
                    .padding(.trailing, aboveProgress ? Theme.corner : 12)
                    .padding(.bottom, aboveProgress ? Theme.corner + 6 : 12)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    func playbackArtwork(progress: Double?, watchlisted: Bool) -> some View {
        let started = (progress ?? 0) > 0
        return overlay {
            if started {
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .init(x: 0.5, y: 0.65), endPoint: .bottom)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            if let progress, started { CardProgressBar(value: progress).allowsHitTesting(false) }
        }
        .watchlistBadge(watchlisted, aboveProgress: started)
    }

    func seriesCardCoverage(_ state: CardWatchState, model: AppModel?) -> some View {
        task(id: state.coverageID) {
            if let id = state.coverageID { await model?.loadSeriesCardCoverage(id) }
        }
    }
}

/// A small, shared queue for bare catalog results. SwiftUI's lazy grid asks only
/// for mounted cards; cancelled views don't start more requests while waiting.
@MainActor
final class CardPosterResolver {
    struct Key: Hashable {
        let kind: MediaKind
        let identity: String
        let accounts: Int

        init?(_ item: MediaItem, accounts: Int, prefersBackdrop: Bool = false) {
            guard (prefersBackdrop ? item.backdropURL : item.posterURL) == nil else { return nil }
            if let id = item.tmdbID { identity = "tmdb:\(id)" }
            else if let id = item.imdbID { identity = "imdb:\(id)" }
            else { return nil }
            kind = item.kind
            self.accounts = accounts
        }
    }

    private struct Cached {
        let item: MediaItem?
        let until: Date
    }

    private var cache: [Key: Cached] = [:]
    private var running: [Key: Task<MediaItem?, Never>] = [:]

    func resolve(_ key: Key, item: MediaItem, client: TMDBClient) async -> MediaItem? {
        while !Task.isCancelled {
            if let ready = cache[key], ready.until > Date() { return ready.item }
            if let existing = running[key] { return await existing.value }
            if running.count >= 6, let busy = running.values.first {
                _ = await busy.value
                continue
            }
            let task = Task { @MainActor in
                let start = ContinuousClock.now
                let safeID = item.tmdbID.map { "TMDB \($0)" }
                    ?? item.imdbID.flatMap { $0.range(of: "^tt[0-9]{5,12}$", options: .regularExpression) == nil ? nil : "IMDb " + $0 }
                    ?? "catalog title"
                let result: MediaItem?
                let ttl: TimeInterval
                do {
                    result = try await client.cardArtwork(for: item)
                    ttl = result?.posterURL != nil || result?.backdropURL != nil ? 3600 : 300
                    if start.duration(to: .now) > .seconds(1) {
                        Log.info("Card artwork metadata took \(start.duration(to: .now))", "artwork")
                    }
                } catch {
                    result = nil
                    ttl = 15
                    let failure = error as NSError
                    Log.info("Card artwork metadata failed (\(failure.domain) \(failure.code))", "artwork")
                }
                if cache.count >= 320, let oldest = cache.min(by: { $0.value.until < $1.value.until }) {
                    cache.removeValue(forKey: oldest.key)
                }
                cache[key] = Cached(item: result, until: Date().addingTimeInterval(ttl))
                running[key] = nil
                return result
            }
            running[key] = task
            return await task.value
        }
        return nil
    }
}

/// Portrait poster with the title under it.
struct PosterCard: View {
    @Environment(AppModel.self) private var model: AppModel?
    let item: MediaItem
    @State private var resolvedArtwork: MediaItem?
    @State private var resolvedKey: CardPosterResolver.Key?
    var width: CGFloat? = nil
    var progress: Double? = nil
    var caption: String? = nil
    var showsTitle = true
    /// A download still arriving: the poster is uncovered by a sweep with the percentage on top.
    var downloadFraction: Double? = nil
    var downloadStatus: String? = nil
    var showsRemainingEpisodes = true

    var body: some View {
        let width = self.width ?? Theme.railPosterWidth
        let artworkKey = model.flatMap { model in
            model.hasTMDB ? CardPosterResolver.Key(item, accounts: model.accountsRevision) : nil
        }
        let resolved = artworkKey != nil && resolvedKey == artworkKey ? resolvedArtwork : nil
        let displayCaption = if let resolved, caption == Format.yearAndRating(item) {
            Format.yearAndRating(item.filled(from: resolved))
        } else { caption }
        let watchlisted = model?.isOnWatchlist(item) ?? false
        let progress = self.progress ?? model?.movieCardProgress(for: item)
        let watch = CardWatchState(item: item, model: model, titleLevel: (progress ?? 0) <= 0,
                                   showsRemainingEpisodes: showsRemainingEpisodes)
        return VStack(alignment: .leading, spacing: 8) {
            ArtworkImage(url: item.posterURL ?? resolved?.posterURL ?? item.backdropURL ?? resolved?.backdropURL,
                         fallbackURL: item.posterURL != nil ? item.backdropURL : nil)
                .frame(width: width, height: width / Theme.posterAspect)
                .watchedArtwork(watch)
                .playbackArtwork(progress: progress, watchlisted: watchlisted)
                .overlay {
                    if let downloadFraction { DownloadSweep(fraction: downloadFraction, status: downloadStatus) }
                }
                .modifier(CardShape())
            if showsTitle {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.subheadline).lineLimit(1)
                    if let subtitle = watch.subtitle {
                        Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    } else if let caption = displayCaption, !caption.isEmpty {
                        Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(watch.accessibilityState(subtitleVisible: showsTitle, watchlisted: watchlisted))
        .seriesCardCoverage(watch, model: model)
            .task(id: model?.detailHeaderKey(item), priority: .utility) {
                await model?.warmDetailHeader(item)
            }
        .task(id: artworkKey) {
            guard let artworkKey, let model else { return }
            let artwork = await model.posterArtwork.resolve(artworkKey, item: item, client: model.tmdb)
            guard !Task.isCancelled else { return }
            resolvedArtwork = artwork
            resolvedKey = artworkKey
        }
    }
}

/// Landscape card: backdrop art with the title over a soft scrim, like a TV app's wide row.
struct WideCard: View {
    @Environment(AppModel.self) private var model: AppModel?
    let item: MediaItem
    @State private var resolvedArtwork: MediaItem?
    @State private var resolvedKey: CardPosterResolver.Key?
    var width: CGFloat? = nil
    var progress: Double? = nil
    var caption: String? = nil
    var showsTitle = true
    var artworkSource: TitleArtworkSource? = nil
    var episodeArtwork: EpisodeArtworkRequest? = nil
    var episodeArtworkChoice: EpisodeArtworkChoice = .thumbnail
    var artworkRevision = 0

    var body: some View {
        let width = self.width ?? Theme.railWideWidth
        let key = model.flatMap { model in
            episodeArtwork == nil && model.hasTMDB
                ? CardPosterResolver.Key(item, accounts: model.accountsRevision, prefersBackdrop: true) : nil
        }
        let resolved = key != nil && resolvedKey == key ? resolvedArtwork : nil
        let poster = item.posterURL ?? resolved?.posterURL
        let backdrop = item.backdropURL ?? resolved?.backdropURL
        let artURL = backdrop ?? poster
        let display = resolved.map { item.filled(from: $0) } ?? item
        let displayCaption = caption == Format.yearAndRating(item) ? Format.yearAndRating(display) : caption
        let watchlisted = model?.isOnWatchlist(item) ?? false
        let progress = self.progress ?? model?.movieCardProgress(for: item)
        let started = (progress ?? 0) > 0
        // Episode-specific cards keep their release, resume or next-episode caption.
        let watch = CardWatchState(item: display, model: model, titleLevel: !started && episodeArtwork == nil)
        // The TV app's card: the art alone, with a thin white bar along its foot once started,
        // and the title and time left underneath.
        return VStack(alignment: .leading, spacing: 6) {
            Group {
                if let episodeArtwork {
                    EpisodeArtworkView(item: item, request: episodeArtwork, choice: episodeArtworkChoice, revision: artworkRevision)
                } else {
                    ArtworkImage(url: artURL, fallbackURL: backdrop == nil ? nil : poster, keepsFallbackSharp: true)
                }
            }
                .frame(width: width, height: width / Theme.wideAspect)
                .watchedArtwork(watch)
                .playbackArtwork(progress: progress, watchlisted: watchlisted)
                .modifier(CardShape())
                .titleArtworkSource(artworkSource)
            if showsTitle {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if let subtitle = watch.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    } else if let caption = displayCaption, !caption.isEmpty {
                        Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(watch.accessibilityState(subtitleVisible: showsTitle, watchlisted: watchlisted))
        .seriesCardCoverage(watch, model: model)
            .task(id: model?.detailHeaderKey(item), priority: .utility) {
                await model?.warmDetailHeader(item)
            }
        .task(id: key) {
            guard let key, let model else { return }
            let artwork = await model.posterArtwork.resolve(key, item: item, client: model.tmdb)
            guard !Task.isCancelled, key.accounts == model.accountsRevision else { return }
            resolvedArtwork = artwork
            resolvedKey = key
            if item.posterURL == nil {
                let ready = artwork?.backdropURL != nil || artwork?.posterURL != nil
                Log.info(ready ? "Wide card: missing artwork recovered" : "Wide card: no artwork returned", "artwork")
            }
        }
    }
}

/// A large backdrop card with the title, a caption and two lines of synopsis under it, for rows
/// that should stand out (Recommended for You, Most Anticipated).
struct FeatureCard: View {
    @Environment(AppModel.self) private var model: AppModel?
    let item: MediaItem
    var caption: String? = nil

    var body: some View {
        let width = Theme.railWideWidth * 1.35
        let watchlisted = model?.isOnWatchlist(item) ?? false
        let progress = model?.movieCardProgress(for: item)
        let watch = CardWatchState(item: item, model: model, titleLevel: progress == nil)
        return VStack(alignment: .leading, spacing: 8) {
            ArtworkImage(url: item.backdropURL ?? item.posterURL)
                .frame(width: width, height: width / Theme.wideAspect)
                .watchedArtwork(watch)
                .playbackArtwork(progress: progress, watchlisted: watchlisted)
                .modifier(CardShape())
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.title).font(.headline).lineLimit(1)
                    if watch.subtitle == nil, let caption, !caption.isEmpty {
                        Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if let subtitle = watch.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if !item.overview.isEmpty {
                    Text(item.overview).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(watch.accessibilityState(subtitleVisible: true, watchlisted: watchlisted))
        .seriesCardCoverage(watch, model: model)
            .task(id: model?.detailHeaderKey(item), priority: .utility) {
                await model?.warmDetailHeader(item)
            }
    }
}

/// Ranked poster for Top 10 rows: a large outlined number tucked behind the poster.
struct Top10Card: View {
    @Environment(AppModel.self) private var model: AppModel?
    let item: MediaItem
    let rank: Int

    var body: some View {
        let width = Theme.railPosterWidth
        let watchlisted = model?.isOnWatchlist(item) ?? false
        let progress = model?.movieCardProgress(for: item)
        let watch = CardWatchState(item: item, model: model, titleLevel: progress == nil)
        return HStack(alignment: .bottom, spacing: -width * 0.18) {
            Text("\(rank)")
                .font(.system(size: width * 0.95, weight: .heavy, design: .rounded))
                .foregroundStyle(.secondary)
                .offset(y: width * 0.12)
            ArtworkImage(url: item.posterURL)
                .frame(width: width, height: width / Theme.posterAspect)
                .watchedArtwork(watch)
                .playbackArtwork(progress: progress, watchlisted: watchlisted)
                .modifier(CardShape())
        }
        .contentShape(Rectangle())
        .accessibilityLabel("Number \(rank), \(item.title)")
        .accessibilityValue(watch.accessibilityState(subtitleVisible: false, watchlisted: watchlisted))
        .seriesCardCoverage(watch, model: model)
            .task(id: model?.detailHeaderKey(item), priority: .utility) {
                await model?.warmDetailHeader(item)
            }
    }
}

/// A titled horizontal row (a Home "branch").
struct PosterRail<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    /// When set, the header becomes a link to the whole list, with filters ("Movie night ›").
    var seeAll: BrowseSource? = nil
    /// Where the row comes from (the addon's name), shown after the title in secondary text.
    var tag: String? = nil
    /// Called when the last card scrolls into view, to load the next page.
    var onReachEnd: (() -> Void)? = nil
    @ViewBuilder var card: (Item) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if let seeAll {
                    NavigationLink(value: seeAll) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            header
                            Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    header
                }
            }
            .font(.title3.weight(.bold))
            .padding(.horizontal, Theme.gutter)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        card(item).onAppear {
                            if let onReachEnd, item.id == items.last?.id { onReachEnd() }
                        }
                    }
                }
                .padding(.horizontal, Theme.gutter)
                .scrollTargetLayout()
            }
            .scrollClipDisabled()
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

extension PosterRail {
    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).lineLimit(1)
            if let tag, !tag.isEmpty {
                Text(tag).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// The hold (iPhone/iPad) and right-click (Mac) menu on every title card in the app.
struct TitleContextMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let item: MediaItem
    var onRemove: (() -> Void)? = nil

    var body: some View {
        Section {
            Button {
                model.toggleWatchlist(item)
            } label: {
                model.isOnWatchlist(item)
                    ? Label("Remove from Watchlist", systemImage: "bookmark.slash")
                    : Label("Add to Watchlist", systemImage: "bookmark")
            }
            Button {
                model.toggleFavorite(item)
            } label: {
                model.isFavorite(item)
                    ? Label("Remove from Favorites", systemImage: "heart.slash")
                    : Label("Add to Favorites", systemImage: "heart")
            }
            if item.kind == .movie {
                if model.isMovieWatched(item) {
                    Button { model.setWatched(false, item: item) } label: {
                        Label("Mark as Unwatched", systemImage: "eye.slash")
                    }
                } else {
                    Button { model.markWatched(item) } label: {
                        Label("Mark as Watched", systemImage: "checkmark.circle")
                    }
                }
            }
        }
        if let imdb = item.imdbID, let url = URL(string: "https://www.imdb.com/title/\(imdb)/") {
            Section {
                ShareLink(item: url, subject: Text(item.title)) { Label("Share", systemImage: "square.and.arrow.up") }
                Button { openURL(url) } label: { Label("Open on IMDb", systemImage: "safari") }
            }
        }
        if let onRemove {
            Section {
                Button(action: onRemove) {
                    Label("Hide from Continue Watching", systemImage: "eye.slash")
                }
            }
        }
    }
}
