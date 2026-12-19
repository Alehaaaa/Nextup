import SwiftUI
import NextupKit

/// One detail page for every title, whatever catalog it came from. The page's blocks live in
/// extensions beside this file: +Header (artwork, logo, facts, synopsis), +Actions (Play, Watchlist,
/// Download) and +Episodes (downloaded and season rails); CastRail, EpisodeCard and TitleSections
/// hold the pieces that need no page state.
struct TitleDetailView: View {
    // Internal rather than private: the page's extensions in the files beside this one use them.
    @Environment(AppModel.self) var model
    @State var item: MediaItem
    @State var detail: MediaDetail?
    @State var addonEpisodes: [Episode] = []
    @State var season: Int = 1
    @State var didResolveInitialSeason = false
    let focusedEpisode: Episode?
    let prefersFocusedPlayback: Bool
    @State private var didFocusEpisodeRail = false
    private enum FocusAnchor: Hashable { case episodeRail }
    @State var seasonEpisodes: [SeasonEpisodeKey: [Episode]] = [:]
    @State var failedEpisodeRequest: SeasonEpisodeKey?
    @State var episodeLoadAttempt = 0
    @State var didChooseSeason = false
    /// A separate scroll target: moving the season rail never changes the selected season.
    @State var seasonPickerScroll: Int?
    /// The episode the rail is scrolled to: the next one to watch when the page opens.
    @State var episodeScroll: String?
    /// Episodes whose spoilers were shown with Show Spoilers, by "S1E2", for as long as the page is open.
    @State var revealedSpoilers: Set<String> = []
    @State var sourceTarget: SourceTarget?
    @State var episodeDetailsTarget: Episode?
    @State var pendingPlayback: PlaybackRequest?
    @State var downloadMessage: String?
    @Environment(\.play) var play
    @Environment(\.isCompactWidth) var isCompact
    @Environment(\.verticalSizeClass) var detailVerticalSize
    @State var headerLookupFinished = false
    var expectsHeaderMetadata: Bool {
        !headerLookupFinished && detail == nil && model.tmdb.isConfigured
            && (item.tmdbID != nil || item.imdbID != nil)
    }
    @State var error: String?
    @State var overviewExpanded = false
    @State var collection: CollectionDetail?
    @State var providers: WatchProviders?
    @State var loadingTrailer = false
    @State var trailerMessage: String?
    @State var ratings: [Rating] = []
    @State var ratingsLoading = true
    @State var confirmingDeleteDownload = false
    /// Episode details for downloaded episodes in other seasons, by "S1E2".
    @State var downloadedEpisodeInfo: [String: Episode] = [:]
    /// The visible height, so the header art fills most of the window and grows with it.
    @State var viewportHeight: CGFloat = 0
    @State var viewportWidth: CGFloat = 0

    /// Opened from the spotlight and still drawn like it; the rest of the page comes in from here.
    @State var arriving = false
    var spotlightHandoff: HeroHandoff?
    @State var spotlightTransitionComplete = true
    @State var spotlightProgress: CGFloat = 1
    /// The source viewport stays authoritative until the hero switches to detail layout.
    private var handoffViewport: CGSize?
    var headerViewport: CGSize {
        if arriving, let handoffViewport { return handoffViewport }
        return CGSize(width: viewportWidth, height: viewportHeight)
    }
    /// Keep the art we zoomed from unless details supply a sharper version of the same image.
    @State private var arrivedWith: URL?

    init(item: MediaItem, handoff: HeroHandoff? = nil,
         animateHandoff: Bool = true, matchedArtwork: URL? = nil, focusedEpisode: Episode? = nil,
         prefersFocusedPlayback: Bool = false, seed: DetailHeaderSeed? = nil) {
        self.focusedEpisode = focusedEpisode
        self.prefersFocusedPlayback = prefersFocusedPlayback
        if let focusedEpisode {
            _season = State(initialValue: focusedEpisode.season)
            _didResolveInitialSeason = State(initialValue: true)
            _episodeScroll = State(initialValue: focusedEpisode.id)
        }
        _arrivedWith = State(initialValue: matchedArtwork)
        if let scores = seed?.ratings {
            _ratings = State(initialValue: scores)
            _ratingsLoading = State(initialValue: false)
        }
        guard let handoff, handoff.item == item else {
            _item = State(initialValue: seed?.detail.map { item.filled(from: $0.item) } ?? item)
            _detail = State(initialValue: seed?.detail)
            return
        }
        var seeded = item.filled(from: handoff.detail.item)
        if let matchedArtwork { seeded.backdropURL = matchedArtwork }
        _item = State(initialValue: seeded)
        _detail = State(initialValue: handoff.detail)
        _viewportHeight = State(initialValue: handoff.viewport.height)
        _viewportWidth = State(initialValue: handoff.viewport.width)
        if animateHandoff && handoff.hasMeasuredViewport && handoff.geometry?.isMeasured == true {
            spotlightHandoff = handoff
            _arriving = State(initialValue: true)
            _spotlightProgress = State(initialValue: 0)
            _spotlightTransitionComplete = State(initialValue: false)
        }
        handoffViewport = handoff.hasMeasuredViewport ? handoff.viewport : nil
        if let ready = handoff.ready {
            if !ready.ratings.isEmpty || seed?.ratings == nil {
                _ratings = State(initialValue: ready.ratings)
                if !ready.ratings.isEmpty { _ratingsLoading = State(initialValue: false) }
            }
            if focusedEpisode == nil { _season = State(initialValue: ready.season) }
            if let tmdbID = seeded.tmdbID, !handoff.detail.seasons.isEmpty, !ready.episodes.isEmpty {
                _seasonEpisodes = State(initialValue: [SeasonEpisodeKey(tmdbID: tmdbID, season: ready.season): ready.episodes])
            }
        }
        _arrivedWith = State(initialValue: matchedArtwork ?? (animateHandoff ? item.backdropURL : nil))
    }

    private var spotlightRatingsPhase: String {
        spotlightTransitionComplete ? "|ready" : "|waiting"
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                        .padding(.bottom, -headerOverlap)
                    Group {
                    if let downloadMessage {
                        Text(downloadMessage).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary).padding(.horizontal, Theme.gutter)
                    }
                    if item.kind == .series {
                        downloadedSection
                        if didResolveInitialSeason {
                            episodesSection.id(FocusAnchor.episodeRail)
                        } else {
                            LoadingCardRail(width: isCompact ? 260 : 300, aspect: Theme.wideAspect,
                                            descriptionLines: 4, spacing: 20)
                                .accessibilityHidden(true)
                        }
                    }
                    if let detail, !(detail.cast.isEmpty && detail.creatorRefs.isEmpty) { CastRail(detail: detail, kind: item.kind) }
                    if let collection, collection.parts.count > 1 {
                        PosterRail(title: collection.ref.name, items: collection.parts, seeAll: .collection(collection.ref)) { part in
                            NavigationLink(value: part) { PosterCard(item: part, caption: part.year.map(String.init)) }
                                .buttonStyle(.plain)
                                .titleContextMenu(for: part) { TitleContextMenu(item: part) }
                        }
                    }
                    if let providers, !providers.isEmpty {
                        WhereToWatchSection(providers: providers).padding(.horizontal, Theme.gutter)
                    }
                    if let detail { AboutTitleSection(item: item, detail: detail).padding(.horizontal, Theme.gutter) }
                    if let similar = detail?.similar, !similar.isEmpty {
                        PosterRail(title: "More Like This", items: similar) { other in
                            NavigationLink(value: other) { PosterCard(item: other) }.buttonStyle(.plain)
                                .titleContextMenu(for: other) { TitleContextMenu(item: other) }
                        }
                    }
                    }
                    .opacity(arriving ? 0 : 1)
                    .animation(.easeOut(duration: 0.16), value: arriving)
                    .offset(y: arriving ? 44 : 0)
                    .allowsHitTesting(spotlightTransitionComplete)
                    .accessibilityHidden(!spotlightTransitionComplete)
                }
                .padding(.bottom, 40)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .ignoresSafeArea(edges: .top)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) {
                viewportHeight = $0.height
                viewportWidth = $0.width
            }
            .task(id: viewportHeight > 0) {
                guard focusedEpisode != nil, viewportHeight > 0, !didFocusEpisodeRail else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                didFocusEpisodeRail = true
                proxy.scrollTo(FocusAnchor.episodeRail, anchor: .top)
            }
        }
        #if os(macOS)
        // The art runs up under the tabs, as in the TV app.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #endif
        .navigationTitle(item.title)
        .inlineTitle()
        #if os(iOS)
        .toolbar(removing: .title)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) { moreMenu }
        }
        .task {
            guard spotlightHandoff != nil, !spotlightTransitionComplete else { return }
            // Give the unanimated navigation push a rendered source frame before revealing detail.
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            // The art, logo and control row keep their identity while the header reflows.
            withAnimation(.easeInOut(duration: 0.28), completionCriteria: .removed) {
                arriving = false
                spotlightProgress = 1
            } completion: {
                spotlightTransitionComplete = true
            }
        }
        .task(id: spotlightTransitionComplete) {
            if spotlightTransitionComplete { await load() }
        }
        // The bookmark also shows titles on Trakt's, Simkl's or MDBList's watchlist.
        .task(id: model.accountsRevision) { await model.refreshRemoteWatchlists() }
        .task(id: downloadedSeasonsKey) { await loadDownloadedEpisodeInfo() }
        .task(id: ratingsKey + spotlightRatingsPhase) {
            guard spotlightTransitionComplete else { return }
            let requested = item
            let revision = model.accountsRevision
            let found = model.cachedDetailHeader(requested)?.ratings ?? []
            let scores = found.isEmpty ? await model.ratingCandidates(for: requested) : found
            guard !Task.isCancelled, revision == model.accountsRevision else { return }
            if requested.imdbID != nil || !model.hasRatingProvider {
                model.rememberDetailHeader(requested, detail: detail, scores: scores.isEmpty ? nil : scores)
            }
            // No slide-in for late scores: replace the reserved row in place.
            withTransaction(Transaction(animation: nil)) {
                ratings = scores
                if requested.imdbID != nil || headerLookupFinished || !expectsHeaderMetadata { ratingsLoading = false }
            }
        }
        .overlay {
            if loadingTrailer { ProgressView("Loading trailer…").padding().glassEffect(in: .rect(cornerRadius: Theme.corner)) }
        }
        .alert("No Trailer", isPresented: Binding(get: { trailerMessage != nil }, set: { if !$0 { trailerMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(trailerMessage ?? "")
        }
        .sheet(item: $episodeDetailsTarget) { episode in
            EpisodeDetailsSheet(episode: episodeDetailsMetadata(for: episode),
                                showTitle: item.title,
                                showBackdropURL: item.backdropURL,
                                hidesSpoilers: hidesSpoilers(episode))
                .id(episode.id)
        }
        .sheet(item: $sourceTarget, onDismiss: startPendingPlayback) { target in
            SourcesView(target: target) { pendingPlayback = $0 }
                .environment(model)
        }
    }

    /// Plays the trailer in the app's player (it was looked up when the page opened, so this is instant).
    func playTrailer() {
        guard !loadingTrailer else { return }
        loadingTrailer = true
        Task {
            defer { loadingTrailer = false }
            if let request = await model.trailerRequest(item: item, youTubeKey: detail?.trailerYouTubeKey,
                                                       imdbID: item.imdbID ?? detail?.item.imdbID) {
                play?.callAsFunction(request)
            } else {
                trailerMessage = "The trailer couldn't be loaded right now."
            }
        }
    }

    var moreMenu: some View {
        Menu {
            if let imdb = item.imdbID, let url = URL(string: "https://www.imdb.com/title/\(imdb)/") {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                Link(destination: url) { Label("Open on IMDb", systemImage: "safari") }
            }
            Section {
                Button { sourceTarget = primaryTarget } label: { Label("Choose Source…", systemImage: "list.bullet") }
                if item.kind == .series {
                    Button { playRandom() } label: { Label("Play Random Episode", systemImage: "dice") }
                        .disabled(episodes.isEmpty)
                    AutoDownloadPicker(item: item)
                }
                Button { model.toggleFavorite(item) } label: {
                    model.isFavorite(item)
                        ? Label("Remove from Favorites", systemImage: "heart.slash")
                        : Label("Add to Favorites", systemImage: "heart")
                }
                if item.kind == .movie {
                    if model.isMovieWatched(item) {
                        Button { model.setWatched(false, item: item) } label: { Label("Mark as Unwatched", systemImage: "eye.slash") }
                    } else {
                        Button { model.markWatched(item) } label: { Label("Mark as Watched", systemImage: "checkmark.circle") }
                    }
                }
                if detail?.trailerYouTubeKey != nil || item.imdbID != nil {
                    Button { playTrailer() } label: { Label("Watch Trailer", systemImage: "film") }
                        .disabled(loadingTrailer)
                }
            }
            if model.hiddenResumeTitles().contains(where: { $0.isSameTitle(as: item) }) {
                Button { model.showResume(item) } label: {
                    Label("Show in Continue Watching", systemImage: "eye")
                }
            } else if resumeEntry != nil {
                Button { model.hideResume(item) } label: {
                    Label("Hide from Continue Watching", systemImage: "eye.slash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    var resumeEntry: WatchProgress? {
        model.resumeEntry(for: item)
    }

    /// The episode Play starts: this device's Continue Watching, or the one after the furthest
    /// episode in the watched history (Trakt included), whichever is further along.
    var seriesPlayback: SeriesPlaybackSelection {
        if let seasons = detail?.seasons, !seasons.isEmpty {
            return model.seriesPlayback(of: item, seasons: seasons)
        }
        let catalog = Dictionary(grouping: addonEpisodes.filter { $0.season > 0 }, by: \.season)
            .map { SeasonSummary(number: $0.key, name: "", episodeCount: $0.value.map(\.number).max() ?? 0) }
        return model.seriesPlayback(of: item, seasons: catalog)
    }

    var nextUp: (season: Int, episode: Int, resume: Bool)? {
        item.kind == .series ? seriesPlayback.continuation : nil
    }

    /// Changes when the title's IMDb id or the rating settings change, to reload the chips.
    var ratingsKey: String { model.ratingRequestKey(for: item) }

    var seasonNumbers: [Int] {
        var numbers = detail?.seasons.map(\.number) ?? []
        if numbers.isEmpty { numbers = Array(Set(addonEpisodes.map(\.season))).sorted() }
        if let focusedEpisode, !numbers.contains(focusedEpisode.season) {
            numbers.append(focusedEpisode.season)
            numbers.sort()
        }
        return numbers
    }

    /// The player opens after the sources sheet has gone, so two presentations never overlap.
    func startPendingPlayback() {
        guard let request = pendingPlayback else { return }
        pendingPlayback = nil
        play?.callAsFunction(request)
    }

    // MARK: Loading

    func load() async {
        error = nil
        let tmdb = model.tmdb
        let revision = model.accountsRevision
        let initialItem = item
        let clock = ContinuousClock.now
        let trace = Log.catalogTrace(kind: item.kind, tmdbID: item.tmdbID, imdbID: item.imdbID)
        Log.info("Title opened \(trace) header=\(detail == nil ? "cold" : "warm")", "details")
        do {
            if tmdb.isConfigured {
                if item.tmdbID == nil, let imdb = item.imdbID {
                    if item.simklAnimeID != nil {
                        // A shared TMDB record can point back to a different anime part.
                        // Only the reciprocal IMDb identity can authorize this alias.
                        if let found = try? await tmdb.find(imdbID: imdb), found.kind == item.kind,
                           let id = found.tmdbID,
                           (try? await tmdb.externalIMDbID(kind: item.kind, tmdbID: id)) == imdb {
                            item.tmdbID = id
                            if item.backdropURL == nil { item.backdropURL = found.backdropURL }
                        }
                    } else if let found = try await tmdb.find(imdbID: imdb) {
                        item.tmdbID = found.tmdbID
                        if item.backdropURL == nil { item.backdropURL = found.backdropURL }
                    }
                }
                if let id = item.tmdbID {
                    let loaded: MediaDetail
                    if let cached = detail, cached.item.tmdbID == id { loaded = cached }
                    else { loaded = try await tmdb.detail(kind: item.kind, tmdbID: id) }
                    guard !Task.isCancelled, revision == model.accountsRevision else { return }
                    detail = loaded
                    model.rememberDetailHeader(initialItem, detail: loaded, scores: nil)
                    let keepIMDb = item.imdbID
                    let keepSimklAnime = item.simklAnimeID
                    let priorOverview = item.overview
                    item = loaded.item
                    if item.overview.isEmpty { item.overview = priorOverview }
                    item.simklAnimeID = keepSimklAnime
                    if item.imdbID == nil || keepSimklAnime != nil { item.imdbID = keepIMDb }
                    if let arrivedWith,
                       item.backdropURL.map({ TMDBArtworkRendition.canUpgrade(arrivedWith, to: $0) }) != true {
                        item.backdropURL = arrivedWith
                    }
                    if !loaded.seasons.isEmpty { resolveInitialSeason() }
                    // Look the trailer up now, so Watch Trailer starts at once.
                    if let key = loaded.trailerYouTubeKey { YouTubePlayback.prefetch(key) }
                }
            }
            if item.kind == .series, detail?.seasons.isEmpty ?? true, let imdb = item.imdbID {
                let meta = try await model.addonClient.meta(from: model.addons, type: "series", id: imdb)
                addonEpisodes = meta?.episodes ?? []
            }
        } catch {
            guard !Task.isCancelled, revision == model.accountsRevision else { return }
            Log.error("Metadata failed \(trace): \(Log.diagnosticCode(error))", "details")
            self.error = error.localizedDescription
            let failure = error as NSError
            if !Task.isCancelled {
                Log.error("Title metadata failed (\(failure.domain) \(failure.code))", "detail")
            }
        }
        guard !Task.isCancelled, revision == model.accountsRevision else { return }
        if detail != nil || !addonEpisodes.isEmpty {
            Log.info("Title metadata ready (\(item.kind.rawValue); \(detail?.seasons.count ?? 0) seasons; \(addonEpisodes.count) addon episodes)", "detail")
        }
        headerLookupFinished = true
        if item.imdbID == nil { ratingsLoading = false }
        let took = clock.duration(to: .now)
        if took > .seconds(1) || detail == nil {
            Log.info("Metadata \(detail == nil ? "unavailable" : "ready") \(trace) after \(took)", "details")
        }
        resolveInitialSeason()
        // Ask the addons now, so Play and the sources sheet open with their answers ready.
        model.prefetchStreams(for: primaryTarget)
        // A show that keeps its next episodes: queue any that became due.
        if item.kind == .series { Task { await model.topUpAutoDownloads(for: item) } }
        // These are below the fold. Each can arrive independently, without blocking the title or Play.
        if tmdb.isConfigured, let id = item.tmdbID, detail != nil {
            async let saga: Void = loadCollectionMetadata(tmdb, ref: detail?.collection, revision: revision)
            async let availability: Void = loadWatchProviders(tmdb, kind: item.kind, id: id, revision: revision)
            _ = await (saga, availability)
        }

    }
    private func loadCollectionMetadata(_ tmdb: TMDBClient, ref: TMDBRef?, revision: Int) async {
        guard let ref, let found = try? await tmdb.collection(id: ref.id),
              !Task.isCancelled, model.accountsRevision == revision else { return }
        collection = found
    }

    private func loadWatchProviders(_ tmdb: TMDBClient, kind: MediaKind, id: Int, revision: Int) async {
        let found = try? await tmdb.watchProviders(kind: kind, tmdbID: id,
                                                   region: Locale.current.region?.identifier ?? "US")
        guard !Task.isCancelled, model.accountsRevision == revision else { return }
        providers = found
    }

    private func resolveInitialSeason() {
        guard item.kind == .series, !didResolveInitialSeason else { return }
        if focusedEpisode == nil, !didChooseSeason {
            let target = seriesPlayback.target.season
            if seasonNumbers.contains(target) { selectEpisodeSeason(target) }
            else if let first = seasonNumbers.first { selectEpisodeSeason(first) }
        }
        // Mount the episode rail only after the actual target and its season are set.
        didResolveInitialSeason = true
    }

}
