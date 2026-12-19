import SwiftUI
import NextupKit
#if os(macOS)
import AppKit
#endif

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results: [MediaItem] = []
    @State private var people: [TMDBRef] = []
    @State private var isSearching = false
    @State private var resolvedTitleRequest: String?
    @State private var loadedLandingSections: Set<String> = []
    @State private var message: String?
    @State private var didLoadDiscovery = false
    @State private var trendingMovies: [MediaItem] = []
    @State private var trendingSeries: [MediaItem] = []
    @State private var picks: [MediaItem] = []
    @State private var popularPeople: [TMDBRef] = []
    @State private var movieGenres: [TMDBRef] = []
    @State private var seriesGenres: [TMDBRef] = []
    @State private var genreKind: MediaKind = .movie
    #if os(iOS)
    @State private var scope: SearchScope = .titles
    #else
    private let scope: SearchScope = .titles
    @State private var toolbarViewportWidth: CGFloat = 840

    private var toolbarSearchWidth: CGFloat {
        // Leave a corridor for Back and the native tab control at compact window sizes.
        min(320, max(110, (toolbarViewportWidth - 420) * 0.62))
    }
    #endif
    @State private var torrents: [TorrentResult] = []
    @State private var torrentNote: String?

    var body: some View {
        Group {
            if scope == .torrents {
                TorrentResultsList(query: query, results: torrents, note: torrentNote, isSearching: isSearching)
            } else {
                titleResults
            }
        }
        .navigationTitle("Search")
        .rootTitle()
        .inlineTitle()
        #if os(iOS)
        .toolbar { SettingsToolbarItem() }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: scope.prompt)
        #else
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            if width > 0 { toolbarViewportWidth = width }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                MacTitleSearchField(query: $query)
                    .frame(width: toolbarSearchWidth)
            }
        }
        #endif
        #if os(iOS)
        .searchScopes($scope) {
            ForEach(SearchScope.allCases) { Text($0.title).tag($0) }
        }
        #endif
        .task(id: query.isEmpty) {
            guard query.isEmpty else { return }
            await loadDiscover()
        }
        .task(id: searchTaskID) {
            // Debounce typing; torrent providers are slower and rate-limited, so wait a little longer.
            try? await Task.sleep(nanoseconds: scope == .torrents ? 700_000_000 : 225_000_000)
            guard !Task.isCancelled else { return }
            let request = searchTaskID
            let input = query
            if scope == .torrents { await searchTorrents(input) }
            else {
                await search(input)
                if !Task.isCancelled, searchTaskID == request { resolvedTitleRequest = request }
            }
        }
    }

    private var searchTaskID: String {
        guard scope == .titles else { return "torrents:\(query)" }
        let source = model.hasTMDB
            ? "tmdb"
            : model.addons.filter(\.enabled).map(\.manifest.id).joined(separator: ",")
        return "titles:\(query):\(source):\(model.accountsRevision)"
    }

    private var titleSearchPending: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            resolvedTitleRequest != searchTaskID
    }

    private var peopleFirst: Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let exactTitle = results.contains { $0.title.localizedCaseInsensitiveCompare(term) == .orderedSame }
        let exactPerson = people.contains { $0.name.localizedCaseInsensitiveCompare(term) == .orderedSame }
        return !exactTitle && (results.isEmpty || exactPerson)
    }

    private var waitingForDiscovery: Bool {
        query.isEmpty && model.tmdb.isConfigured && !didLoadDiscovery
    }

    private var showsDiscovery: Bool {
        query.isEmpty && !(trendingMovies.isEmpty && trendingSeries.isEmpty && movieGenres.isEmpty
                           && seriesGenres.isEmpty && popularPeople.isEmpty && picks.isEmpty)
    }

    private var hasTitleMatches: Bool {
        !results.isEmpty || !people.isEmpty || !matchingGenres.isEmpty
    }

    @ViewBuilder
    private var titleResults: some View {
        #if os(macOS)
        if !waitingForDiscovery && !showsDiscovery && !hasTitleMatches && !titleSearchPending {
            emptyTitleSearch.nextupCenteredEmptyState()
        } else {
            scrollableTitleResults
        }
        #else
        scrollableTitleResults
        #endif
    }

    private var emptyTitleSearch: some View {
        ContentUnavailableView {
            Label(query.isEmpty ? "Search" : "No results", systemImage: "magnifyingglass")
        } description: {
            Text(message ?? (query.isEmpty ? "Find movies, shows and people." : "Try another name."))
        }
    }

    private var scrollableTitleResults: some View {
        ScrollView {
            if waitingForDiscovery || showsDiscovery {
                discover
            } else if titleSearchPending && !hasTitleMatches {
                LoadingPosterGrid().padding(Theme.gutter)
            } else if !hasTitleMatches {
                emptyTitleSearch.padding(.top, 80)
            } else {
                if !matchingGenres.isEmpty { genreRow }
                if peopleFirst, !people.isEmpty { peopleRow(title: "People", people: people) }
                if !results.isEmpty {
                    Text("Movies & Shows").font(.title3.weight(.bold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Theme.gutter)
                        .padding(.top, 12)
                }
                LazyVGrid(columns: Theme.posterGrid, alignment: .leading, spacing: 20) {
                    ForEach(results) { item in
                        NavigationLink(value: item) {
                            PosterCard(item: item, width: Theme.railPosterWidth,
                                       caption: [item.kind == .movie ? "Movie" : "Show", item.year.map(String.init)]
                                           .compactMap { $0 }.joined(separator: " · "))
                        }
                        .buttonStyle(.plain)
                        .titleContextMenu(for: item) { TitleContextMenu(item: item) }
                    }
                }
                .padding(.horizontal, Theme.gutter)
                .padding(.vertical, 12)
                if !peopleFirst, !people.isEmpty { peopleRow(title: "People", people: people) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if titleSearchPending && hasTitleMatches {
                ProgressView().controlSize(.small).padding(.top, 12).padding(.trailing, Theme.gutter)
                    .accessibilityLabel("Updating results")
            }
        }
    }

    /// Genres whose name matches what's typed, movies first, each name once.
    private struct GenreMatch: Identifiable {
        let genre: TMDBRef
        let kind: MediaKind
        var id: String { genre.name }
    }

    private var matchingGenres: [GenreMatch] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { return [] }
        var seen = Set<String>()
        return (movieGenres.map { ($0, MediaKind.movie) } + seriesGenres.map { ($0, MediaKind.series) })
            .filter { $0.0.name.localizedCaseInsensitiveContains(text) && seen.insert($0.0.name).inserted }
            .map { GenreMatch(genre: $0.0, kind: $0.1) }
    }

    private var genreRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Genres").font(.title3.weight(.bold)).padding(.horizontal, Theme.gutter)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(matchingGenres) { match in
                        GenreTile(genre: match.genre, kind: match.kind, height: 64).frame(width: 170)
                    }
                }
                .padding(.horizontal, Theme.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.top, 12)
    }

    /// Actors, directors and writers, each opening their page.
    private func peopleRow(title: String, people: [TMDBRef]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.weight(.bold)).padding(.horizontal, Theme.gutter)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(people) { person in PersonCircle(person: person, size: 76) }
                }
                .padding(.horizontal, Theme.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.top, 12)
    }

    /// Every genre as a tile, for movies or shows.
    private var genreGrid: some View {
        let genres = genreKind == .movie ? movieGenres : seriesGenres
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Browse by Genre").font(.title3.weight(.bold))
                Spacer()
                #if os(macOS)
                MacGlassSegmentedPicker(selection: $genreKind, options: [.movie, .series], title: "Type") {
                    if $0 == .movie { Text("Movies") }
                    else { Text("Shows") }
                }
                #else
                Picker("Type", selection: $genreKind) {
                    Text("Movies").tag(MediaKind.movie)
                    Text("Shows").tag(MediaKind.series)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                #endif
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], spacing: 10) {
                ForEach(genres) { GenreTile(genre: $0, kind: genreKind) }
            }
        }
        .padding(.horizontal, Theme.gutter)
    }

    /// Every enabled provider that can search by name, at once.
    private func searchTorrents(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { torrents = []; torrentNote = nil; return }
        let providers = model.providers
        guard providers.enabledEngines.contains(where: \.keywordSearch) else {
            torrents = []
            torrentNote = "Turn on a provider that searches by name, such as The Pirate Bay or Knaben, in Settings → Providers."
            return
        }
        isSearching = true
        defer { isSearching = false }
        let found = await providers.search(TorrentQuery(keyword: text))
        guard !Task.isCancelled else { return }
        torrents = found.results
        torrentNote = found.failed.isEmpty ? nil : "Didn't answer: " + ListFormatter.localizedString(byJoining: found.failed) + "."
    }

    /// Before typing: a ranked "What should I watch" row, trending rows, popular people and every genre.
    private var discover: some View {
        LazyVStack(alignment: .leading, spacing: 28) {
            if !picks.isEmpty {
                // Ranked like Home's Top 10 row, so it reads as one of the app's rows.
                PosterRail(title: "What Should I Watch", items: RankedItem.ranked(picks)) { pick in
                    NavigationLink(value: pick.item) { Top10Card(item: pick.item, rank: pick.rank) }
                        .buttonStyle(.plain)
                        .titleContextMenu(for: pick.item) { TitleContextMenu(item: pick.item) }
                }
            } else if waitingForDiscovery && !loadedLandingSections.contains("picks") {
                LoadingCardRail(title: "What Should I Watch", width: Theme.railPosterWidth)
            }
            if !trendingMovies.isEmpty {
                PosterRail(title: "Trending Movies", items: trendingMovies) { item in
                    NavigationLink(value: item) { PosterCard(item: item) }.buttonStyle(.plain)
                        .titleContextMenu(for: item) { TitleContextMenu(item: item) }
                }
            } else if waitingForDiscovery && !loadedLandingSections.contains("movies") {
                LoadingCardRail(title: "Trending Movies", width: Theme.railPosterWidth)
            }
            if !trendingSeries.isEmpty {
                PosterRail(title: "Trending Shows", items: trendingSeries) { item in
                    NavigationLink(value: item) { PosterCard(item: item) }.buttonStyle(.plain)
                        .titleContextMenu(for: item) { TitleContextMenu(item: item) }
                }
            } else if waitingForDiscovery && !loadedLandingSections.contains("shows") {
                LoadingCardRail(title: "Trending Shows", width: Theme.railPosterWidth)
            }
            if !popularPeople.isEmpty {
                peopleRow(title: "Popular People", people: popularPeople).padding(.top, -12)
            }
            if !movieGenres.isEmpty || !seriesGenres.isEmpty {
                genreGrid
            }
        }
        .padding(.vertical, 16)
    }

    private enum LandingSection: Sendable {
        case trendingMovies([MediaItem]), trendingSeries([MediaItem]), picks([MediaItem])
        case people([TMDBRef]), movieGenres([TMDBRef]), seriesGenres([TMDBRef])
    }

    private func loadDiscover() async {
        let tmdb = model.tmdb
        let revision = model.accountsRevision
        guard tmdb.isConfigured, !didLoadDiscovery else { return }
        await withTaskGroup(of: LandingSection.self) { group in
            group.addTask { .trendingMovies((try? await tmdb.list(.trendingMovies)) ?? []) }
            group.addTask { .trendingSeries((try? await tmdb.list(.trendingSeries)) ?? []) }
            group.addTask { .people((try? await tmdb.popularPeople()) ?? []) }
            group.addTask { .movieGenres((try? await tmdb.genres(kind: .movie)) ?? []) }
            group.addTask { .seriesGenres((try? await tmdb.genres(kind: .series)) ?? []) }
            group.addTask {
                async let movies = try? tmdb.list(.topRatedMovies)
                async let series = try? tmdb.list(.topRatedSeries)
                let (movieItems, showItems) = await (movies, series)
                let films = movieItems ?? []
                let shows = showItems ?? []
                let combined = if films.isEmpty || shows.isEmpty { films + shows }
                    else { Array(zip(films, shows).flatMap { [$0, $1] }) }
                return .picks(Array(combined.prefix(8)))
            }
            for await section in group {
                guard !Task.isCancelled, query.isEmpty, model.accountsRevision == revision else {
                    group.cancelAll()
                    return
                }
                switch section {
                case .trendingMovies(let items): trendingMovies = items; loadedLandingSections.insert("movies")
                case .trendingSeries(let items): trendingSeries = items; loadedLandingSections.insert("shows")
                case .picks(let items): picks = items; loadedLandingSections.insert("picks")
                case .people(let items): popularPeople = items
                case .movieGenres(let items): movieGenres = items
                case .seriesGenres(let items): seriesGenres = items
                }
            }
            if !Task.isCancelled, query.isEmpty, model.accountsRevision == revision { didLoadDiscovery = true }
        }
    }

    private func search(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { results = []; people = []; message = nil; isSearching = false; return }
        isSearching = true
        defer { if !Task.isCancelled { isSearching = false } }
        message = nil

        let tmdb = model.tmdb
        if tmdb.isConfigured {
            do {
                let found = try await tmdb.searchAll(text)
                guard !Task.isCancelled else { return }
                results = found.titles
                people = found.people
            } catch {
                guard !Task.isCancelled else { return }
                results = []
                people = []
                message = error.localizedDescription
            }
            return
        }

        // Without TMDB, search through addon catalogs that support it (Cinemeta and friends).
        let client = model.addonClient
        let catalogs = model.addons.filter(\.enabled).flatMap { addon in
            addon.manifest.catalogs.filter(\.supportsSearch).map { (addon, $0) }
        }
        let found = await withTaskGroup(of: (Int, [MediaItem]).self) { group in
            func enqueue(_ index: Int) {
                let (addon, catalog) = catalogs[index]
                group.addTask {
                    let metas = try? await client.catalog(from: addon, catalog: catalog, search: text)
                    return (index, metas?.map(\.mediaItem) ?? [])
                }
            }
            let initial = min(4, catalogs.count)
            for index in 0..<initial { enqueue(index) }
            var next = initial
            var batches: [(Int, [MediaItem])] = []
            for await batch in group {
                if Task.isCancelled { group.cancelAll(); break }
                batches.append(batch)
                if next < catalogs.count { enqueue(next); next += 1 }
            }
            return batches.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
        }
        guard !Task.isCancelled else { return }
        var seen = Set<String>()
        people = []
        results = found.filter { seen.insert($0.id).inserted }
        if results.isEmpty && model.addons.isEmpty {
            message = "Add a TMDB token or install a catalog addon (such as Cinemeta) in Settings to search."
        }
    }
}

#if os(macOS)
private struct MacTitleSearchField: NSViewRepresentable {
    @Binding var query: String

    func makeCoordinator() -> Coordinator { Coordinator(query: $query) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = AutoFocusSearchField()
        field.placeholderString = String(localized: "Search Nextup")
        field.setAccessibilityLabel(String(localized: "Search Nextup"))
        field.controlSize = .large
        field.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large))
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.query = $query
        if field.stringValue != query { field.stringValue = query }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var query: Binding<String>
        init(query: Binding<String>) { self.query = query }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            if query.wrappedValue != field.stringValue { query.wrappedValue = field.stringValue }
        }
    }

    private final class AutoFocusSearchField: NSSearchField {
        private var focused = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !focused else { return }
            Task { @MainActor [weak self, weak window] in
                guard let self, let window, self.window === window, !self.focused else { return }
                self.focused = window.makeFirstResponder(self)
            }
        }
    }
}
#endif

enum SearchScope: String, CaseIterable, Identifiable {
    case titles, torrents
    var id: String { rawValue }
    var title: String { self == .titles ? "Titles" : "Torrents" }
    var prompt: String { self == .titles ? "Search Nextup" : "Search Providers" }
}

/// Name search across the torrent providers, like the Flutter app's Torrent Search.
private struct TorrentResultsList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.play) private var play
    let query: String
    let results: [TorrentResult]
    let note: String?
    let isSearching: Bool
    @State private var working: String?
    @State private var failure: String?

    var body: some View {
        List {
            if results.isEmpty {
                ContentUnavailableView {
                    Label(query.isEmpty || isSearching ? "Torrents" : "No Torrents", systemImage: "magnifyingglass")
                } description: {
                    Text(note ?? (query.isEmpty ? "Search every provider by name." : isSearching ? "Asking providers…" : "Try other words."))
                }
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(results) { result in
                        Button { open(result, download: false) } label: { TorrentRow(result: result, working: working == result.id) }
                            .buttonStyle(.plain)
                            .contextMenu { menu(result) }
                            .swipeActions(edge: .trailing) {
                                Button { open(result, download: true) } label: { Label("Download", systemImage: "arrow.down.circle") }
                                    .tint(.blue)
                            }
                    }
                } footer: {
                    Text([("\(results.count) torrents"), note].compactMap { $0 }.joined(separator: " · "))
                }
            }
        }
        .overlay(alignment: .top) { if isSearching && !results.isEmpty { ProgressView().padding() } }
        .alert("Couldn't Open Torrent", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    @ViewBuilder
    private func menu(_ result: TorrentResult) -> some View {
        Button { open(result, download: false) } label: { Label("Play", systemImage: "play") }
        Button { open(result, download: true) } label: { Label("Download", systemImage: "arrow.down.circle") }
        Button { Clipboard.copy(result.stream.magnet ?? "") } label: { Label("Copy Magnet Link", systemImage: "link") }
    }

    /// Resolves through the connected debrid service, then plays or downloads the largest video.
    private func open(_ result: TorrentResult, download: Bool) {
        guard working == nil else { return }
        let item = MediaItem(kind: .movie, title: result.name)
        let target = SourceTarget(item: item, intent: download ? .download : .play)
        working = result.id
        Task {
            defer { working = nil }
            do {
                let resolved = try await model.resolve(result.stream, for: target)
                if download {
                    model.downloads.start(url: resolved.url, item: item, season: nil, episode: nil,
                                          episodeTitle: nil, filename: resolved.filename)
                } else {
                    play?.callAsFunction(PlaybackRequest(url: resolved.url, item: item, sourceLabel: result.engine))
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

private struct TorrentRow: View {
    let result: TorrentResult
    let working: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(result.name).font(.subheadline.weight(.medium)).lineLimit(3)
                HStack(spacing: 10) {
                    if let seeders = result.seeders {
                        Label("\(seeders)", systemImage: "person.2.fill").foregroundStyle(seeders > 0 ? Color.green : Color.secondary)
                    }
                    if let size = Format.bytes(result.sizeBytes) { Label(size, systemImage: "internaldrive") }
                    if let date = result.uploaded { Text(date, format: .dateTime.year().month().day()) }
                    Text(result.engine)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            }
            Spacer(minLength: 0)
            if working { ProgressView() }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}
