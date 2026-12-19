import SwiftUI
import NextupKit

/// The endless, filterable poster grid behind Discover, every row's See All, and the pages a
/// title opens (people, genres, studios, networks, franchises). Filters live in one native
/// toolbar menu; the active ones show as the subtitle.
struct BrowseView: View {
    @Environment(AppModel.self) private var model
    let source: BrowseSource
    /// Discover sets its own title; every other page is named after its source.
    var title: String? = nil

    private let isDiscoverRoot: Bool
    @Environment(\.isCompactWidth) private var isCompact

    @State private var loading = BrowseLoadState<ReloadKey>()
    private var reloadKey: ReloadKey {
        ReloadKey(discover: discover, addonGenre: addonGenre, accounts: model.accountsRevision)
    }
    private var items: [MediaItem] { loading.scope == reloadKey ? loading.items : [] }
    private var page: Int { loading.scope == reloadKey ? loading.page : 0 }
    private var hasMore: Bool { loading.scope != reloadKey || loading.hasMore }
    private var isLoading: Bool { loading.scope == reloadKey && loading.isLoading }
    private var loadIssue: BrowseLoadState<ReloadKey>.Issue? { loading.scope == reloadKey ? loading.issue : nil }
    // Filters
    @State private var kindFilter: KindFilter = .all
    @State private var sort: TitleSort = .standard
    @State private var hideWatched = false
    @State private var addonGenre: String?
    @State private var discover: DiscoverFilter?
    @State private var tmdbGenres: [TMDBRef] = []

    // Headers
    @State private var person: PersonDetail?
    @State private var collection: CollectionDetail?
    @State private var roles: [String: String] = [:]
    /// Captions that replace year and rating (an episode and its air date).
    @State private var captions: [String: String] = [:]
    @State private var calendarDestinations: [String: EpisodeTitleRoute] = [:]
    @State private var calendarRevision: Int?

    init(source: BrowseSource, title: String? = nil, isDiscoverRoot: Bool = false) {
        self.source = source
        self.title = title
        self.isDiscoverRoot = isDiscoverRoot
        _discover = State(initialValue: source.initialDiscoverFilter)
    }

    private var unfilteredByWatched: [MediaItem] {
        if case .traktCalendar = source, calendarRevision != model.accountsRevision { return [] }
        let visible: [MediaItem]
        switch source {
        case .continueWatching:
            visible = model.continueCards().map(\.item)
        case .traktPaused:
            let hidden = model.hiddenResumeTitles()
            visible = items.filter { item in !hidden.contains(where: { $0.isSameTitle(as: item) }) }
        case .unwatchedByDirector:
            visible = DirectorDiscovery.unwatched(items, history: model.watchedHistory)
        default:
            visible = items
        }
        guard source.sortsLocally else { return visible }
        return sort.apply(visible.filter { kindFilter.includes($0.kind) })
    }

    private var canHideWatched: Bool {
        switch source {
        case .continueWatching, .traktPaused, .traktCalendar, .recentlyWatched,
             .traktLibrary(.history), .unwatchedByDirector:
            return false
        default:
            return true
        }
    }

    private var filtersWatched: Bool { canHideWatched && hideWatched }

    private var displayed: [MediaItem] {
        let titles = unfilteredByWatched
        guard filtersWatched else { return titles }
        return titles.filter { !CardWatchState(item: $0, model: model, titleLevel: true,
                                               showsRemainingEpisodes: false).dimmed }
    }

    private func browseScroll(viewport: CGSize) -> some View {
        let shown = displayed
        #if os(iOS)
        let posterLayout = isDiscoverRoot && viewport.width > 2 * Theme.gutter
            ? DiscoverPosterGrid(availableWidth: viewport.width - 2 * Theme.gutter,
                                 capsCardWidth: !isCompact) : nil
        #else
        let posterLayout: DiscoverPosterGrid? = nil
        #endif
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let ref = personRef {
                    #if os(macOS)
                    PersonHeader(ref: ref, detail: person, isLoading: person == nil && loadingFirstPage,
                                 hideWatched: filtersWatched, viewportWidth: viewport.width)
                    #else
                    PersonHeader(ref: ref, detail: person, isLoading: person == nil && loadingFirstPage,
                                 hideWatched: filtersWatched)
                    #endif
                    personCreditsHeader
                }
                if let collection, !collection.overview.isEmpty {
                    ZStack(alignment: .topLeading) {
                        LoadingText(sample: LoadingText.paragraph, font: .subheadline, lines: 3).hidden()
                        Text(collection.overview).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: 820, alignment: .leading)
                } else if case .collection = source, loadingFirstPage, collection == nil {
                    LoadingText(sample: LoadingText.paragraph, font: .subheadline, lines: 3)
                        .frame(maxWidth: 820, alignment: .leading)
                }
                if shown.isEmpty {
                    if filtersWatched && !unfilteredByWatched.isEmpty && loadIssue == nil && !isLoading {
                        ContentUnavailableView {
                            Label("No Unwatched Titles Here", systemImage: "eye.slash")
                        } description: {
                            Text(hasMore ? "Look for more titles or show watched titles again." : "All matching titles are marked watched.")
                        } actions: {
                            Button("Show Watched") { hideWatched = false }
                                .buttonStyle(.bordered)
                        }
                    } else if personRef != nil {
                        personCreditsStatus
                    } else if isLoading || (page == 0 && hasMore && loadIssue == nil) {
                        LoadingPosterGrid(columns: posterLayout?.columns, posterWidth: posterLayout?.cardWidth)
                            .frame(width: posterLayout?.width)
                            .frame(maxWidth: posterLayout == nil ? nil : .infinity)
                    } else {
                        browseEmptyState
                            #if os(macOS)
                            .frame(minHeight: collection?.overview.isEmpty == false ? 0 : max(0, viewport.height - 44))
                            #else
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                            #endif
                    }
                }
                LazyVGrid(columns: posterLayout?.columns ?? Theme.posterGrid, alignment: .leading, spacing: 22) {
                    ForEach(shown) { item in
                        posterLink(for: item, width: posterLayout?.cardWidth)
                            .buttonStyle(.plain)
                            .titleContextMenu(for: item) {
                                if source == .continueWatching || source == .traktPaused {
                                    TitleContextMenu(item: item) { model.hideResume(item) }
                                } else {
                                    TitleContextMenu(item: item)
                                }
                            }
                            .onAppear {
                                if item.id == shown.last?.id { Task { await loadMore() } }
                            }
                    }
                }
                .frame(width: posterLayout?.width)
                .frame(maxWidth: posterLayout == nil ? nil : .infinity)
                if isLoading && !items.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding()
                } else if !shown.isEmpty && loadIssue == .failed {
                    Button("Couldn’t refresh. Try Again") { Task { await reload() } }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                } else if filtersWatched && hasMore && page > 0 && loadIssue == nil {
                    // A fully filtered page has no last visible poster to trigger pagination.
                    Button("Load More") { Task { await loadMore() } }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical)
        }
    }

    @ViewBuilder private var sizedBrowseScroll: some View {
        #if os(macOS)
        GeometryReader { proxy in browseScroll(viewport: proxy.size) }
        #else
        if isDiscoverRoot {
            GeometryReader { proxy in browseScroll(viewport: proxy.size) }
        } else {
            browseScroll(viewport: .zero)
        }
        #endif
    }

    var body: some View {
        sizedBrowseScroll
        .navigationTitle(title ?? person?.ref.name ?? source.title(in: model))
        .navigationSubtitle(filterSummary)
        .inlineTitle()
        .toolbar {
            #if os(macOS)
            if title == "Discover" {
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh Discover", systemImage: "arrow.clockwise") { Task { await reload() } }
                        .keyboardShortcut("r", modifiers: .command)
                        .help("Refresh Discover")
                }
            }
            #endif
            if personRef == nil && showsTypeMenu { ToolbarItem(placement: .primaryAction) { typeMenu } }
            if personRef == nil || !items.isEmpty { ToolbarItem(placement: .primaryAction) { sortMenu } }
            if hasFilterMenu { ToolbarItem(placement: .primaryAction) { filterMenu } }
        }
        .task(id: reloadKey) { await reload() }
        .task(id: discover?.kind) { await loadGenres() }
        .refreshable { await reload() }
    }

    private var browseEmptyState: some View {
        Group {
            if let issue = loadIssue {
                ContentUnavailableView {
                    Label(issue == .interrupted ? "Refresh Interrupted" : "Couldn’t Load Titles",
                          systemImage: "arrow.clockwise")
                } actions: {
                    Button("Try Again") { Task { await reload() } }.buttonStyle(.bordered)
                }
            } else {
                ContentUnavailableView("Nothing Here", systemImage: "square.grid.2x2",
                                       description: Text(emptyMessage))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct ReloadKey: Hashable {
        var discover: DiscoverFilter?
        var addonGenre: String?
        var accounts: Int
    }

    private var loadingFirstPage: Bool { page == 0 && loadIssue == nil && (isLoading || hasMore) }

    private var emptyMessage: String {
        switch source {
        case .continueWatching: return "Titles you start watching show up here."
        case .watchlist, .allWatchlists: return "Add titles to your watchlist from their page or by holding a poster."
        case .favorites: return "Titles you mark as favorites show up here."
        case .unwatchedByDirector: return String(localized: "No unwatched films for this person.")
        case .traktWatchlist, .traktPaused, .traktCalendar, .traktLibrary:
            return model.trakt.isSignedIn ? "Nothing on Trakt yet." : "Sign in to Trakt in Settings."
        case .recentlyWatched: return "Movies and episodes you finish show up here, with your whole Trakt history."
        default:
            if source.isTMDBDiscover || source == .top10, !model.tmdb.isConfigured { return "Add a TMDB token in Settings to browse." }
            return "No titles match these filters."
        }
    }

    @ViewBuilder
    private func posterLink(for item: MediaItem, width: CGFloat? = nil) -> some View {
        if source == .continueWatching,
           let destination = model.continueCards().first(where: { $0.item.id == item.id })?.episodeRoute {
            NavigationLink(value: destination) { PosterCard(item: item, width: width, caption: caption(for: item)) }
        } else if let destination = calendarDestinations[item.id], calendarRevision == model.accountsRevision {
            NavigationLink(value: destination) { PosterCard(item: item, width: width, caption: caption(for: item)) }
        } else {
            NavigationLink(value: item) { PosterCard(item: item, width: width, caption: caption(for: item)) }
        }
    }

    private func caption(for item: MediaItem) -> String? {
        if source == .continueWatching,
           let card = model.continueCards().first(where: { $0.item.id == item.id }) { return card.caption }
        if let caption = captions[item.id] { return caption }
        return personCreditCaption(item, role: roles[item.id])
    }

    private var personRef: TMDBRef? {
        if case .person(let ref) = source { return ref }
        return nil
    }

    @ViewBuilder
    private var personCreditsHeader: some View {
        if person != nil || loadingFirstPage {
            VStack(alignment: .leading, spacing: 10) {
                Text("Credits")
                    .font(.title3.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityHidden(person == nil)
                if person == nil {
                    LoadingText(sample: "All                 Movies                 Shows", font: .subheadline)
                        .padding(.vertical, 6)
                } else if kindFilter != .all || (items.contains(where: { $0.kind == .movie })
                    && items.contains(where: { $0.kind == .series })) {
                    #if os(macOS)
                    MacGlassSegmentedPicker(selection: $kindFilter, options: Array(KindFilter.allCases), title: "Credit type") {
                        Text($0.title)
                    }
                    #else
                    Picker("Credit type", selection: $kindFilter) {
                        ForEach(KindFilter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 360)
                    #endif
                }
            }
        }
    }

    @ViewBuilder
    private var personCreditsStatus: some View {
        if isLoading || (page == 0 && loadIssue == nil) {
            LoadingPosterGrid(count: 4)
        } else if loadIssue == .interrupted {
            browseEmptyState
        } else if loadIssue == .failed {
            ContentUnavailableView {
                Label("Couldn’t Load This Person", systemImage: "person.crop.circle.badge.exclamationmark")
            } description: {
                Text("Check your connection or TMDB setup and try again.")
            } actions: {
                Button("Try Again") { Task { await reload() } }
                    .buttonStyle(.bordered)
            }
        } else {
            ContentUnavailableView {
                Label("No Credits Found", systemImage: "film")
            } description: {
                Text(kindFilter == .all ? "No credits are listed for this person." : "No credits match the selected type.")
            } actions: {
                if kindFilter != .all {
                    Button("Show All Credits") { kindFilter = .all }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    // MARK: Filters

    /// Genre, language or runtime changed from the page's start (Type and Sort have their own buttons).
    private var isFiltered: Bool {
        if filtersWatched { return true }
        if let discover, let initial = source.initialDiscoverFilter {
            return discover.genreID != initial.genreID || discover.language != initial.language
                || discover.shortRuntime != initial.shortRuntime
        }
        return addonGenre != nil && addonCatalog?.catalog.requiredGenre == nil
    }

    private var filterSummary: String {
        var parts: [String] = []
        if let discover {
            if case .company(let company, _) = source, company.role == "network" {} else {
                parts.append(discover.kind == .movie ? "Movies" : "Shows")
            }
            if let id = discover.genreID, let genre = tmdbGenres.first(where: { $0.id == id }), !isGenrePage { parts.append(genre.name) }
            if let language = discover.language { parts.append(Self.languageName(language)) }
            if discover.shortRuntime && discover.kind == .movie { parts.append("Under 2 Hours") }
            parts.append(discover.sort.title)
        } else {
            if source.mixesKinds && kindFilter != .all { parts.append(kindFilter.title) }
            if let genre = addonGenre ?? addonCatalog?.catalog.requiredGenre { parts.append(genre) }
            if sort != .standard { parts.append(sort.title) }
        }
        if filtersWatched { parts.append(String(localized: "Unwatched Only")) }
        return parts.joined(separator: " · ")
    }

    private var isGenrePage: Bool {
        if case .genre = source { return true }
        return false
    }

    private var addonCatalog: (addon: InstalledAddon, catalog: AddonManifest.Catalog)? {
        guard case .addonCatalog(let addonID, let type, let catalogID) = source,
              let found = model.catalog(addonID: addonID, type: type, catalogID: catalogID) else { return nil }
        return (addon: found.0, catalog: found.1)
    }

    private var isNetwork: Bool {
        if case .company(let company, _) = source { return company.role == "network" }
        return false
    }

    private var showsTypeMenu: Bool { discover != nil ? !isNetwork : source.mixesKinds }

    @ViewBuilder
    private var typeMenu: some View {
        if discover != nil {
            ToolbarPickerMenu(title: "Type", systemImage: "rectangle.stack", options: [MediaKind.movie, .series],
                              selection: Binding(get: { discover?.kind ?? .movie }, set: { kind in
                                  discover?.kind = kind
                                  if !isGenrePage { discover?.genreID = nil }
                              }),
                              isActive: discover?.kind != source.initialDiscoverFilter?.kind) { $0 == .movie ? "Movies" : "Shows" }
        } else {
            TypeMenu(selection: $kindFilter)
        }
    }

    @ViewBuilder
    private var sortMenu: some View {
        if discover != nil {
            ToolbarPickerMenu(title: "Sort", systemImage: "arrow.up.arrow.down.circle", options: DiscoverSort.allCases,
                              selection: Binding(get: { discover?.sort ?? .popularity }, set: { discover?.sort = $0 }),
                              isActive: discover?.sort != source.initialDiscoverFilter?.sort) { $0.title }
        } else {
            SortMenu(selection: $sort)
        }
    }

    /// Genre, and on TMDB's own Discover page language and runtime.
    private var hasFilterMenu: Bool {
        if canHideWatched { return true }
        if discover != nil { return !isGenrePage || source == .tmdbDiscover }
        return !(addonCatalog?.catalog.genreOptions.isEmpty ?? true)
    }

    private var filterMenu: some View {
        FilterMenu(isActive: isFiltered) {
            if canHideWatched { Toggle("Hide Watched", isOn: $hideWatched) }
            if discover != nil {
                if !isGenrePage {
                    Picker("Genre", selection: Binding(get: { discover?.genreID }, set: { discover?.genreID = $0 })) {
                        Text("All Genres").tag(Int?.none)
                        ForEach(tmdbGenres) { Text($0.name).tag(Int?.some($0.id)) }
                    }
                    .pickerStyle(.menu)
                }
                if source == .tmdbDiscover {
                    Picker("Language", selection: Binding(get: { discover?.language }, set: { discover?.language = $0 })) {
                        Text("All Languages").tag(String?.none)
                        ForEach(Self.languages, id: \.self) { Text(Self.languageName($0)).tag(String?.some($0)) }
                    }
                    .pickerStyle(.menu)
                    if discover?.kind == .movie {
                        Toggle("Under Two Hours", isOn: Binding(get: { discover?.shortRuntime ?? false }, set: { discover?.shortRuntime = $0 }))
                    }
                }
            } else if let catalog = addonCatalog?.catalog {
                Picker("Genre", selection: Binding(get: { addonGenre ?? catalog.requiredGenre }, set: { addonGenre = $0 })) {
                    if catalog.requiredGenre == nil { Text("All Genres").tag(String?.none) }
                    ForEach(catalog.genreOptions, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .pickerStyle(.menu)
            }
        }
    }

    /// Original languages offered in the Language filter.
    static let languages = ["en", "es", "fr", "de", "it", "pt", "ja", "ko", "zh", "hi", "ta", "te", "tr", "ru", "pl",
                            "nl", "sv", "da", "no", "fi", "th", "ar", "he", "id"]

    static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code
    }

    // MARK: Loading

    private func loadGenres() async {
        guard let kind = discover?.kind, model.tmdb.isConfigured else { return }
        let revision = model.accountsRevision
        let genres = try? await model.tmdb.genres(kind: kind)
        guard !Task.isCancelled, discover?.kind == kind, revision == model.accountsRevision,
              let genres else { return }
        tmdbGenres = genres
    }

    private func reload() async {
        let key = reloadKey
        if loading.scope != key {
            person = nil
            collection = nil
            roles = [:]
            captions = [:]
            calendarDestinations = [:]
            calendarRevision = nil
        }
        let request = loading.refresh(for: key)
        await load(request, key: key)
    }

    private func loadMore() async {
        let key = reloadKey
        guard let request = loading.next(for: key) else { return }
        await load(request, key: key)
    }

    private func load(_ request: BrowseLoadState<ReloadKey>.Request, key: ReloadKey) async {
        let isTraktRecommendations = source == .traktLibrary(.recommendations)
        let label = isTraktRecommendations ? "Trakt recommendations" : "Discover"
        do {
            let result = try await fetch(request, key: key)
            guard requestIsCurrent(request, key: key) else {
                if loading.owns(request) { loading.fail(request, error: CancellationError()) }
                return
            }
            loading.complete(request, result: result)
            if request.page == 1 {
                Log.info("\(label) refreshed (\(result.items.count) titles)", "browse")
            }
        } catch {
            guard loading.owns(request), key == reloadKey else { return }
            loading.fail(request, error: error, taskCancelled: Task.isCancelled)
            let ns = error as NSError
            if Task.isCancelled || error is CancellationError ||
                (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled) {
                Log.info("\(label) request cancelled; kept \(loading.items.count) titles", "browse")
            } else {
                Log.error("\(label) request failed (\(ns.domain) \(ns.code)); kept \(loading.items.count) titles", "browse")
            }
        }
    }

    private func requestIsCurrent(_ request: BrowseLoadState<ReloadKey>.Request, key: ReloadKey) -> Bool {
        loading.owns(request) && key == reloadKey && !Task.isCancelled
    }

    private func fetch(_ request: BrowseLoadState<ReloadKey>.Request, key: ReloadKey) async throws -> BrowsePage {
        let page = request.page
        let served = request.offset
        let tmdb = model.tmdb
        switch source {
        case .tmdbDiscover, .genre, .company:
            guard let discover, tmdb.isConfigured else { return BrowsePage(items: [], hasMore: false) }
            return try await tmdb.discover(discover, page: page)
        case .tmdbList(let raw):
            guard let list = TMDBClient.ListKind(rawValue: raw), tmdb.isConfigured else { return BrowsePage(items: [], hasMore: false) }
            return try await tmdb.listPage(list, page: page)
        case .top10:
            guard tmdb.isConfigured else { return BrowsePage(items: [], hasMore: false) }
            return BrowsePage(items: Array(try await tmdb.trendingToday().prefix(10)), hasMore: false)
        case .person(let ref):
            let detail = try await tmdb.person(id: ref.id)
            // The profile and grid must both come from the current request, even on a quick refresh.
            guard requestIsCurrent(request, key: key) else { throw CancellationError() }
            person = detail
            roles = Dictionary(detail.credits.map { ($0.item.id, $0.role) }, uniquingKeysWith: { first, _ in first })
            return BrowsePage(items: detail.credits.map(\.item), hasMore: false)
        case .unwatchedByDirector(let director):
            let movies = try await tmdb.followedMovies(person: director)
            return BrowsePage(items: movies, hasMore: false)
        case .collection(let ref):
            let detail = try await tmdb.collection(id: ref.id)
            guard requestIsCurrent(request, key: key) else { throw CancellationError() }
            collection = detail
            return BrowsePage(items: detail.parts, hasMore: false)
        case .addonCatalog:
            guard let found = addonCatalog else { return BrowsePage(items: [], hasMore: false) }
            let metas = try await model.addonClient.catalog(from: found.addon, catalog: found.catalog,
                                                            genre: addonGenre ?? found.catalog.requiredGenre, skip: served)
            return BrowsePage(items: metas.map(\.mediaItem), hasMore: found.catalog.supportsSkip && !metas.isEmpty)
        case .continueWatching:
            await model.loadNextEpisodes()
            guard requestIsCurrent(request, key: key) else { throw CancellationError() }
            let cards = model.continueCards()
            captions = Dictionary(cards.map { ($0.item.id, $0.caption) }, uniquingKeysWith: { first, _ in first })
            return BrowsePage(items: cards.map(\.item), hasMore: false)
        case .watchlist:
            return BrowsePage(items: model.watchlist, hasMore: false)
        case .allWatchlists:
            return BrowsePage(items: AppModel.uniqued(model.watchlist + (await model.trackerWatchlists())), hasMore: false)
        case .favorites:
            return BrowsePage(items: model.favorites, hasMore: false)
        case .traktWatchlist:
            return BrowsePage(items: try await model.traktWatchlistItems(), hasMore: false)
        case .traktPaused:
            let entries = try await model.traktContinueWatching()
            guard requestIsCurrent(request, key: key) else { throw CancellationError() }
            captions = Dictionary(entries.map { ($0.item.id, $0.caption) }, uniquingKeysWith: { first, _ in first })
            return BrowsePage(items: entries.map(\.item), hasMore: false)
        case .traktCalendar:
            let revision = model.accountsRevision
            let entries = try await model.traktCalendar()
            guard requestIsCurrent(request, key: key),
                  model.accountsRevision == revision else { throw CancellationError() }
            calendarRevision = revision
            calendarDestinations = Dictionary(entries.map { ($0.item.id, $0.destination) }, uniquingKeysWith: { first, _ in first })
            captions = Dictionary(entries.map { ($0.item.id, $0.caption) }, uniquingKeysWith: { first, _ in first })
            return BrowsePage(items: entries.map(\.item), hasMore: false)
        case .simkl, .mdblistWatchlist, .mdblist, .traktChart, .traktLibrary, .traktList, .traktRelated:
            return try await model.trackerPage(source, served: served, page: page, artworkLimit: 0)
        case .recentlyWatched:
            await model.refreshWatchedHistory()
            let entries = await model.recentlyWatchedEntries(limit: 200)
            guard requestIsCurrent(request, key: key) else { throw CancellationError() }
            captions = Dictionary(entries.map { ($0.item.id, $0.caption) }, uniquingKeysWith: { first, _ in first })
            return BrowsePage(items: entries.map(\.item), hasMore: false)
        case .collectionSource(let collectionSource):
            return try await model.collectionPage(collectionSource, page: page, skip: served).page
        }
    }
}

/// Use the same year and role formatting in the Known For rail and the full credits grid.
private func personCreditCaption(_ item: MediaItem, role: String?) -> String {
    guard let role, !role.isEmpty else { return Format.yearAndRating(item) }
    return [item.year.map(String.init), role].compactMap { $0 }.joined(separator: " · ")
}

/// The person's identity is available from the source immediately. The name, biography and
/// Known For cards then fill in without replacing it with a loading overlay.
private struct PersonHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isCompactWidth) private var isCompact
    let ref: TMDBRef
    let detail: PersonDetail?
    let isLoading: Bool
    var hideWatched = false
    var viewportWidth: CGFloat = 0

    #if os(macOS)
    private var wideColumnWidth: CGFloat? {
        // The scroll viewport is independent of the bio and of its loading state.
        let available = viewportWidth - Theme.gutter * 2
        guard available >= 580, !typeSize.isAccessibilitySize else { return nil }
        return min(535, available - 170 - 27)
    }
    #endif

    private var birthplace: String? {
        guard let place = detail?.placeOfBirth?.trimmingCharacters(in: .whitespacesAndNewlines),
              !place.isEmpty else { return nil }
        return place
    }
    private var knownFor: [PersonCredit] {
        guard let detail else { return [] }
        guard hideWatched else { return detail.displayedKnownFor() }
        return detail.displayedKnownFor(excluding: {
            CardWatchState(item: $0.item, model: model, titleLevel: true, showsRemainingEpisodes: false).dimmed
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            #if os(macOS)
            if let columnWidth = wideColumnWidth {
                HStack(alignment: .top, spacing: 27) {
                    portrait(width: 170).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 11) {
                        identity(centered: false)
                        profileActions(compact: true)
                        wideProfileFacts
                        biography(compact: true)
                    }
                    .frame(width: columnWidth, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 12)
            } else {
                stackedProfile
            }
            #else
            stackedProfile
            #endif

            let credits = knownFor
            if !credits.isEmpty {
                PosterRail(title: "Known For", items: credits) { credit in
                    NavigationLink(value: credit.item) {
                        PosterCard(item: credit.item, caption: personCreditCaption(credit.item, role: credit.role))
                    }
                    .buttonStyle(.plain)
                    .titleContextMenu(for: credit.item) { TitleContextMenu(item: credit.item) }
                }
                // Restore the shared rail’s edge-to-edge scrolling within the inset browse page.
                .padding(.horizontal, -Theme.gutter)
            } else if isLoading {
                LoadingCardRail(title: "Known For", width: Theme.railPosterWidth, spacing: 16)
                    .padding(.horizontal, -Theme.gutter)
            }
        }
    }

    private var stackedProfile: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 12) {
                portrait(width: isCompact ? 184 : 203)
                identity(centered: true)
                profileActions().padding(.top, 2)
                profileFacts.padding(.top, 4)
            }
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            biography()
        }
    }

    private func portrait(width: CGFloat) -> some View {
        PersonPortrait(ref: detail?.ref ?? ref, fallbackURL: ref.imageURL,
                       width: width, thumbnailAspect: 0.74)
            .shadow(color: .black.opacity(0.20), radius: 11, x: 0, y: 5)
    }

    private func identity(centered: Bool) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 3) {
            Text(detail?.ref.name ?? ref.name)
                .font(centered ? .title2.weight(.semibold) : .largeTitle.weight(.semibold))
                .multilineTextAlignment(centered ? .center : .leading)
                .accessibilityAddTraits(.isHeader)
            if let department = detail?.knownFor, !department.isEmpty {
                Text(department).font(.subheadline).foregroundStyle(.secondary)
            } else if isLoading {
                LoadingText(sample: "Department", font: .subheadline, centered: centered)
            }
        }
    }

    @ViewBuilder private func biography(compact: Bool = false) -> some View {
        if let text = detail?.biography.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            PersonBiography(text: text, birthplace: birthplace, compact: compact)
                .id(ref.id)
        } else if isLoading {
            VStack(alignment: .leading, spacing: 8) {
                LoadingText(sample: LoadingText.paragraph, font: .subheadline, lines: 4)
                LoadingText(sample: "Read More", font: .subheadline.weight(.semibold))
                    .frame(minHeight: compact ? 28 : 44, alignment: .leading)
            }
            .frame(maxWidth: 820, alignment: .leading)
            .accessibilityHidden(true)
        } else if let birthplace {
            fact(birthplace, symbol: "mappin")
        }
    }

    #if os(macOS)
    @ViewBuilder private var wideProfileFacts: some View {
        if let detail {
            let age = PersonLifeDates.age(born: detail.birthday, died: detail.deathday)
            if detail.birthday != nil || detail.deathday != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 20) {
                        inlineLifeFacts(detail, age: age)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 5) { inlineLifeFacts(detail, age: age) }
                }
            }
        } else if isLoading {
            LoadingText(sample: "Birthday   Aug 1, 1979      Age   47", font: .subheadline)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func inlineLifeFacts(_ detail: PersonDetail, age: Int?) -> some View {
        if let birthday = detail.birthday {
            inlineLifeFact("Birthday") { Text(dateLabel(birthday)) }
        }
        if let deathday = detail.deathday {
            inlineLifeFact("Date of death") {
                HStack(spacing: 4) {
                    TombstoneMark().stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                        .frame(width: 10, height: 11)
                        .accessibilityHidden(true)
                    if let age { Text("\(dateLabel(deathday)) (\(age))") }
                    else { Text(dateLabel(deathday)) }
                }
            }
        } else if let age {
            inlineLifeFact("Age") { Text(age.formatted()) }
        }
    }

    private func inlineLifeFact<Value: View>(_ label: LocalizedStringKey, @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            value().fontWeight(.medium)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
    #endif

    @ViewBuilder private var profileFacts: some View {
        VStack(spacing: 8) {
            if let detail {
                let age = PersonLifeDates.age(born: detail.birthday, died: detail.deathday)
                let hasTwo = detail.birthday != nil && (detail.deathday != nil || age != nil)
                if typeSize.isAccessibilitySize {
                    VStack(spacing: 8) { lifeFacts(detail, columnWidth: nil, hasTwo: false) }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 12) {
                            let width: CGFloat = detail.deathday != nil ? 148 : (isCompact ? 116 : 138)
                            lifeFacts(detail, columnWidth: width, hasTwo: hasTwo)
                        }
                        VStack(spacing: 8) { lifeFacts(detail, columnWidth: nil, hasTwo: false) }
                    }
                }
            } else if isLoading {
                let placeholders = Group {
                    LoadingText(sample: "Birthday date", font: .subheadline, lines: 2, centered: true)
                    LoadingText(sample: "Age or date", font: .subheadline, lines: 2, centered: true)
                }
                if typeSize.isAccessibilitySize { VStack(spacing: 8) { placeholders } }
                else { HStack(spacing: 24) { placeholders } }
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 2)
        .frame(maxWidth: 350)
        .background(alignment: .top) {
            Divider().padding(.horizontal, 8).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func lifeFacts(_ detail: PersonDetail, columnWidth: CGFloat?, hasTwo: Bool) -> some View {
        let age = PersonLifeDates.age(born: detail.birthday, died: detail.deathday)
        if let birthday = detail.birthday {
            lifeFact("Birthday") { Text(dateLabel(birthday)) }
                .frame(minWidth: columnWidth, maxWidth: columnWidth == nil ? nil : .infinity)
            if hasTwo { Divider().frame(height: 34).accessibilityHidden(true) }
        }
        if let deathday = detail.deathday {
            lifeFact("Date of death") {
                HStack(spacing: 5) {
                    TombstoneMark().stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                        .frame(width: 11, height: 12)
                        .accessibilityHidden(true)
                    Group {
                        if let age { Text("\(dateLabel(deathday)) (\(age))") }
                        else { Text(dateLabel(deathday)) }
                    }
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.85)
                }
            }
            .frame(minWidth: columnWidth, maxWidth: columnWidth == nil ? nil : .infinity)
        } else if let age {
            lifeFact("Age") { Text(age.formatted()) }.frame(minWidth: columnWidth, maxWidth: columnWidth == nil ? nil : .infinity)
        }
    }

    private func lifeFact<Value: View>(_ label: LocalizedStringKey, @ViewBuilder value: () -> Value) -> some View {
        VStack(spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            value().font(.subheadline.weight(.medium))
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
    }

    private func dateLabel(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted,
            calendar: PersonLifeDates.calendar, timeZone: PersonLifeDates.calendar.timeZone))
    }

    private func profileActions(compact: Bool = false) -> some View {
        let references = detail?.references ?? PersonReference.make(tmdbID: ref.id)
        // Replacing only the last icon with the overflow menu doesn't save any space.
        let limits = [references.count] + Array(stride(from: references.count - 2, through: 0, by: -1))
        return GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if !references.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        ForEach(limits, id: \.self) { limit in
                            referenceBar(references, limit: limit, compact: compact)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .layoutPriority(-1)
                }
                followButton
            }
        }
    }

    private func referenceBar(_ references: [PersonReference], limit: Int, compact: Bool) -> some View {
        let controlWidth: CGFloat = compact ? 34 : 40
        return HStack(spacing: compact ? 5 : 9) {
            ForEach(references.prefix(limit)) { reference in
                Link(destination: reference.url) {
                    referenceIcon(reference.kind)
                    .frame(minWidth: controlWidth, minHeight: 40)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(referenceName(reference.kind))
                .help(referenceName(reference.kind))
            }
            if references.count > limit {
                Menu {
                    ForEach(references.dropFirst(limit)) { reference in
                        Link(destination: reference.url) {
                            Label {
                                referenceName(reference.kind)
                            } icon: {
                                referenceIcon(reference.kind)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.medium))
                        .frame(minWidth: controlWidth, minHeight: 40)
                }
                .accessibilityLabel("More links")
                #if os(macOS)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                #endif
            }
        }
        .foregroundStyle(.primary)
        .tint(.primary)
        .buttonStyle(.plain)
        .padding(.horizontal, compact ? 7 : 10)
        .frame(height: 40)
        .glassEffect(.regular, in: .capsule)
    }

    private func referenceName(_ kind: PersonReference.Kind) -> Text {
        kind == .website ? Text("Official Website") : Text(verbatim: kind.rawValue)
    }

    @ViewBuilder private func referenceIcon(_ kind: PersonReference.Kind) -> some View {
        if let asset = referenceAsset(kind) {
            Image(asset)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 19, height: 19)
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
        } else {
            // Personal sites have no single known brand mark.
            Image(systemName: "globe")
                .font(.body.weight(.medium))
                .accessibilityHidden(true)
        }
    }

    private func referenceAsset(_ kind: PersonReference.Kind) -> String? {
        switch kind {
        case .website: nil
        case .imdb: "person-reference-imdb"
        case .instagram: "person-reference-instagram"
        case .x: "person-reference-x"
        case .facebook: "person-reference-facebook"
        case .wikidata: "person-reference-wikidata"
        case .tmdb: "person-reference-themoviedatabase"
        }
    }

    @ViewBuilder private var followButton: some View {
        let following = model.isFollowingDirector(ref.id)
        let director = detail?.hasDirectedMovies == true || detail?.knownFor == "Directing"
        let actor = detail?.hasActed == true || detail?.knownFor == "Acting"
        if following || director || actor {
            Button {
                var person = detail?.ref ?? ref
                person.role = actor && (!director || detail?.knownFor == "Acting") ? "actor" : nil
                model.toggleDirectorFollow(person)
            } label: {
                HeroIcon(systemName: following ? "checkmark" : "plus")
            }
            .heroCircleStyle()
            .help(following ? "Following" : "Follow")
            .accessibilityLabel(following ? Text("Unfollow \(ref.name)") : Text("Follow \(ref.name)"))
        }
    }

    private func fact(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

private struct TombstoneMark: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        var path = Path()
        path.move(to: point(0.18, 0.9))
        path.addLine(to: point(0.18, 0.34))
        path.addQuadCurve(to: point(0.5, 0.1), control: point(0.18, 0.1))
        path.addQuadCurve(to: point(0.82, 0.34), control: point(0.82, 0.1))
        path.addLine(to: point(0.82, 0.9))
        path.move(to: point(0.03, 0.9))
        path.addLine(to: point(0.97, 0.9))
        path.move(to: point(0.5, 0.29))
        path.addLine(to: point(0.5, 0.65))
        path.move(to: point(0.36, 0.43))
        path.addLine(to: point(0.64, 0.43))
        return path
    }
}

private struct PersonBiography: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var collapsedHeight: CGFloat = 0
    let text: String
    let birthplace: String?
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            biography
                .stableCollapsedLines(4, expanded: expanded)
                .fixedSize(horizontal: false, vertical: true)
                .background(alignment: .topLeading) {
                    biography.fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        .hidden()
                        .accessibilityHidden(true)
                }
                .background(alignment: .topLeading) {
                    biography.lineLimit(4).fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { collapsedHeight = $0 }
                        .hidden()
                        .accessibilityHidden(true)
                }
            if expanded, let birthplace {
                Label(birthplace, systemImage: "mappin")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Birthplace: \(birthplace)")
            }
            if expanded || birthplace != nil || fullHeight > collapsedHeight + 1 {
                Button {
                    if reduceMotion { expanded.toggle() }
                    else { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } }
                } label: {
                    Group {
                        if compact {
                            HStack(spacing: 5) {
                                Text(expanded ? "Read Less" : "Read More")
                                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                        } else {
                            Label(expanded ? "Read Less" : "Read More",
                                  systemImage: expanded ? "chevron.up" : "chevron.down")
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: compact ? 28 : 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: 820, alignment: .leading)
    }

    private var biography: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}


/// Use the same dimensions for column tracks, artwork, and loading cards. Otherwise
/// adaptive tracks grow independently of the fixed-width posters and leave uneven edges.
private struct DiscoverPosterGrid {
    private static let spacing: CGFloat = 16
    let cardWidth: CGFloat
    let width: CGFloat
    let columns: [GridItem]

    @MainActor init(availableWidth: CGFloat, capsCardWidth: Bool) {
        let minimum = Theme.railPosterWidth
        let count = max(1, Int((availableWidth + Self.spacing) / (minimum + Self.spacing)))
        let gaps = CGFloat(count - 1) * Self.spacing
        let proposed = (availableWidth - gaps) / CGFloat(count)
        cardWidth = capsCardWidth ? min(minimum + 40, proposed) : proposed
        width = CGFloat(count) * cardWidth + gaps
        columns = Array(repeating: GridItem(.fixed(cardWidth), spacing: Self.spacing, alignment: .topLeading), count: count)
    }
}
