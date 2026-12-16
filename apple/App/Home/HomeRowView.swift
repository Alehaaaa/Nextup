import SwiftUI
import NextupKit

/// One Home row. It loads its own titles (and further pages as you scroll sideways), and hides
/// itself when there is nothing to show.
struct HomeRowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let row: HomeRowSpec
    /// Bumped by pull to refresh.
    var refresh: Int

    /// Seeded from the model's cache, so a row scrolled out of the lazy stack and back (or
    /// reloaded) keeps its titles instead of blinking out while it fetches again.
    @State private var state = HomeRowState()
    @State private var paginationRequest: UUID?
    @State private var nextRefresh = 0
    @State private var attemptedRevision: Int?

    /// What to draw: this view's state once loaded, else the cached copy. Reading the cache here,
    /// not only in `.task`, means the first frame after the row scrolls back in already has its
    /// titles, so it never collapses to nothing and shifts the rows below.
    private var current: HomeRowState {
        let revision = model.accountsRevision
        if state.accountsRevision == revision { return state }
        if let cached = model.homeRowCache[row.id], cached.accountsRevision == revision { return cached }
        let saved = model.savedPublicHomeRow(row)
        return saved.isEmpty ? HomeRowState() : HomeRowState(accountsRevision: revision, items: saved)
    }
    private var items: [MediaItem] { current.items }
    private var paused: [TraktPausedEntry] { current.paused }

    /// This device's progress and Trakt's (paused anywhere, or the next episode of a show watched
    /// elsewhere) by date, one card per title: whichever saw the title last wins.
    private var mergedContinueWatching: [MergedResume] {
        var merged: [(card: MergedResume, date: Date)] = model.continueCards().map { card in
            (MergedResume(item: card.item, progress: card.progress, caption: card.caption, localItem: card.item,
                          episodeArtwork: card.episodeArtwork, episodeRoute: card.episodeRoute), card.date)
        }
        let hidden = model.hiddenResumeTitles()
        for entry in paused where !hidden.contains(where: { $0.isSameTitle(as: entry.item) }) {
            let date = entry.date ?? .distantPast
            if let index = merged.firstIndex(where: { $0.card.item.isSameTitle(as: entry.item) }) {
                guard date > merged[index].date else { continue }
                // Keep the Remove action, but use the winning entry’s episode and fill missing show art.
                merged[index].card.item = merged[index].card.item.filled(from: entry.item)
                merged[index].card.episodeArtwork = entry.episodeArtwork?.retainingStill(
                    from: merged[index].card.episodeArtwork)
                merged[index].card.episodeRoute = entry.resumeRoute
                merged[index].card.progress = entry.progress
                merged[index].card.caption = entry.caption
                merged[index].date = date
            } else {
                merged.append((MergedResume(item: entry.item, progress: entry.progress, caption: entry.caption, localItem: nil,
                                            episodeArtwork: entry.episodeArtwork, episodeRoute: entry.resumeRoute), date))
            }
        }
        return merged.sorted { $0.date > $1.date }.map(\.card)
    }

    var body: some View {
        // A VStack, not a Group: an empty Group has no view to run `.task` on, so rows that
        // start empty would never load.
        VStack(alignment: .leading, spacing: 0) {
            if showLoadingRail {
                loadingRail
            }
            switch row.kind {
            case .continueWatching(.none) where !paused.isEmpty:
                let merged = mergedContinueWatching
                if !merged.isEmpty {
                    rail(merged) { entry in
                        resumeLink(entry.item, route: entry.episodeRoute, progress: entry.progress, caption: entry.caption,
                                 episodeArtwork: entry.episodeArtwork, artworkChoice: model.preferences.continueWatchingArtwork)
                        .buttonStyle(.plain)
                        .titleContextMenu(for: entry.item) {
                            TitleContextMenu(item: entry.item) { model.hideResume(entry.item) }
                        }
                    }
                }
            case .continueWatching(let kind):
                let entries = model.continueCards().filter { kind == nil || $0.item.kind == kind }
                if !entries.isEmpty {
                    rail(entries) { entry in
                        resumeLink(entry.item, route: entry.episodeRoute, progress: entry.progress, caption: entry.caption,
                                 episodeArtwork: entry.episodeArtwork, artworkChoice: model.preferences.continueWatchingArtwork)
                        .buttonStyle(.plain)
                        .titleContextMenu(for: entry.item) { TitleContextMenu(item: entry.item) { model.hideResume(entry.item) } }
                    }
                }
            case .traktPaused:
                let hidden = model.hiddenResumeTitles()
                let visible = paused.filter { entry in !hidden.contains(where: { $0.isSameTitle(as: entry.item) }) }
                if !visible.isEmpty {
                    rail(visible) { entry in
                        resumeLink(entry.item, route: entry.resumeRoute, progress: entry.progress, caption: entry.caption,
                                   episodeArtwork: entry.episodeArtwork, artworkChoice: model.preferences.continueWatchingArtwork)
                        .buttonStyle(.plain)
                        .titleContextMenu(for: entry.item) { TitleContextMenu(item: entry.item) { model.hideResume(entry.item) } }
                    }
                }
            case .traktCalendar:
                if !current.upcoming.isEmpty {
                    rail(current.upcoming) { entry in
                        NavigationLink(value: entry.destination) {
                            WideCard(item: entry.item, caption: entry.caption, episodeArtwork: entry.episodeArtwork,
                                     artworkRevision: refresh)
                        }
                        .buttonStyle(.plain)
                        .titleContextMenu(for: entry.item) { TitleContextMenu(item: entry.item) }
                    }
                }
            case .top10:
                if !items.isEmpty {
                    rail(RankedItem.ranked(items.prefix(10))) { entry in
                        NavigationLink(value: entry.item) { Top10Card(item: entry.item, rank: entry.rank) }
                            .buttonStyle(.plain)
                            .titleContextMenu(for: entry.item) { TitleContextMenu(item: entry.item) }
                    }
                }
            case .watchlist(let kind):
                let list = model.watchlist.filter { $0.kind == kind }
                if !list.isEmpty { titles(list) }
            case .favorites:
                if !model.favorites.isEmpty { titles(model.favorites) }
            case .allWatchlists:
                // This device's list is read live, so adding or removing shows at once.
                // So are the trackers' lists once loaded, so the bookmark's changes show too.
                let remote = model.connectedWatchlistServices.flatMap { model.remoteWatchlists[$0] ?? [] }
                let merged = AppModel.uniqued(model.watchlist + (remote.isEmpty ? items : remote))
                if !merged.isEmpty { titles(merged) }
            case .traktWatchlist, .addon, .tmdb:
                if !items.isEmpty { titles(items, pages: true) }
            case .tracker:
                if !items.isEmpty {
                    switch row.look {
                    case .standard: titles(items, pages: true)
                    case .ranked:
                        rail(RankedItem.ranked(items.prefix(10))) { entry in
                            NavigationLink(value: entry.item) { Top10Card(item: entry.item, rank: entry.rank) }
                                .buttonStyle(.plain)
                                .titleContextMenu(for: entry.item) { TitleContextMenu(item: entry.item) }
                        }
                    case .feature:
                        rail(items, pages: true) { item in
                            NavigationLink(value: item) { FeatureCard(item: item, caption: Format.yearAndRating(item)) }
                                .buttonStyle(.plain)
                                .titleContextMenu(for: item) { TitleContextMenu(item: item) }
                        }
                    }
                }
            case .because:
                if !items.isEmpty { titles(items) }
            case .followedDirectors:
                if let id = current.featuredDirectorID, model.isFollowingDirector(id) {
                    let unwatched = DirectorDiscovery.unwatched(items, history: model.watchedHistory)
                    if !unwatched.isEmpty { titles(Array(unwatched.prefix(24))) }
                }
            case .recentlyWatched:
                if !items.isEmpty {
                    rail(items) { item in
                        wideLink(item, caption: current.captions[item.id])
                            .buttonStyle(.plain)
                            .titleContextMenu(for: item) { TitleContextMenu(item: item) }
                    }
                }
            case .collection(let id):
                if let collection = model.preferences.collections.first(where: { $0.id == id }), !collection.folders.isEmpty {
                    rail(collection.folders) { folder in
                        NavigationLink(value: AppPage.collectionFolder(folder)) {
                            FolderCard(folder: folder)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: showLoadingRail)
        .task(id: nextKey) {
            guard case .continueWatching = row.kind else { return }
            await model.loadNextEpisodes(again: refresh != nextRefresh)
            nextRefresh = refresh
        }
        .task(id: loadKey) {
            let revision = model.accountsRevision
            let key = loadKey
            let start = current
            state = start
            paginationRequest = nil
            guard start.loadedKey != key else { return }
            var loaded = await load(from: start, key: key)
            if loaded.loadedKey == nil, !Task.isCancelled, model.accountsRevision == revision {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled, model.accountsRevision == revision {
                    loaded = await load(from: loaded, key: key)
                }
            }
            guard !Task.isCancelled, model.accountsRevision == revision, loadKey == key else { return }
            loaded.accountsRevision = revision
            if loaded.loadedKey != nil { model.savePublicHomeRow(row, items: loaded.items) }
            model.homeRowCache[row.id] = loaded
            state = loaded
            attemptedRevision = revision
        }
    }

    /// Only async rows reserve space, not permanently empty local sections. Cached rows
    /// retain their real content while refreshing instead of replacing it with skeletons.
    private var showLoadingRail: Bool {
        guard attemptedRevision != model.accountsRevision, current.loadedKey == nil,
              items.isEmpty, paused.isEmpty, current.upcoming.isEmpty else { return false }
        switch row.kind {
        case .continueWatching(.none):
            return model.trakt.isSignedIn && model.continueCards().isEmpty
        case .allWatchlists:
            return model.watchlist.isEmpty && !model.connectedWatchlistServices.isEmpty
                && model.connectedWatchlistServices.allSatisfy { model.remoteWatchlists[$0]?.isEmpty ?? true }
        case .top10, .traktPaused, .traktWatchlist, .traktCalendar, .addon, .tmdb, .tracker, .because, .recentlyWatched, .followedDirectors:
            return true
        default:
            return false
        }
    }

    private var loadingRail: some View {
        let style: (width: CGFloat, aspect: CGFloat, title: Bool, lines: Int)
        switch row.kind {
        case .continueWatching, .traktPaused, .traktCalendar, .recentlyWatched:
            style = (Theme.railWideWidth, Theme.wideAspect, true, 0)
        case .top10:
            style = (Theme.railPosterWidth, Theme.posterAspect, false, 0)
        case .tracker where row.look == .ranked:
            style = (Theme.railPosterWidth, Theme.posterAspect, false, 0)
        case .tracker where row.look == .feature:
            style = (Theme.railWideWidth * 1.35, Theme.wideAspect, true, 2)
        default:
            style = model.preferences.landscapeCards
                ? (Theme.railWideWidth, Theme.wideAspect, !model.preferences.hideCardTitles, 0)
                : (Theme.railPosterWidth, Theme.posterAspect, !model.preferences.hideCardTitles, 0)
        }
        return LoadingCardRail(title: row.title, width: style.width, aspect: style.aspect,
                               showsTitle: style.title, descriptionLines: style.lines)
            .padding(.bottom, 30)
    }

    private func rail<Item: Identifiable, Card: View>(_ items: [Item], pages: Bool = false,
                                                      @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        var reachEnd: (() -> Void)? = nil
        if pages { reachEnd = { Task { await loadMore() } } }
        // Spacing lives on the rail, so rows with nothing to show leave no gap on Home.
        // "Because You Watched" rows name the title they start from, which changes on refresh.
        return PosterRail(title: current.title ?? row.title, items: items, seeAll: current.seeAll ?? row.seeAll,
                          tag: current.title == nil ? row.tag : nil, onReachEnd: reachEnd, card: card)
            .padding(.bottom, 30)
    }

    private func titles(_ list: [MediaItem], pages: Bool = false) -> some View {
        let landscape = model.preferences.landscapeCards
        let showsTitle = !model.preferences.hideCardTitles
        return rail(list, pages: pages) { item in
            Group {
                if landscape {
                    wideLink(item, caption: Format.yearAndRating(item), showsTitle: showsTitle)
                } else {
                    NavigationLink(value: item) {
                        PosterCard(item: item, caption: Format.yearAndRating(item), showsTitle: showsTitle)
                    }
                }
            }
            .buttonStyle(.plain)
            .titleContextMenu(for: item) { TitleContextMenu(item: item) }
        }
    }

    /// Zoom only when both screens display the same backdrop, not when the card falls back
    /// to a portrait poster. Every other title still uses the shared standard destination.
    @ViewBuilder
    private func resumeLink(_ item: MediaItem, route: EpisodeTitleRoute?, progress: Double, caption: String,
                            episodeArtwork: EpisodeArtworkRequest?, artworkChoice: EpisodeArtworkChoice) -> some View {
        if let route {
            NavigationLink(value: route) {
                WideCard(item: item, progress: progress, caption: caption,
                         episodeArtwork: episodeArtwork, episodeArtworkChoice: artworkChoice, artworkRevision: refresh)
            }
        } else {
            wideLink(item, progress: progress, caption: caption, episodeArtwork: episodeArtwork, artworkChoice: artworkChoice)
        }
    }

    @ViewBuilder
    private func wideLink(_ item: MediaItem, progress: Double? = nil,
                          caption: String? = nil, showsTitle: Bool = true,
                          episodeArtwork: EpisodeArtworkRequest? = nil,
                          artworkChoice: EpisodeArtworkChoice = .thumbnail) -> some View {
        #if os(iOS)
        if episodeArtwork == nil, let backdrop = item.backdropURL {
            let source = TitleArtworkSource(placement: "home-row:\(row.id)", titleID: item.id, artwork: backdrop)
            NavigationLink(value: ArtworkTitleRoute(item: item, source: source)) {
                WideCard(item: item, progress: progress, caption: caption, showsTitle: showsTitle,
                         artworkSource: source)
            }
        } else {
            standardWideLink(item, progress: progress, caption: caption, showsTitle: showsTitle,
                         episodeArtwork: episodeArtwork, artworkChoice: artworkChoice)
        }
        #else
        standardWideLink(item, progress: progress, caption: caption, showsTitle: showsTitle,
                         episodeArtwork: episodeArtwork, artworkChoice: artworkChoice)
        #endif
    }

    private func standardWideLink(_ item: MediaItem, progress: Double?, caption: String?,
                                  showsTitle: Bool, episodeArtwork: EpisodeArtworkRequest?,
                                  artworkChoice: EpisodeArtworkChoice) -> some View {
        NavigationLink(value: item) {
            WideCard(item: item, progress: progress, caption: caption, showsTitle: showsTitle,
                     episodeArtwork: episodeArtwork, episodeArtworkChoice: artworkChoice, artworkRevision: refresh)
        }
    }

    // MARK: Loading

    /// Changes when an episode is finished, so the card moves on to the next one.
    private var nextKey: String {
        guard case .continueWatching = row.kind else { return "" }
        return "\(refresh)-" + model.pendingNextEpisodes.joined(separator: "|")
    }

    private var loadKey: String {
        let base = "\(refresh)-\(model.accountsRevision)"
        guard case .followedDirectors = row.kind else { return base }
        return base + ":" + model.followedDirectors.map { "\($0.id):\($0.role ?? "")" }.joined(separator: ",")
    }

    /// A failed fetch keeps what the row already shows; it never empties it.
    private func load(from start: HomeRowState, key: String) async -> HomeRowState {
        var state = start
        var failed = false
        switch row.kind {
        case .continueWatching(.none) where model.trakt.isSignedIn:
            // The single row also shows what was paused on other Trakt apps, and Trakt's Up Next.
            state.paused = (try? await model.traktContinueWatching()) ?? []
        case .continueWatching, .watchlist, .favorites, .collection:
            break
        case .traktPaused:
            do { state.paused = try await model.traktContinueWatching() }
            catch { failed = true; Log.error("Trakt Continue Watching: \(Log.describe(error))", "home") }
        case .top10:
            do { state.items = Array(try await model.tmdb.trendingToday().prefix(10)) }
            catch { failed = true; Log.error("Top 10: \(Log.describe(error))", "home") }
        case .traktCalendar:
            do { state.upcoming = try await model.traktCalendar() }
            catch { failed = true; Log.error("Trakt calendar: \(Log.describe(error))", "home") }
        case .allWatchlists:
            state.items = await model.trackerWatchlists()
        case .traktWatchlist:
            do { state.items = try await model.traktWatchlistItems() }
            catch { failed = true; Log.error("Trakt watchlist: \(Log.describe(error))", "home") }
        case .because(let slot):
            if let found = await model.becauseYouWatched(slot: slot, refresh: refresh) {
                state.items = found.items
                state.title = "Because You Watched \(found.seed.title)"
                state.seeAll = .traktRelated(found.seed)
            } else {
                state.items = []
            }
        case .followedDirectors:
            let candidates = DirectorDiscovery.candidates(model.followedDirectors, rotation: model.becauseRotation + refresh)
            var found = false
            var hadFailure = false
            for director in candidates {
                guard !Task.isCancelled else { return start }
                do {
                    let films = try await model.tmdb.followedMovies(person: director)
                    guard !DirectorDiscovery.unwatched(films, history: model.watchedHistory).isEmpty else { continue }
                    state.items = films
                    state.featuredDirectorID = director.id
                    state.title = BrowseSource.unwatchedByDirector(director).title(in: model)
                    state.seeAll = .unwatchedByDirector(director)
                    found = true
                    break
                } catch {
                    hadFailure = true
                }
            }
            if !found {
                failed = hadFailure
                if !failed || !model.isFollowingDirector(start.featuredDirectorID ?? -1) {
                    state.items = []
                    state.featuredDirectorID = nil
                    state.title = nil
                    state.seeAll = nil
                }
            }
        case .recentlyWatched:
            let entries = await model.recentlyWatchedEntries(limit: 20)
            state.items = entries.map(\.item)
            state.captions = Dictionary(entries.map { ($0.item.id, $0.caption) }, uniquingKeysWith: { first, _ in first })
        case .addon, .tmdb, .tracker:
            do {
                let result = try await fetch(page: 1, skip: 0)
                state.items = result.page.items
                state.served = result.served
                state.hasMore = result.page.hasMore
                state.page = 1
            } catch {
                failed = true
                Log.error("\(row.title) (\(row.tag ?? "")): \(Log.describe(error))", "home")
            }
        }
        // A failed row tries again the next time it appears.
        state.loadedKey = failed ? nil : key
        return state
    }

    private func loadMore() async {
        let revision = model.accountsRevision
        let key = loadKey
        guard state.accountsRevision == revision, state.loadedKey == key,
              state.hasMore, paginationRequest == nil, state.page > 0 else { return }
        let request = UUID()
        paginationRequest = request
        defer { if paginationRequest == request { paginationRequest = nil } }
        let result = try? await fetch(page: state.page + 1, skip: state.served)
        guard !Task.isCancelled, model.accountsRevision == revision,
              state.loadedKey == key, paginationRequest == request else { return }
        guard let result else { state.hasMore = false; return }
        var seen = Set(state.items.map(\.id))
        let fresh = result.page.items.filter { seen.insert($0.id).inserted }
        state.items += fresh
        state.served += result.served
        state.page += 1
        state.hasMore = result.page.hasMore && !fresh.isEmpty
        model.homeRowCache[row.id] = state
    }

    private func fetch(page: Int, skip: Int) async throws -> (page: BrowsePage, served: Int) {
        switch row.kind {
        case .addon(let addonID, let type, let catalogID):
            guard let found = model.catalog(addonID: addonID, type: type, catalogID: catalogID) else {
                return (BrowsePage(items: [], hasMore: false), 0)
            }
            let (addon, catalog) = found
            let metas = try await model.addonClient.catalog(from: addon, catalog: catalog, genre: catalog.requiredGenre, skip: skip)
            return (BrowsePage(items: metas.map(\.mediaItem), hasMore: catalog.supportsSkip && !metas.isEmpty), metas.count)
        case .tmdb(let list):
            let result = try await model.tmdb.listPage(list, page: page)
            return (result, result.items.count)
        case .tracker(let source):
            let result = try await model.trackerPage(source, served: skip, page: page)
            return (result, result.items.count)
        default:
            return (BrowsePage(items: [], hasMore: false), 0)
        }
    }
}

/// What a Home row has loaded, kept by the model across view recreation.
struct HomeRowState {
    var accountsRevision: Int?
    var items: [MediaItem] = []
    var paused: [TraktPausedEntry] = []
    var upcoming: [CalendarItem] = []
    /// A title and See All that depend on what loaded ("Because You Watched …").
    var title: String?
    var seeAll: BrowseSource?
    var captions: [String: String] = [:]
    var page = 0
    var served = 0
    var hasMore = true
    var loadedKey: String?
    var featuredDirectorID: Int?
}

/// One card in the single Continue Watching row, from this device or from Trakt.
struct MergedResume: Identifiable, Hashable {
    var item: MediaItem
    var progress: Double
    var caption: String
    var localItem: MediaItem?
    var episodeArtwork: EpisodeArtworkRequest?
    var episodeRoute: EpisodeTitleRoute?
    var id: String { localItem?.id ?? item.id }
}
