import SwiftUI
import NextupKit

/// The hero on top, then the rows ("branches") in the user's order, as in the Flutter app:
/// Continue Watching, Top 10, watchlist and favourites, tracker rows, then addon catalogs.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heroes: [MediaItem] = []
    @State private var didResolveSpotlight = false
    @State private var heroInfo: [String: HeroInfo] = [:]
    @State private var heroInfoRevision: Int?
    @State private var preloadedSpotlight: Set<String> = []
    @State private var refresh = 0
    @State private var refreshingHome = false
    @State private var spotlightRequest = 0
    @State private var spotlightCursor = SpotlightCursor()
    @State private var rememberedLogos: [String: URL]?
    #if os(macOS)
    @State private var editing = false
    @State private var tasteItems: [MediaItem] = []
    @State private var canShowNewTasteShelf = true
    @State private var pendingTasteItems: [MediaItem]?
    @State private var lastTasteManualRefresh = 0
    #endif
    /// The visible height, so the spotlight fills most of the window and grows with it.
    @State private var viewport = CGSize.zero
    @State private var stage = HeroStage()
    @Environment(\.openSpotlightTitle) private var openSpotlightTitle

    var body: some View {
        let rows = model.homeRows
        let logos = rememberedLogos ?? model.savedSpotlightLogos()
        let saved = !didResolveSpotlight && model.hasTMDB ? model.savedPublicSpotlight() : []
        let visibleHeroes = heroes.isEmpty && !didResolveSpotlight ? saved : heroes
        let showHero = !visibleHeroes.isEmpty && model.preferences.showHero
        let waitingForHero = model.preferences.showHero && !didResolveSpotlight
            && (model.hasTMDB || !model.browsableCatalogs.isEmpty)
        let needsSetup = !model.hasTMDB && model.browsableCatalogs.isEmpty
        #if os(macOS)
        let centeredSetup = needsSetup && !showHero && !waitingForHero
            && model.watchlist.isEmpty && model.favorites.isEmpty && model.continueWatching().isEmpty
            && !model.trakt.isSignedIn && !model.simkl.isSignedIn && !model.mdblist.isConfigured
        #else
        let centeredSetup = false
        #endif
        Group {
            if centeredSetup {
                GetStartedCard().nextupCenteredEmptyState()
            } else {
                ScrollView {
                    HomeStack {
                        if showHero || waitingForHero {
                            let height = HeroPage.height(forViewport: viewport.height)
                            ZStack {
                                if showHero {
                                    HeroCarousel(items: visibleHeroes, info: heroInfo, warmed: preloadedSpotlight, logos: logos,
                                                 height: height, width: viewport.width, stage: stage,
                                                 cursor: $spotlightCursor,
                                                 open: openDetails, shown: prepareDetails)
                                } else {
                                    SpotlightLoading(height: height)
                                }
                            }
                            .frame(height: height + HeroPage.overlap)
                            .padding(.bottom, 16 - HeroPage.overlap)
                        }
                        #if os(macOS)
                        let tasteIndex = rows.lastIndex { row in
                            if case .continueWatching = row.kind { return true }
                            return false
                        }
                        let recommendations = TasteHomeShelf.visible(tasteItems, model: model, spotlight: visibleHeroes)
                        if tasteIndex == nil, recommendations.count >= TasteShelfPicker.minimum {
                            TasteHomeRow(items: recommendations)
                        }
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            HomeRowView(row: row, refresh: refresh)
                            if tasteIndex == index, recommendations.count >= TasteShelfPicker.minimum {
                                TasteHomeRow(items: recommendations)
                            }
                        }
                        #else
                        ForEach(rows) { row in
                            HomeRowView(row: row, refresh: refresh)
                        }
                        #endif
                        if needsSetup {
                            GetStartedCard()
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, Theme.gutter)
                                .padding(.top, showHero ? 0 : 24)
                        }
                        editButton
                            .buttonStyle(.glass)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.bottom, 40)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: waitingForHero)
                }
                #if os(macOS)
                .onScrollGeometryChange(for: Bool.self) { g in
                    g.contentOffset.y + g.contentInsets.top < 32
                } action: { _, atTop in
                    canShowNewTasteShelf = atTop
                    if atTop, let pendingTasteItems {
                        tasteItems = pendingTasteItems
                        self.pendingTasteItems = nil
                    }
                }
                #endif
            }
        }
        #if os(iOS)
        .scrollBounceBehavior(.always, axes: .vertical)
        #endif
        .scrollEdgeEffectStyle(.soft, for: .top)
        .ignoresSafeArea(edges: showHero || waitingForHero ? .top : [])
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { viewport = $0 }
        #if os(macOS)
        // The art runs up under the tabs, as in the TV app.
        .toolbarBackgroundVisibility(showHero ? .hidden : .automatic, for: .windowToolbar)
        #endif
        .navigationTitle("Home")
        .rootTitle(hidden: true)
        .toolbar {
            // The shortcuts pinned in Settings → Home → Quick Access (Clips unless changed), then Settings.
            ToolbarItemGroup(placement: .primaryAction) {
                ForEach(model.preferences.quickAccess) { shortcut in
                    NavigationLink(value: AppPage.feature(shortcut)) {
                        Label(shortcut.title, systemImage: shortcut.symbol)
                    }
                }
            }
            #if os(macOS)
            if centeredSetup { ToolbarItem(placement: .primaryAction) { editButton } }
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh Home", systemImage: "arrow.clockwise") {
                    Task { await refreshHome() }
                }
                .disabled(refreshingHome)
                .help("Refresh Spotlight and sync your profile")
            }
            #endif
            SettingsToolbarItem()
        }
        .task(id: "\(model.accountsRevision)|\(showHero)|\(visibleHeroes.map(\.id).joined(separator: ","))") {
            if showHero { await preloadSpotlight(visibleHeroes) }
        }
        #if os(macOS)
        .onAppear {
            let journal = TasteJournal.read(model.defaults)
            if journal.profile.scoredRounds >= 3 {
                tasteItems = model.defaults.load(TasteHomeShelf.Snapshot.self, key: TasteHomeShelf.cacheKey)?.items ?? []
            } else {
                tasteItems = []
            }
        }
        .task(id: [model.accountsRevision, model.tasteShelfRevision, refresh]) {
            await updateTasteShelf()
        }
        #endif
        .refreshable { await refreshHome() }
        .task(id: "\(model.accountsRevision)-\(model.addons.count)") {
            if rememberedLogos == nil { rememberedLogos = model.savedSpotlightLogos() }
            if heroInfoRevision != model.accountsRevision {
                heroInfo = [:]
                stage.ready = [:]
                preloadedSpotlight = []
                heroInfoRevision = model.accountsRevision
            }
            async let lists: Void = model.refreshMDBListLists()
            async let traktLists: Void = model.refreshTraktLists()
            await loadHero()
            // Trakt may know of titles watched elsewhere since.
            let known = model.watchedHistory.traktActivity
            await model.refreshWatchedHistory()
            if model.watchedHistory.traktActivity != known { await loadHero() }
            await lists
            await traktLists
        }
    }

    private func refreshHome() async {
        guard !refreshingHome else { return }
        refreshingHome = true
        spotlightRequest += 1  // Retire any passive load before starting a manual refresh.
        defer { refreshingHome = false }

        // Reuse the normal sync queue. Offline edits stay local and remain eligible for retry.
        if sync.isConnected { await sync.requestProfileSync() }
        guard !Task.isCancelled else { return }
        async let lists: Void = model.refreshMDBListLists()
        async let traktLists: Void = model.refreshTraktLists()
        await model.refreshWatchedHistory(force: true)
        guard !Task.isCancelled else { return }
        await loadHero(fresh: true)
        await lists
        await traktLists
        if !Task.isCancelled {
            refresh += 1
        }
    }

    #if os(macOS)
    private func updateTasteShelf() async {
        let force = refresh != lastTasteManualRefresh
        guard let items = await TasteHomeShelf.load(model, spotlight: heroes, force: force),
              !Task.isCancelled else { return }
        lastTasteManualRefresh = refresh
        // Changing cards in an existing row doesn't move anything below it.
        // Defer only a row insertion/removal that would move the page under the user.
        let wasVisible = tasteItems.count >= TasteShelfPicker.minimum
        let isVisible = items.count >= TasteShelfPicker.minimum
        if canShowNewTasteShelf || wasVisible == isVisible {
            if tasteItems != items { tasteItems = items }
            pendingTasteItems = nil
        } else {
            pendingTasteItems = items
        }
    }
    #endif

    private func openDetails(_ item: MediaItem, geometry: HeroGeometry, visibleRatings: HeroRatingsPresentation) {
        let handoff = heroInfo[item.id]?.detail.map { detail in
            var ready = stage.ready[item.id] ?? HeroHandoff.Ready()
            ready.ratings = stage.scores[model.ratingRequestKey(for: item.filled(from: detail.item))] ?? []
            return HeroHandoff(item: item, detail: detail, viewport: viewport, ready: ready,
                        geometry: geometry.relativeToArtwork(),
                        artSnapshot: HeroImageSnapshot.capture(item.backdropURL, preview: true),
                        logoSnapshot: HeroImageSnapshot.capture(detail.logoURL),
                        visibleRatings: visibleRatings)
        }
        // Keep the source layout intact so the destination starts from the visible card.
        let inPlace = !reduceMotion && handoff?.hasMeasuredViewport == true && geometry.isMeasured
            && (!visibleRatings.hasContent || !geometry.ratings.isEmpty)
        openSpotlightTitle(SpotlightTitleRoute(item: item, handoff: handoff, inPlace: inPlace))
    }

    /// Enrich only the settled page, sharing its ratings with the title page handoff.
    /// Background preparation is bounded and commits each page as soon as its backdrop,
    /// logo and scores are ready. Sharp backdrops and episode data stay on demand.
    private func preloadSpotlight(_ items: [MediaItem]) async {
        let revision = model.accountsRevision
        let tmdb = model.tmdb
        let model = model
        let remaining = items.filter { !preloadedSpotlight.contains($0.id) }
        for offset in stride(from: 0, to: remaining.count, by: 2) {
            guard !Task.isCancelled, revision == model.accountsRevision else { return }
            await withTaskGroup(of: (MediaItem, MediaDetail?, [Rating]).self) { group in
                for item in remaining.dropFirst(offset).prefix(2) {
                    let existing = heroInfo[item.id]?.detail
                    group.addTask(priority: .utility) { @MainActor in
                        async let backdrop: Void = Self.warmSpotlightImage(TMDBArtworkRendition.spotlightPreview(item.backdropURL))
                        var detail = existing
                        if detail == nil, let id = item.tmdbID, tmdb.isConfigured, !Task.isCancelled {
                            detail = try? await tmdb.detail(kind: item.kind, tmdbID: id)
                        }
                        let full = detail.map { item.filled(from: $0.item) } ?? item
                        async let logo: Void = Self.warmSpotlightImage(detail?.logoURL)
                        let scores = Task.isCancelled ? [] : await model.ratingCandidates(for: full)
                        _ = await (backdrop, logo)
                        return (item, detail, scores)
                    }
                }
                for await (item, detail, scores) in group {
                    guard !Task.isCancelled, revision == model.accountsRevision else { group.cancelAll(); return }
                    if heroInfo[item.id]?.detail == nil { heroInfo[item.id] = HeroInfo(detail: detail) }
                    let full = detail.map { item.filled(from: $0.item) } ?? item
                    model.rememberDetailHeader(item, detail: detail, scores: scores.isEmpty ? nil : scores)
                    stage.store(scores, for: model.ratingRequestKey(for: full))
                    preloadedSpotlight.insert(item.id)
                }
            }
        }
    }

    private static func warmSpotlightImage(_ url: URL?) async {
        guard let url, !Task.isCancelled else { return }
        _ = await HeroImageStore.shared.load(url, priority: .utility)
    }

    private func prepareDetails(_ item: MediaItem) async {
        let revision = model.accountsRevision
        let tmdb = model.tmdb
        if heroInfo[item.id] == nil, let id = item.tmdbID, tmdb.isConfigured,
           let detail = try? await tmdb.detail(kind: item.kind, tmdbID: id) {
            guard !Task.isCancelled, revision == model.accountsRevision else { return }
            heroInfo[item.id] = HeroInfo(detail: detail)
            if let logo = detail.logoURL {
                rememberedLogos = model.rememberSpotlightLogo(logo, for: item)
            }
        }
        guard !Task.isCancelled, revision == model.accountsRevision else { return }
        let detail = heroInfo[item.id]?.detail
        let full = detail.map { item.filled(from: $0.item) } ?? item
        let key = model.ratingRequestKey(for: full)
        async let prepared: Void = prepareEpisodes(for: item, full: full, detail: detail)
        if stage.scores[key] == nil {
            let ratings = await model.ratingCandidates(for: full)
            if !Task.isCancelled, key == model.ratingRequestKey(for: full) {
                stage.store(ratings, for: key)
            }
        }
        await prepared
    }

    private func prepareEpisodes(for item: MediaItem, full: MediaItem, detail: MediaDetail?) async {
        guard stage.ready[item.id] == nil, let detail, full.kind == .series else { return }
        var found = HeroHandoff.Ready()
        let regular = detail.seasons.map(\.number)
        let next = model.nextUp(of: full, seasons: detail.seasons)?.season
        found.season = next.flatMap { regular.contains($0) ? $0 : nil } ?? regular.first ?? 1
        found.episodes = await model.episodes(of: full, season: found.season) ?? []
        if !Task.isCancelled { stage.ready[item.id] = found }
    }

    @ViewBuilder
    private var editButton: some View {
        #if os(macOS)
        Button("Edit Home", systemImage: "slider.horizontal.3") { editing = true }
            .sheet(isPresented: $editing) { HomeEditorSheet().environment(model) }
        #else
        NavigationLink(value: AppPage.homeEditor) {
            Label("Edit Home", systemImage: "slider.horizontal.3")
        }
        #endif
    }

    /// Featured titles: this week's trending with artwork when TMDB is set up (leaving out today's
    /// Top 10, so the carousel and that row show different titles), else the first addon catalog.
    private func loadHero(fresh: Bool = false) async {
        guard fresh || !refreshingHome else { return }
        spotlightRequest += 1
        let request = spotlightRequest
        let tmdb = model.tmdb
        let revision = model.accountsRevision
        func isCurrent() -> Bool {
            !Task.isCancelled && model.accountsRevision == revision && request == spotlightRequest
        }
        var chosen: [MediaItem] = []
        var complete = false
        if tmdb.isConfigured {
            async let first = try? tmdb.trendingThisWeek(fresh: fresh)
            async let today = try? tmdb.trendingToday(fresh: fresh)
            let daily = await today
            var seen = Set((daily ?? []).prefix(10).map(\.id))
            complete = daily != nil
            for page in 1...3 {
                guard isCurrent() else { return }
                let items = page == 1 ? await first : try? await tmdb.trendingThisWeek(page: page, fresh: fresh)
                guard let items else { complete = false; continue }
                let candidates = items.filter { $0.backdropURL != nil && seen.insert($0.id).inserted }
                chosen += await eligibleSpotlight(from: candidates, limit: 10 - chosen.count)
                if chosen.count == 10 { break }
            }
        } else if let first = model.browsableCatalogs.first {
            if let metas = try? await model.addonClient.catalog(from: first.addon, catalog: first.catalog,
                                                              genre: first.catalog.requiredGenre, fresh: fresh) {
                complete = true
                chosen = await eligibleSpotlight(from: metas.map(\.mediaItem).filter { $0.backdropURL != nil }, limit: 10)
            }
        } else {
            complete = true
        }
        guard isCurrent() else { return }
        let cached = heroes.isEmpty && !didResolveSpotlight && tmdb.isConfigured
            ? model.savedPublicSpotlight() : heroes
        if !chosen.isEmpty {
            var next = chosen
            let current = cached.isEmpty ? nil : cached[SpotlightCursor.index(spotlightCursor.offset, count: cached.count)]
            // Don't swap the first frame out from under a warm launch just because the
            // chart changed. A manual pull can replace a title that is no longer listed.
            if !fresh, tmdb.isConfigured, let current, current.tmdbID != nil,
               current.backdropURL?.host == "image.tmdb.org",
               (current.kind != .movie || !model.isMovieWatched(current)),
               !next.contains(where: { $0.id == current.id }) {
                next = [current] + Array(next.prefix(9))
            }
            // Publish one set, not changing page counts. Rebase around its visible title.
            let cursor = SpotlightCursor(offset: spotlightCursor.offset, titleID: current?.id ?? spotlightCursor.titleID)
            heroes = cursor.align(next)
            #if os(macOS)
            model.widgetSpotlight = (revision, heroes)
            #endif
            didResolveSpotlight = true
            if complete && tmdb.isConfigured { model.savePublicSpotlight(chosen) }
        } else if cached.isEmpty || (!tmdb.isConfigured && model.browsableCatalogs.isEmpty) || (fresh && complete) {
            heroes = []
            #if os(macOS)
            model.widgetSpotlight = (revision, [])
            #endif
            didResolveSpotlight = true
            if fresh && complete && tmdb.isConfigured { model.savePublicSpotlight([]) }
        }
    }

    private static func loadSpotlightCatalog(_ client: TMDBClient, page: Int) async -> [MediaItem]? {
        do { return try await client.trendingThisWeek(page: page) }
        catch {
            if !Task.isCancelled {
                Log.error("Spotlight catalog page \(page): \(Log.diagnosticCode(error))", "home")
            }
            return nil
        }
    }

    /// Keep rank order, but don't wait on one watched show's episode lookup before starting the next.
    private func eligibleSpotlight(from candidates: [MediaItem], limit: Int) async -> [MediaItem] {
        guard limit > 0 else { return [] }
        let model = model
        var result: [MediaItem] = []
        for offset in stride(from: 0, to: candidates.count, by: 4) {
            guard !Task.isCancelled else { break }
            let batch = candidates.dropFirst(offset).prefix(4)
            let eligible = await withTaskGroup(of: (Int, MediaItem?).self) { group in
                for (index, item) in batch.enumerated() {
                    group.addTask { @MainActor in
                        (index, await model.isCaughtUp(item) ? nil : item)
                    }
                }
                var byRank: [(Int, MediaItem)] = []
                for await (index, item) in group {
                    if let item { byRank.append((index, item)) }
                }
                return byRank.sorted { $0.0 < $1.0 }.map { $0.1 }
            }
            result += eligible.prefix(limit - result.count)
            if result.count >= limit { break }
        }
        return result
    }
}

/// What the title card shows besides the item itself, looked up once per hero.
struct HeroInfo: Hashable {
    var detail: MediaDetail?
    var logoURL: URL? { detail?.logoURL }
}

/// What the spotlight's pages share with Home without Home having to be drawn again.
@MainActor @Observable
final class HeroStage {
    /// Back from a page: the title card starts where the page left it.
    @ObservationIgnored var ready: [String: HeroHandoff.Ready] = [:]
    private(set) var scores: [String: [Rating]] = [:]
    @ObservationIgnored private var scoreKeys: [String] = []

    func store(_ ratings: [Rating], for key: String) {
        if scores[key] == nil {
            scoreKeys.append(key)
            if scoreKeys.count > 32 { scores.removeValue(forKey: scoreKeys.removeFirst()) }
        }
        scores[key] = ratings
    }
}

/// Frames of the actual visible Spotlight content, measured in window coordinates.
struct HeroGeometry {
    var art = CGRect.zero
    var logo = CGRect.zero
    var facts = CGRect.zero
    var ratings = CGRect.zero
    var overview = CGRect.zero
    var actions = CGRect.zero

    var isMeasured: Bool { !art.isEmpty && !logo.isEmpty && !facts.isEmpty && !actions.isEmpty }

    func inHeader(at origin: CGPoint) -> Self {
        var result = self
        result.art = art.offsetBy(dx: -origin.x, dy: -origin.y)
        return result
    }

    func relativeToArtwork() -> Self {
        var result = self
        result.logo = logo.offsetBy(dx: -art.minX, dy: -art.minY)
        result.facts = facts.offsetBy(dx: -art.minX, dy: -art.minY)
        if !ratings.isEmpty { result.ratings = ratings.offsetBy(dx: -art.minX, dy: -art.minY) }
        result.overview = overview.offsetBy(dx: -art.minX, dy: -art.minY)
        result.actions = actions.offsetBy(dx: -art.minX, dy: -art.minY)
        return result
    }
}

/// What the spotlight hands to the page it opens: the title as drawn, and the window's size.
struct HeroHandoff {
    var item: MediaItem
    var detail: MediaDetail
    var viewport: CGSize
    var ready: Ready?
    var geometry: HeroGeometry? = nil
    var artSnapshot: HeroImageSnapshot? = nil
    var logoSnapshot: HeroImageSnapshot? = nil
    var visibleRatings: HeroRatingsPresentation? = nil

    var hasMeasuredViewport: Bool { viewport.width > 0 && viewport.height > 0 }

    /// Looked up while the title was in view.
    struct Ready {
        var ratings: [Rating] = []
        var season = 1
        var episodes: [Episode] = []
    }

}

/// Full-bleed spotlight in the style of the TV app: the artwork fills the width, the title card
/// sits in the lower left, and the next row peeks in underneath.
private struct HeroCarousel: View {
    let items: [MediaItem]
    let info: [String: HeroInfo]
    let warmed: Set<String>
    let logos: [String: URL]
    let height: CGFloat
    let width: CGFloat
    let stage: HeroStage
    @Binding var cursor: SpotlightCursor
    let open: (MediaItem, HeroGeometry, HeroRatingsPresentation) -> Void
    let shown: (MediaItem) async -> Void
    @Environment(AppModel.self) private var model
    /// Counts on past the last title and back before the first, so the titles go round for ever.
    @State private var page = Self.start
    #if os(macOS)
    private static let start = 0
    #else
    /// The scroll view needs real pages: enough of them, starting in the middle.
    private static let start = 500
    @State private var scrolled: Int? = Self.start
    #endif

    /// Changes with the title or account, not the metadata the task publishes.
    private var currentCursor: SpotlightCursor {
        SpotlightCursor(offset: page - Self.start, titleID: items.isEmpty ? nil : items[position(page)].id)
    }

    /// Changes with the title in view or provider setup, not with the metadata the task publishes.
    private var shownKey: String {
        guard !items.isEmpty else { return "" }
        let item = items[position(page)]
        return "\(item.id)|\(model.accountsRevision)|\(model.ratingRequestKey(for: item))"
    }

    var body: some View {
        pager
            .frame(height: height + HeroPage.overlap)
            .onChange(of: currentCursor, initial: true) { _, value in cursor = value }
            .task(id: shownKey) {
                try? await Task.sleep(for: .milliseconds(120))
                if !Task.isCancelled, !items.isEmpty { await shown(items[position(page)]) }
            }
            .overlay(alignment: .bottom) {
                // Small page dots on a glass capsule, as in the TV app.
                HStack(spacing: 6) {
                    ForEach(items.indices, id: \.self) { index in
                        let current = index == position(page)
                        Capsule()
                            .fill(current ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                            .frame(width: current ? 12 : 5, height: 5)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
                .animation(.snappy, value: page)
                .padding(.bottom, 20 + HeroPage.overlap)
                .accessibilityHidden(true)
            }
            // Keeps the title's buttons reachable one by one, beside the swipe between titles.
            .accessibilityElement(children: .contain)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: show(page + 1)
                case .decrement: show(page - 1)
                @unknown default: break
                }
            }
    }

    private func show(_ target: Int) {
        page = target
        #if !os(macOS)
        withAnimation(.snappy) { scrolled = target }
        #endif
    }

    private func position(_ page: Int) -> Int {
        guard !items.isEmpty else { return 0 }
        return SpotlightCursor.index(page - Self.start, count: items.count)
    }

    private func scoreKey(_ item: MediaItem) -> String {
        let full = info[item.id]?.detail.map { item.filled(from: $0.item) } ?? item
        return model.ratingRequestKey(for: full)
    }

    private func heroPage(_ number: Int) -> some View {
        let item = items[position(number)]
        return HeroPage(item: item, info: info[item.id] ?? HeroInfo(), cachedLogo: logos[item.id], ratings: stage.scores[scoreKey(item)] ?? [], warmed: warmed.contains(item.id), height: height, width: width) { open(item, $0, $1) }
    }

    @ViewBuilder
    private var pager: some View {
        #if os(macOS)
        SnapPager(axis: .horizontal, index: $page, swipeHeight: height,
                  isActive: model.nowPlaying == nil && model.preparingPlayback == nil, reach: 2,
                  content: [AnyHashable(items), AnyHashable(info), AnyHashable(logos), AnyHashable(warmed), AnyHashable(model.preferences.syncedRatings), AnyHashable(items.map { stage.scores[scoreKey($0)] }), AnyHashable(height), AnyHashable(width)]) { heroPage($0) }
        #else
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(0...Self.start * 2, id: \.self) { number in
                    heroPage(number).containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        // Exactly one page a swipe, however hard.
        .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
        // Match the scroll binding on first layout: one center page, with the
        // same number of virtual pages either side, instead of briefly showing page zero.
        .defaultScrollAnchor(.center, for: .initialOffset)
        .scrollPosition(id: $scrolled)
        .onChange(of: scrolled) { _, now in if let now { page = now } }
        // Edge to edge in landscape too: pages are sized to the full width, not the width
        // between the notch and the home indicator, so the next page never peeks in.
        .ignoresSafeArea(edges: .horizontal)
        #endif
    }
}

struct HeroPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.play) private var play
    let item: MediaItem
    let info: HeroInfo
    var cachedLogo: URL? = nil
    let ratings: [Rating]
    let warmed: Bool
    let height: CGFloat
    let width: CGFloat
    let open: (HeroGeometry, HeroRatingsPresentation) -> Void
    @State private var geometry = HeroGeometry()
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.isCompactWidth) private var isCompact
    @State private var sourceTarget: SourceTarget?
    @State private var pendingPlayback: PlaybackRequest?
    @State private var startingPlay = false

    /// How far the artwork carries on behind the first row before it fades out.
    static var overlap: CGFloat {
        #if os(macOS)
        return 260
        #else
        return 200
        #endif
    }

    /// Most of the visible height, so only the top of the first row shows below the title card;
    /// it grows and shrinks with the window.
    static func height(forViewport viewport: CGFloat) -> CGFloat {
        #if os(macOS)
        let fallback: CGFloat = 560
        #else
        let fallback: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 720 : 640
        #endif
        guard viewport > 0 else { return fallback }
        return max(460, (viewport * 0.8).rounded())
    }

    /// On an upright iPhone the title card is centred under the art, as on the title's page.
    private var centered: Bool { isCompact && verticalSize != .compact }

    private var visibleRatings: HeroRatingsPresentation {
        let displayed = model.displayedRatings(ratings, catalogScore: info.detail?.item.rating ?? item.rating)
        if !displayed.isEmpty { return .scores(displayed) }
        return !warmed && model.hasRatingProvider && model.preferences.syncedRatings.expectsExternalRatings
            ? .placeholder : .none
    }

    private func openDetails() { open(geometry, visibleRatings) }

    var body: some View {
        let scale = HeroScale.factor(for: CGSize(width: width, height: height / 0.8))
        let centered = centered
        ZStack(alignment: .bottomLeading) {
            HeroArt(url: item.backdropURL, spotlightPreviewURL: TMDBArtworkRendition.spotlightPreview(item.backdropURL))
                .frame(maxWidth: .infinity)
                .frame(height: height + Self.overlap)
                .clipped()
                #if os(iOS)
                .backgroundExtensionEffect()
                #endif
            // Darken the left, where the title card sits, then fade into the page below (on top,
            // so the bottom edge matches the page exactly).
            HeroArtworkContrast()
            // A click on the art opens the title too, down to where the first row lies over it.
            VStack(spacing: 0) {
                Color.clear.contentShape(.rect).onTapGesture(perform: openDetails)
                    .titleContextMenu(for: item, detail: info.detail) { TitleContextMenu(item: item) }
                Color.clear.frame(height: Self.overlap).allowsHitTesting(false)
            }
            .accessibilityHidden(true)
            VStack(alignment: centered ? .center : .leading, spacing: 10 * scale) {
                HeroLogo(url: info.logoURL ?? cachedLogo, title: item.title, centered: centered,
                         showsLoadingPlaceholder: !warmed && ((info.detail == nil && model.hasTMDB) || info.logoURL != nil))
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { geometry.logo = $0 }
                HeroFacts(item: item, detail: info.detail)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { geometry.facts = $0 }
                if visibleRatings.hasContent {
                    HeroRatingsLine(presentation: visibleRatings)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { geometry.ratings = $0 }
                } else {
                    Color.clear.frame(width: 1, height: 18 * scale).accessibilityHidden(true)
                }
                if !item.overview.isEmpty {
                    Text(item.overview)
                        .heroFont(.subheadline)
                        .foregroundStyle(.white.opacity(0.86))
                        .lineLimit(3)
                        .multilineTextAlignment(centered ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .heroFrame(maxWidth: 560, alignment: centered ? .center : .leading)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { geometry.overview = $0 }
                }
                GlassEffectContainer(spacing: 10 * scale) {
                    HStack(spacing: 10 * scale) {
                        Button { playItem() } label: {
                            Label("Play", systemImage: "play.fill")
                                .heroFont(.headline)
                                .heroPlayLabel()
                        }
                        .heroPlayStyle()
                        // Plain Liquid Glass circles, untinted, like the TV app's.
                        Button { model.toggleWatchlist(item) } label: {
                            HeroIcon(systemName: model.isOnWatchlist(item) ? "checkmark" : "plus")
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel(model.isOnWatchlist(item) ? "Remove from Watchlist" : "Add to Watchlist")
                        Button(action: openDetails) {
                            HeroIcon(systemName: "info")
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("Details")
                    }
                }
                .controlSize(.large)
                .padding(.top, 6 * scale)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { geometry.actions = $0 }
            }
            .heroScaled(scale)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            // The page runs under the notch in landscape; keep the text clear of it.
            .padding(.leading, verticalSize == .compact ? 72 : Theme.gutter + (centered ? 0 : 12))
            .padding(.trailing, Theme.gutter)
            .padding(.bottom, 56 + Self.overlap)
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { geometry.art = $0 }
        .sheet(item: $sourceTarget, onDismiss: startPendingPlayback) { target in
            SourcesView(target: target) { pendingPlayback = $0 }
                .environment(model)
        }
    }

    /// The same as Play on the title's page: the Play setting, and for a show the next episode.
    private func playItem() {
        guard !startingPlay else { return }
        startingPlay = true
        Task {
            defer { startingPlay = false }
            // Spotlight titles come from a list: their page's details add the IMDb id and seasons.
            var full = item, seasons: [SeasonSummary] = [], logo = info.logoURL
            if let id = item.tmdbID, model.tmdb.isConfigured,
               let detail = try? await model.tmdb.detail(kind: item.kind, tmdbID: id) {
                full = item.filled(from: detail.item)
                seasons = detail.seasons
                logo = logo ?? detail.logoURL
            }
            var target = SourceTarget(item: full)
            if full.kind == .series {
                let selection = model.seriesPlayback(of: full, seasons: seasons)
                let episode = selection.target
                target.season = episode.season
                target.episode = episode.episode
                if case .resume = selection { target.episodeTitle = model.resumeEntry(for: full)?.episodeTitle }
            }
            model.startPlayback(target, logoURL: logo, play: play) { target, _ in sourceTarget = target }
        }
    }

    private func startPendingPlayback() {
        guard let request = pendingPlayback else { return }
        pendingPlayback = nil
        play?.callAsFunction(request)
    }
}

/// Shared by the spotlight and title page so facts, certification and fallback match.
struct HeroFacts: View {
    let item: MediaItem
    let detail: MediaDetail?
    @Environment(\.heroScale) private var scale

    var body: some View {
        let title = detail.map { item.filled(from: $0.item) } ?? item
        HStack(spacing: 6 * scale) {
            Text(facts(for: title)).contentTransition(.identity)
            if let certification = detail?.certification, !certification.isEmpty {
                CertificationBadge(text: certification)
            }
        }
        .heroFont(.subheadline, .medium)
        .lineLimit(1)
    }

    private func facts(for title: MediaItem) -> String {
        var parts = [title.kind == .movie ? "Movie" : "TV Show"]
        parts += (detail?.genres ?? []).prefix(2)
        if let year = title.year { parts.append(String(year)) }
        if title.kind == .series, let seasons = detail?.seasons.count, seasons > 0 {
            parts.append(seasons == 1 ? "1 Season" : "\(seasons) Seasons")
        } else if let runtime = Format.runtime(detail?.runtimeMinutes) {
            parts.append(runtime)
        }
        if title.kind == .series, let status = detail?.status, status == "Ended" || status == "Canceled" {
            parts.append(status)
        }
        return parts.joined(separator: " · ")
    }
}

private struct GetStartedCard: View {
    var error: String? = nil

    var body: some View {
        ContentUnavailableView {
            Label("Set up Nextup", systemImage: "sparkles")
        } description: {
            #if os(macOS)
            Text(error ?? "Connect TMDB or add a catalog to fill your Home and Discover.")
            #else
            Text(error ?? "Add a TMDB token for Home rows and search, install addons for catalogs and streams, and connect a debrid service to play.")
            #endif
        } actions: {
            #if os(macOS)
            OpenSettingsButton { Text("Open Settings") }.buttonStyle(.glassProminent)
            #else
            SettingsButton()
            #endif
        }
    }
}

#if !os(macOS)
private struct SettingsButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Button("Open Settings") { model.showingSettings = true }
    }
}
#endif

/// Keep the same Spotlight footprint until a title or a confirmed empty response arrives.
private struct SpotlightLoading: View {
    @Environment(\.isCompactWidth) private var isCompact
    @Environment(\.verticalSizeClass) private var verticalSize
    let height: CGFloat

    var body: some View {
        let centered = isCompact && verticalSize != .compact
        ZStack(alignment: .bottom) {
            ArtworkPlaceholder()
            LinearGradient(colors: [.clear, Theme.background], startPoint: .center, endPoint: .bottom)
            VStack(alignment: centered ? .center : .leading, spacing: 10) {
                Text("Spotlight title").font(.largeTitle.bold())
                Text("Year   •   Genre").font(.subheadline)
                Text("Play title").font(.headline).padding(.top, 6)
            }
            .redacted(reason: .placeholder)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            .padding(.leading, verticalSize == .compact ? 72 : Theme.gutter)
            .padding(.trailing, Theme.gutter)
            .padding(.bottom, 56 + HeroPage.overlap)
        }
        .frame(height: height + HeroPage.overlap)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The page's column. On the Mac a LazyVStack whose first children are empty rows lays out
/// nothing at all (Home came up blank), so it uses a plain VStack there; Home has few rows.
private struct HomeStack<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) { content }
        #else
        LazyVStack(alignment: .leading, spacing: 0) { content }
        #endif
    }
}
