import SwiftUI
import NextupKit

enum AppSection: String, CaseIterable, Hashable, Identifiable {
    case home, discover, downloads, search, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .discover: return "Discover"
        case .downloads: return "Downloads"
        case .search: return "Search"
        case .settings: return "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .discover: return "safari"
        case .downloads: return "arrow.down.circle"
        case .search: return "magnifyingglass"
        case .settings: return "gearshape"
        }
    }
}

/// One navigation model for every device. The adaptable tab view is a floating Liquid Glass
/// tab bar on iPhone, and a sidebar on iPad and Mac. Search is the system search tab.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync
    @Environment(\.openURL) private var openURL
    @State private var selection: AppSection = .home
    #if os(macOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchDepths: [AppSection: Int] = [:]
    private enum MacWelcome: String, Identifiable {
        case setup, savedConnections
        var id: Self { self }
    }

    @State private var macWelcome: MacWelcome?
    #endif
    /// The pages open in each tab.
    @State private var paths: [AppSection: NavigationPath] = [:]
    /// First launch shows the welcome setup once.
    static let welcomeCompletedKey = "hasSeenWelcome"
    @AppStorage(Self.welcomeCompletedKey) private var hasSeenWelcome = false

    var body: some View {
        TabView(selection: tab) {
            Tab(AppSection.home.title, systemImage: AppSection.home.symbol, value: AppSection.home) {
                sectionStack(.home)
            }
            Tab(AppSection.discover.title, systemImage: AppSection.discover.symbol, value: AppSection.discover) {
                sectionStack(.discover)
            }
            Tab(AppSection.downloads.title, systemImage: AppSection.downloads.symbol, value: AppSection.downloads) {
                sectionStack(.downloads)
            }
            #if os(iOS)
            Tab(value: AppSection.search, role: .search) {
                sectionStack(.search)
            }
            #endif
        }
        #if os(macOS)
        // Mac: the tabs sit in the toolbar as a glass segmented control.
        .tabViewStyle(.automatic)
        #else
        // iPhone: floating glass tab bar. iPad: tab bar that can turn into a sidebar.
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .sheet(isPresented: Binding(get: { model.showingSettings }, set: { model.showingSettings = $0 })) {
            NavigationStack {
                SettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { model.showingSettings = false }
                        }
                    }
            }
            .environment(model)
            .environment(sync)
        }
        #endif
        .environment(\.play, playAction)
        #if os(macOS)
        // Playback takes over the window; the title beneath stays mounted for a smooth return.
        .allowsHitTesting(model.nowPlaying == nil && model.preparingPlayback == nil)
        .accessibilityHidden(model.nowPlaying != nil || model.preparingPlayback != nil)
        .overlay {
            if let request = model.nowPlaying {
                InlinePlayer(request: request)
                    .id(request.id)
                    .transition(.opacity)
            }
        }
        .toolbar(model.nowPlaying == nil && model.preparingPlayback == nil ? .automatic : .hidden, for: .windowToolbar)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.nowPlaying != nil)
        #endif
        .overlay {
            if let preparing = model.preparingPlayback {
                PlaybackLoadingView(item: preparing.item, logoURL: preparing.logoURL, subtitle: preparing.subtitle,
                                    message: preparing.message) { model.cancelPreparingPlayback() }
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.preparingPlayback)
        .overlay(alignment: .bottom) {
            if let change = model.resumeUndo {
                HStack(spacing: 12) {
                    Text("Hidden from Continue Watching")
                    Button("Undo") { model.undoResumeHide(change) }
                    Button("Dismiss", systemImage: "xmark") { model.resumeUndo = nil }
                        .labelStyle(.iconOnly)
                }
                .padding(12)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 14)
                .task(id: change.updatedAt) {
                    do { try await Task.sleep(for: .seconds(12)) } catch { return }
                    if model.resumeUndo == change { model.resumeUndo = nil }
                }
            }
        }
        .onChange(of: model.profileSyncRequest) {
            Task { await sync.requestProfileSync() }
        }
        #if os(macOS)
        .onAppear(perform: offerMacWelcome)
        .sheet(item: $macWelcome, onDismiss: { hasSeenWelcome = true }) { welcome in
            if welcome == .savedConnections {
                MacSavedConnectionsWelcome(onFinish: finishWelcome)
                    .environment(sync)
            } else {
                WelcomeView(onFinish: finishWelcome)
                    .environment(model)
                    .environment(sync)
            }
        }
        .background(MacWidgetRefreshView())
        .onOpenURL(perform: openWidgetURL)
        .focusedSceneValue(\.sectionSelection, Binding(
            get: { selection },
            set: { chosen in
                if chosen == .search { openMacSearch(in: selection) }
                else { tab.wrappedValue = chosen }
            }
        ))
        #else
        .sheet(isPresented: Binding(get: { !hasSeenWelcome }, set: { if !$0 { hasSeenWelcome = true } })) {
            WelcomeView(onFinish: { hasSeenWelcome = true })
                .environment(model)
                .environment(sync)
        }
        .alert("Can't play this stream",
               isPresented: Binding(get: { model.playbackFailure != nil }, set: { if !$0 { model.playbackFailure = nil } }),
               presenting: model.playbackFailure) { failure in
            ForEach(ExternalPlayer.options(for: failure.request.url)) { option in
                Button("Open in \(option.name)") { openURL(option.url) }
            }
            Button("Copy Link") { Clipboard.copy(failure.request.url.absoluteString) }
            Button("Close", role: .cancel) {}
        } message: { failure in
            Text(failure.message)
        }
        .alert("Update Available",
               isPresented: Binding(get: { model.updates.prompt != nil }, set: { if !$0 { model.updates.prompt = nil } }),
               presenting: model.updates.prompt) { release in
            Button("Update") {
                model.updates.prompt = nil
                openURL.firstAccepted(model.updates.installURLs(for: release))
            }
            Button("Later", role: .cancel) { model.updates.skip(release) }
        } message: { release in
            Text(UpdateChecker.summary(of: release, current: model.updates.currentVersion))
        }
        #endif
    }

    private func sectionStack(_ section: AppSection) -> SectionStack {
        #if os(macOS)
        SectionStack(section: section, path: path(section),
                     showsMacSearch: searchDepths[section] != paths[section]?.count || searchDepths[section] == nil,
                     openMacSearch: { openMacSearch(in: section) })
        #else
        SectionStack(section: section, path: path(section))
        #endif
    }

    #if os(macOS)
    private func offerMacWelcome() {
        guard macWelcome == nil else { return }
        if sync.needsSavedConnectionPrompt, !sync.hasOfferedConnectionRecovery {
            // Only interrupt when there is a saved connection that requires attention.
            // Not Now dismisses this launch; it does not pretend the vault was unlocked.
            sync.hasOfferedConnectionRecovery = true
            hasSeenWelcome = true
            macWelcome = .savedConnections
        } else if !hasSeenWelcome {
            macWelcome = .setup
        }
    }

    private func finishWelcome() {
        hasSeenWelcome = true
        macWelcome = nil
    }

    private func openWidgetURL(_ url: URL) {
        guard let destination = NextupWidgetDestination(url) else { return }
        let shelf = destination.shelf
        var route = NavigationPath()
        if let cardID = destination.cardID,
           let card = destination.card ?? NextupWidgetSnapshot.load().rows[shelf]?.first(where: { $0.id == cardID }),
           let kind = MediaKind(rawValue: card.mediaKind) {
            let item = model.widgetMedia(for: shelf, id: cardID) ??
                MediaItem(kind: kind, tmdbID: card.tmdbID, imdbID: card.imdbID, title: card.title, year: card.year)
            if shelf == .upNext || shelf == .resume,
               let episode = makeResumeEpisodeRoute(item, season: card.season, episode: card.episode, title: nil) {
                route.append(episode)
            } else {
                route.append(item)
            }
        } else if shelf == .watchlist || shelf == .doubleFeature {
            route.append(BrowseSource.watchlist)
        }
        paths[.home] = route
        searchDepths[.home] = nil
        selection = .home
    }

    private func openMacSearch(in section: AppSection) {
        var current = paths[section] ?? NavigationPath()
        if let depth = searchDepths[section], current.count >= depth {
            if current.count > depth { current.removeLast(current.count - depth) }
        } else {
            current.append(MacSearchRoute.search)
            searchDepths[section] = current.count
        }
        paths[section] = current
    }
    #endif

    private func path(_ section: AppSection) -> Binding<NavigationPath> {
        Binding(get: { paths[section] ?? NavigationPath() }, set: { updated in
            paths[section] = updated
            #if os(macOS)
            if let depth = searchDepths[section], updated.count < depth { searchDepths[section] = nil }
            #endif
        })
    }

    /// Choosing the tab that is already open goes back one page, like the Back button.
    private var tab: Binding<AppSection> {
        Binding(get: { selection }, set: { chosen in
            guard chosen == selection else { selection = chosen; return }
            // On iPhone and iPad the system already does its own version: back to the tab's first page.
            #if os(macOS)
            if let path = paths[chosen], !path.isEmpty {
                var updated = path
                updated.removeLast()
                self.path(chosen).wrappedValue = updated
            }
            #endif
        })
    }

    private var playAction: PlayAction {
        PlayAction(model: model)
    }
}

#if os(macOS)
private enum MacSearchRoute: Hashable { case search }
#endif

/// A navigation stack per section, with the shared title destination.
struct SectionStack: View {
    @Environment(AppModel.self) private var model
    let section: AppSection
    @Binding var path: NavigationPath
    #if os(macOS)
    var showsMacSearch = true
    var openMacSearch: () -> Void = {}
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Namespace private var titleArtworkNamespace
    #endif

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch section {
                case .home: HomeView()
                case .discover: DiscoverView()
                case .downloads: DownloadsView()
                case .search: SearchView()
                case .settings: SettingsView()
                }
            }
            #if os(macOS)
            .toolbar {
                if showsMacSearch {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: openMacSearch) {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                        .help("Search Nextup")
                    }
                }
            }
            .navigationDestination(for: MacSearchRoute.self) { _ in SearchView() }
            #endif
            .navigationDestination(for: MediaItem.self) { item in
                TitleDetailView(item: item, seed: model.cachedDetailHeader(item))
            }
            #if os(iOS)
            .navigationDestination(for: ArtworkTitleRoute.self) { route in
                let page = TitleDetailView(item: route.item, matchedArtwork: route.source?.artwork, seed: model.cachedDetailHeader(route.item))
                if let source = route.source, !reduceMotion {
                    page.navigationTransition(.zoom(sourceID: source, in: titleArtworkNamespace))
                } else {
                    page
                }
            }
            #endif
            .navigationDestination(for: SpotlightTitleRoute.self) { route in
                TitleDetailView(item: route.item, handoff: route.handoff,
                                animateHandoff: route.inPlace && !reduceMotion, matchedArtwork: route.item.backdropURL, seed: model.cachedDetailHeader(route.item))
            }
            .navigationDestination(for: EpisodeTitleRoute.self) { route in
                TitleDetailView(item: route.item, focusedEpisode: route.episode,
                                prefersFocusedPlayback: route.prefersFocusedPlayback, seed: model.cachedDetailHeader(route.item))
            }
            .navigationDestination(for: AppPage.self) { AppPageView(page: $0) }
            .navigationDestination(for: BrowseSource.self) { source in
                switch source {
                case .watchlist: WatchlistView()
                case .allWatchlists: WatchlistView(includesTrackers: true)
                default: BrowseView(source: source)
                }
            }
        }
        .environment(\.pageDepth, path.count)
        #if os(iOS)
        .environment(\.titleArtworkNamespace, reduceMotion ? nil : titleArtworkNamespace)
        #endif
        .environment(\.openSpotlightTitle) { route in
            guard path.isEmpty else { return }
            guard route.inPlace, !reduceMotion else {
                path.append(route)
                return
            }
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { path.append(route) }
        }
    }
}

extension EnvironmentValues {
    /// How many pages are open over this tab's first one.
    @Entry var pageDepth = 0
    @Entry var openSpotlightTitle: (SpotlightTitleRoute) -> Void = { _ in }
    #if os(iOS)
    @Entry var titleArtworkNamespace: Namespace.ID? = nil
    #endif
}

/// Identifies the exact artwork instance, even when the same title appears on multiple
/// Spotlight pages or in multiple rows.
struct TitleArtworkSource: Hashable {
    let placement: String
    let titleID: String
    let artwork: URL
}

#if os(iOS)
struct ArtworkTitleRoute: Hashable {
    let item: MediaItem
    let source: TitleArtworkSource?
}
#endif

/// A separate route keeps Spotlight's preloaded frame out of the card zoom path.
struct SpotlightTitleRoute: Hashable {
    let item: MediaItem
    let handoff: HeroHandoff?
    let inPlace: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.inPlace == rhs.inPlace
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(item)
        hasher.combine(inPlace)
    }
}

extension View {
    func titleArtworkSource(_ source: TitleArtworkSource?) -> some View {
        modifier(TitleArtworkTransitionSource(source: source))
    }
}

private struct TitleArtworkTransitionSource: ViewModifier {
    let source: TitleArtworkSource?
    #if os(iOS)
    @Environment(\.titleArtworkNamespace) private var namespace
    #endif

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if let source, let namespace {
            content.matchedTransitionSource(id: source, in: namespace)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    /// A sparse page should center its message relative to the window, not to the start of a scroll view.
    @ViewBuilder
    func nextupCenteredEmptyState() -> some View {
        #if os(macOS)
        self
            .frame(maxWidth: 420)
            .padding(.horizontal, 24)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        #else
        self
        #endif
    }
}

/// The glass gear in the top corner. Settings is a sheet on iPhone/iPad and the Settings window on the Mac.
struct SettingsToolbarItem: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            #if os(macOS)
            OpenSettingsButton { Image(systemName: "gearshape") }
                .help("Settings")
            #else
            Button { model.showingSettings = true } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("Settings")
            #endif
        }
    }
}

/// Opens the player the native way on each platform.
@MainActor
struct PlayAction {
    let model: AppModel

    func callAsFunction(_ request: PlaybackRequest) {
        #if os(macOS)
        model.nowPlaying = request
        #else
        NativePlayer.present(request, model: model)
        #endif
    }
}

private struct PlayActionKey: EnvironmentKey {
    static let defaultValue: PlayAction? = nil
}

extension EnvironmentValues {
    /// `play(request)` from any screen: full screen on iPhone/iPad, a new window on the Mac.
    var play: PlayAction? {
        get { self[PlayActionKey.self] }
        set { self[PlayActionKey.self] = newValue }
    }
}

extension OpenURLAction {
    /// Tries each link in turn until one opens: SideStore, then AltStore, then the IPA in the browser.
    func firstAccepted(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let rest = Array(urls.dropFirst())
        self(first) { accepted in
            if !accepted { firstAccepted(rest) }
        }
    }
}
