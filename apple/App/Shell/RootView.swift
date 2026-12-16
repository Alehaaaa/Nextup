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
    /// The pages open in each tab.
    @State private var paths: [AppSection: NavigationPath] = [:]
    /// First launch shows the welcome setup once.
    @AppStorage("hasSeenWelcome") private var hasSeenWelcome = false

    var body: some View {
        TabView(selection: tab) {
            Tab(AppSection.home.title, systemImage: AppSection.home.symbol, value: AppSection.home) {
                SectionStack(section: .home, path: path(.home))
            }
            Tab(AppSection.discover.title, systemImage: AppSection.discover.symbol, value: AppSection.discover) {
                SectionStack(section: .discover, path: path(.discover))
            }
            Tab(AppSection.downloads.title, systemImage: AppSection.downloads.symbol, value: AppSection.downloads) {
                SectionStack(section: .downloads, path: path(.downloads))
            }
            Tab(value: AppSection.search, role: .search) {
                SectionStack(section: .search, path: path(.search))
            }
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
        // The player takes over the main window, as in the TV app, instead of opening its own.
        .overlay {
            if let request = model.nowPlaying {
                InlinePlayer(request: request)
                    .id(request.id)
                    .transition(.opacity)
            }
        }
        .toolbar(model.nowPlaying == nil && model.preparingPlayback == nil ? .automatic : .hidden, for: .windowToolbar)
        .animation(.easeInOut(duration: 0.25), value: model.nowPlaying?.id)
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
        .sheet(isPresented: Binding(get: { !hasSeenWelcome }, set: { if !$0 { hasSeenWelcome = true } })) {
            WelcomeView()
                .environment(model)
                .environment(sync)
        }
        #if os(macOS)
        .focusedSceneValue(\.sectionSelection, tab)
        #else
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

    private func path(_ section: AppSection) -> Binding<NavigationPath> {
        Binding(get: { paths[section] ?? NavigationPath() }, set: { paths[section] = $0 })
    }

    /// Choosing the tab that is already open goes back one page, like the Back button.
    private var tab: Binding<AppSection> {
        Binding(get: { selection }, set: { chosen in
            guard chosen == selection else { selection = chosen; return }
            // On iPhone and iPad the system already does its own version: back to the tab's first page.
            #if os(macOS)
            if let path = paths[chosen], !path.isEmpty { paths[chosen]?.removeLast() }
            #endif
        })
    }

    private var playAction: PlayAction {
        PlayAction(model: model)
    }
}

/// A navigation stack per section, with the shared title destination.
struct SectionStack: View {
    @Environment(AppModel.self) private var model
    let section: AppSection
    @Binding var path: NavigationPath
    #if os(iOS)
    @Namespace private var titleArtworkNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            .navigationDestination(for: MediaItem.self) { item in
                #if os(macOS)
                TitleDetailView(item: item, handoff: model.heroHandoff)
                #else
                TitleDetailView(item: item)
                #endif
            }
            #if os(iOS)
            .navigationDestination(for: ArtworkTitleRoute.self) { route in
                let page = TitleDetailView(item: route.item, matchedArtwork: route.source?.artwork)
                if let source = route.source, !reduceMotion {
                    page.navigationTransition(.zoom(sourceID: source, in: titleArtworkNamespace))
                } else {
                    page
                }
            }
            .navigationDestination(for: SpotlightTitleRoute.self) { route in
                TitleDetailView(item: route.item, handoff: route.handoff,
                                animateHandoff: route.inPlace && !reduceMotion, matchedArtwork: route.item.backdropURL)
            }
            #endif
            .navigationDestination(for: EpisodeTitleRoute.self) { route in
                TitleDetailView(item: route.item, focusedEpisode: route.episode,
                                prefersFocusedPlayback: route.prefersFocusedPlayback)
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
        .environment(\.openSpotlightTitle) { route in
            guard route.inPlace, !reduceMotion else {
                path.append(route)
                return
            }
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { path.append(route) }
        }
        #endif
        .environment(\.openInPlace) { item in
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { path.append(item) }
        }
    }
}

extension EnvironmentValues {
    /// How many pages are open over this tab's first one.
    @Entry var pageDepth = 0
    /// Opens a title's page in place, without the system's push: the page animates itself.
    @Entry var openInPlace: (MediaItem) -> Void = { _ in }
    #if os(iOS)
    @Entry var titleArtworkNamespace: Namespace.ID? = nil
    @Entry var openSpotlightTitle: (SpotlightTitleRoute) -> Void = { _ in }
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
#endif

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
