import Foundation
import Observation
import NextupKit

/// App-wide state shared by every screen on iPhone, iPad and Mac.
@MainActor
@Observable
final class AppModel {
    #if NEXTUP_MAC_TRIAL
    // Keep both namespaces isolated from the regular app and any other trial bundle.
    private static let trialKeychainPrefix = Bundle.main.bundleIdentifier ?? "com.alehaaaa.nextup.native.trial"
    static func makeTrialAccess() -> TrialAccess {
        TrialAccess(store: MacTrialKeychainStore(service: trialKeychainPrefix + ".access.v2",
                                                legacy: trialKeychainPrefix + ".access.v1"))
    }
    let trialAccess = AppModel.makeTrialAccess()
    let trialInvite: TrialInviteClient? = {
        guard let origin = Bundle.main.object(forInfoDictionaryKey: "NXTrialInviteOrigin") as? String else { return nil }
        return TrialInviteClient(origin: origin)
    }()
    private(set) var trialStatus: TrialAccess.Status = .notStarted
    private(set) var hasTrialTMDB = false

    func refreshTrial() {
        let status = trialAccess.status
        let hasMetadata = trialAccess.tmdbToken() != nil
        guard trialStatus != status || hasTrialTMDB != hasMetadata else { return }
        trialStatus = status
        hasTrialTMDB = hasMetadata
        accountsRevision += 1
    }
    #endif

    let secrets: SecretStoring
    let defaults: DefaultsStore
    let progress: WatchProgressStore
    let posterArtwork = CardPosterResolver()
    @ObservationIgnored var detailHeaderCache: [String: DetailHeaderSeed] = [:]
    @ObservationIgnored var warmingDetailHeaders: Set<String> = []
    @ObservationIgnored var detailHeaderPrefetches: [Date] = []
    var resumeUndo: ResumeVisibility?
    var resumeVisibilityRevision = 0
    var profileSyncRequest = 0
    let addonClient = AddonClient()
    let trakt: TraktClient
    let simkl: SimklClient
    let mdblist: MDBListClient
    /// The user's MDBList lists, for Discover and Home. Loaded by `refreshMDBListLists()`.
    var mdblistLists: [MDBListClient.UserList] = []
    /// Your Trakt lists and the ones you liked, for Discover and Home. Loaded by `refreshTraktLists()`.
    var traktLists: [TraktList] = []
    /// Popular public Trakt lists, for Discover.
    var traktPopularLists: [TraktList] = []
    /// Everything watched: Trakt's full history plus this device's. Saved to a file on change.
    var watchedHistory: WatchedHistory {
        didSet {
            watchedSeriesByID = watchedHistory.watchedSeriesIndex()
            historyStore.update { [watchedHistory] in $0 = watchedHistory }
        }
    }
    private(set) var watchedSeriesByID: [String: Set<String>]
    var seriesCardCoverage: [Int: (at: Date, value: SeriesWatchCoverage?)] = [:]
    @ObservationIgnored var seriesCoverageRequests: [Int: Task<Void, Never>] = [:]
    let historyStore = WatchedHistoryStore()
    /// When Trakt's activity was last checked, so foregrounding the app often doesn't refetch.
    @ObservationIgnored var historyCheckedAt: Date?
    let manualHistoryStore = ManualHistoryOutboxStore()
    var manualHistoryPending: [ManualHistoryEdit] = []
    var manualHistoryBlocked: Set<HistoryTracker> = []
    var manualHistoryStorageFailed = false
    @ObservationIgnored var manualHistoryLoadFailed = false
    @ObservationIgnored var manualHistoryTimer: Task<Void, Never>?
    @ObservationIgnored var manualHistorySending = false
    @ObservationIgnored var manualHistoryRetry = 0
    @ObservationIgnored var historyRefresh: Task<Void, Never>?
    @ObservationIgnored var historyRefreshRevision: Int?
    enum TraktHistoryStatus: Equatable { case notChecked, syncing, synced, failed, reconnect }
    var traktHistoryStatus: TraktHistoryStatus = .notChecked
    /// Trakt's Up Next and hidden shows, worked out once per history change.
    /// What follows each finished episode in Continue Watching, by the finished one's key.
    var nextEpisodes: [String: NextEpisode] = [:]
    @ObservationIgnored var upNextCache: (activity: String, entries: [TraktPausedEntry])?
    /// Which watched titles the "Because You Watched" rows start from; changes every launch and refresh.
    @ObservationIgnored var becauseRotation = Int.random(in: 0..<997)
    let downloads: DownloadManager

    var addons: [InstalledAddon] { didSet { defaults.save(addons, key: Keys.addons); settingsChanged() } }
    var preferredDebrid: DebridService? {
        didSet { defaults.defaults.set(preferredDebrid?.rawValue, forKey: Keys.preferredDebrid) }
    }
    var preferences: Preferences {
        didSet {
            defaults.save(preferences, key: Keys.preferences)
            downloads.allowsCellular = preferences.downloadOverCellular
            // Home's setup travels with sync, so a change to it is a settings change.
            if preferences.homeLayout != oldValue.homeLayout { settingsChanged() }
            if !applyingSync, preferences.syncedSources != oldValue.syncedSources {
                defaults.defaults.set(Date(), forKey: Keys.sourcePreferencesChangedAt)
            }
            if !applyingSync, preferences.syncedRatings != oldValue.syncedRatings {
                let prior = defaults.defaults.object(forKey: Keys.ratingPreferencesChangedAt) as? Date ?? .distantPast
                defaults.defaults.set(max(Date(), prior.addingTimeInterval(0.001)), forKey: Keys.ratingPreferencesChangedAt)
                profileSyncRequest += 1
            }
        }
    }
    var directorFollows: [DirectorFollow] {
        didSet { defaults.save(directorFollows, key: Keys.followedDirectors) }
    }
    /// Saved on this device; shown as Home rows and in Discover.
    var favorites: [MediaItem] { didSet { defaults.save(favorites, key: Keys.favorites); settingsChanged() } }
    var watchlist: [MediaItem] { didSet { defaults.save(watchlist, key: Keys.watchlist); settingsChanged() } }
    /// The connected trackers' watchlists as last loaded; a service missing here hasn't loaded (or failed).
    var remoteWatchlists: [WatchlistService: [MediaItem]] = [:]
    @ObservationIgnored var remoteWatchlistsLoaded: (at: Date, accounts: Int)?
    /// iPhone/iPad open Settings as a sheet from the gear button; the Mac uses its Settings window.
    var showingSettings = false
    /// The stream playing inside the main window on the Mac.
    var nowPlaying: PlaybackRequest? {
        // The player covers the loading screen with its own; never leave this one on top of it.
        didSet { if nowPlaying != nil { preparingTask = nil; preparingPlayback = nil } }
    }
    /// A source being found for Play: shown full screen until the player opens.
    var preparingPlayback: PlaybackPreparation?
    @ObservationIgnored var preparingTask: Task<Void, Never>?

    func cancelPreparingPlayback() {
        preparingTask?.cancel()
        preparingTask = nil
        preparingPlayback = nil
    }
    /// Newer builds in the SideStore source; checked on launch and from Settings → About.
    let updates = UpdateChecker()

    /// Bumped when Continue Watching changes so rails reload.
    private(set) var progressRevision = 0
    @ObservationIgnored private var progressSnapshot: (revision: Int, entries: [WatchProgress])?
    /// Reuse the paused movies that Home already fetches; tiles never start tracker requests.
    var traktMovieCardProgress: (accounts: Int, entries: [TraktPausedEntry])?
    /// Bumped when an account or token changes.
    private(set) var accountsRevision = 0

    /// What each Home row last loaded, so rows keep their titles while they reload.
    @ObservationIgnored var episodeStillCache = EpisodeStillCache()
    @ObservationIgnored var homeRowCache: [String: HomeRowState] = [:]
    #if os(macOS)
    var tasteShelfRevision = 0
    var widgetSpotlight: (account: Int, titles: [MediaItem])?
    var widgetTraktResume: (account: Int, entries: [TraktPausedEntry])?
    #endif
    @ObservationIgnored lazy var publicHomeRowSnapshots =
        defaults.load([String: PublicHomeRowSnapshot].self, key: PublicHomeRowSnapshot.storageKey) ?? [:]
    /// Shows whose auto-downloads are being topped up right now.
    @ObservationIgnored var autoDownloadsRunning: Set<String> = []
    @ObservationIgnored var autoDownloadsPending: Set<String> = []
    @ObservationIgnored var autoDownloadBatchRunning = false
    /// A Downloads folder scan is running; another request runs it once more afterwards.
    @ObservationIgnored var folderSyncRunning = false
    @ObservationIgnored var folderSyncAgain = false
    /// The finished episode each show last topped up after, so it happens once per episode.
    @ObservationIgnored var autoDownloadTriggers: [String: String] = [:]

    /// A stream the system player could not open; Root shows a system alert offering other players.
    var playbackFailure: PlaybackFailure?

    #if os(macOS)
    static func personalKeychain() -> MacConnectionKeychain {
        #if NEXTUP_MAC_TRIAL
        MacConnectionKeychain(service: trialKeychainPrefix + ".personal.v1")
        #else
        MacConnectionKeychain()
        #endif
    }
    func keychainAccessChanged() {
        historyCheckedAt = nil
        accountsRevision += 1
    }
    #else
    static func personalKeychain() -> KeychainSecretStore { KeychainSecretStore() }
    #endif

    init(secrets: SecretStoring? = nil, defaults: DefaultsStore = DefaultsStore()) {
        let secrets = secrets ?? Self.personalKeychain()
        self.secrets = secrets
        self.defaults = defaults
        self.progress = WatchProgressStore(store: defaults)
        self.trakt = TraktClient(secrets: secrets)
        self.simkl = SimklClient(secrets: secrets)
        self.mdblist = MDBListClient(secrets: secrets)
        self.downloads = DownloadManager(defaults: defaults)
        let history = WatchedHistoryStore().history
        self.watchedHistory = history
        self.watchedSeriesByID = history.watchedSeriesIndex()
        self.addons = defaults.load([InstalledAddon].self, key: Keys.addons) ?? []
        self.directorFollows = DirectorFollow.merged(defaults.load([DirectorFollow].self, key: Keys.followedDirectors) ?? [])
        self.favorites = defaults.load([MediaItem].self, key: Keys.favorites) ?? []
        self.watchlist = defaults.load([MediaItem].self, key: Keys.watchlist) ?? []
        self.preferences = defaults.load(Preferences.self, key: Keys.preferences) ?? Preferences()
        self.preferredDebrid = defaults.defaults.string(forKey: Keys.preferredDebrid).flatMap(DebridService.init(rawValue:))
        downloads.allowsCellular = preferences.downloadOverCellular
        do { manualHistoryPending = try manualHistoryStore.load() }
        catch {
            manualHistoryLoadFailed = true
            manualHistoryStorageFailed = true
            Log.error("Couldn’t load pending history edits: \(Log.describe(error))", "trackers")
        }
        seedBuildTimeTMDBToken()
        downloads.onStart = { [weak self] record in self?.keepForOffline(record) }
        downloads.onFolderChange = { [weak self] in Task { await self?.syncDownloadsFolder() } }
        trakt.setReauthorizationHandler { [weak self] in
            Task { @MainActor in
                guard let self, self.trakt.requiresReauthorization else { return }
                self.accountsRevision += 1
            }
        }
    }

    enum Keys {
        static let addons = "nextup.addons.v1"
        static let preferredDebrid = "nextup.preferredDebrid"
        static let followedDirectors = "nextup.followedDirectors.v1"
        static let favorites = "nextup.favorites.v1"
        static let watchlist = "nextup.watchlist.v1"
        static let settingsChangedAt = "nextup.settingsChangedAt"
        static let preferences = "nextup.preferences.v1"
        static let ratingPreferencesChangedAt = "nextup.ratingPreferencesChangedAt"
        static let sourcePreferencesChangedAt = "nextup.sourcePreferencesChangedAt"
    }

    // MARK: Sync

    /// Set while a synced state is applied, so applying it does not count as a new local change.
    private var applyingSync = false

    private func settingsChanged() {
        guard !applyingSync else { return }
        defaults.defaults.set(Date().timeIntervalSinceReferenceDate, forKey: Keys.settingsChangedAt)
    }

    func ratingPreferencesState() -> SourcePreferencesState<RatingPreferences>? {
        let values = preferences.syncedRatings
        if let changedAt = defaults.defaults.object(forKey: Keys.ratingPreferencesChangedAt) as? Date {
            return .init(changedAt: changedAt, values: values)
        }
        return values == RatingPreferences() ? nil : .init(changedAt: .distantPast, values: values)
    }

    func applyRatingPreferences(_ state: SourcePreferencesState<RatingPreferences>) {
        applyingSync = true
        defer { applyingSync = false }
        if preferences.syncedRatings != state.values { preferences.syncedRatings = state.values }
        defaults.defaults.set(state.changedAt, forKey: Keys.ratingPreferencesChangedAt)
    }

    func sourcePreferencesState() -> SourcePreferencesState<Preferences.SyncedSources>? {
        let values = preferences.syncedSources
        if let changedAt = defaults.defaults.object(forKey: Keys.sourcePreferencesChangedAt) as? Date {
            return .init(changedAt: changedAt, values: values)
        }
        // Before this release Nextup didn't date edits to these settings. Seed customized
        // settings only if the server doesn't already have them; never upload untouched defaults.
        return values == Preferences().syncedSources ? nil : .init(changedAt: .distantPast, values: values)
    }

    func applySourcePreferences(_ state: SourcePreferencesState<Preferences.SyncedSources>) {
        applyingSync = true
        defer { applyingSync = false }
        if preferences.syncedSources != state.values { preferences.syncedSources = state.values }
        defaults.defaults.set(state.changedAt, forKey: Keys.sourcePreferencesChangedAt)
    }

    func syncState() -> SyncState {
        var values: [String: String] = [:]
        for key in SecretKey.synced { if let value = secrets.string(for: key), !value.isEmpty { values[key] = value } }
        var state = SyncState(settingsChangedAt: Date(timeIntervalSinceReferenceDate: defaults.defaults.double(forKey: Keys.settingsChangedAt)),
                              addons: addons, favorites: favorites, watchlist: watchlist,
                              secrets: values, progress: progress.syncSnapshot())
        let visibility = progress.visibility()
        state.resumeVisibility = visibility.isEmpty ? nil : visibility
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        state.homeLayout = try? encoder.encode(preferences.homeLayout)
        return state
    }

    func apply(_ state: SyncState, preservingTrakt: Bool = false) {
        applyingSync = true
        defer { applyingSync = false }
        if addons != state.addons { addons = state.addons }
        if favorites != state.favorites { favorites = state.favorites }
        if watchlist != state.watchlist { watchlist = state.watchlist }
        // Older sync files have no Home setup: keep this device's.
        if let data = state.homeLayout, let layout = try? JSONDecoder().decode(Preferences.HomeLayout.self, from: data),
           layout != preferences.homeLayout {
            preferences.homeLayout = layout
        }
        for key in SecretKey.synced where secrets.string(for: key) != state.secrets[key] {
            if key == SecretKey.traktSession {
                if !preservingTrakt {
                    let before = trakt.session
                    trakt.applySyncedSession(state.secrets[key])
                    if trakt.session != before {
                        historyCheckedAt = nil
                        traktHistoryStatus = .notChecked
                    }
                }
                continue
            }
            secrets.set(state.secrets[key], for: key)
        }
        defaults.defaults.set(state.settingsChangedAt.timeIntervalSinceReferenceDate, forKey: Keys.settingsChangedAt)
        progress.replaceAll(state.progress)
        if let visibility = state.resumeVisibility, !visibility.isEmpty {
            progress.setVisibility(visibility)
            resumeVisibilityRevision += 1
        }
        progressRevision += 1
        accountsRevision += 1
    }

    // MARK: Metadata

    var tmdb: TMDBClient {
        let secrets = self.secrets
        #if NEXTUP_MAC_TRIAL
        if let personal = secrets.string(for: SecretKey.tmdbToken), !personal.isEmpty {
            return TMDBClient { secrets.string(for: SecretKey.tmdbToken) }
        }
        let access = trialAccess
        return TMDBClient(http: TrialNetwork.http) { access.tmdbToken() }
        #else
        return TMDBClient { secrets.string(for: SecretKey.tmdbToken) }
        #endif
    }

    var hasTMDB: Bool {
        #if NEXTUP_MAC_TRIAL
        // Observe activation and expiry even though the token itself lives only in the Keychain.
        _ = hasTrialTMDB
        #endif
        return tmdb.isConfigured
    }

    /// Builds pass a token through Info.plist (`NXTMDBToken`, from the TMDB_READ_ACCESS_TOKEN build setting).
    private func seedBuildTimeTMDBToken() {
        guard !hasTMDB,
              let token = Bundle.main.object(forInfoDictionaryKey: "NXTMDBToken") as? String,
              !token.isEmpty, !token.hasPrefix("$(") else { return }
        secrets.set(token, for: SecretKey.tmdbToken)
    }

    func setSecret(_ value: String?, for key: String) {
        secrets.set(value?.trimmingCharacters(in: .whitespacesAndNewlines), for: key)
        accountsChanged()
    }

    /// Tells screens that depend on accounts (Home, Discover) to reload.
    func accountsChanged() {
        accountsRevision += 1
        settingsChanged()
    }

    func traktConnectionChanged() {
        historyCheckedAt = nil
        traktHistoryStatus = .notChecked
        accountsChanged()
    }

    func secret(_ key: String) -> String { secrets.string(for: key) ?? "" }

    // MARK: Debrid

    var configuredDebrid: [DebridService] {
        DebridService.allCases.filter { !(secrets.string(for: $0.secretKey) ?? "").isEmpty }
    }

    /// The service used to play torrents: the preferred one if it is set up, else the first one that is.
    var activeDebrid: DebridProvider? {
        let configured = configuredDebrid
        let service = preferredDebrid.flatMap { configured.contains($0) ? $0 : nil } ?? configured.first
        if let service { return DebridFactory.provider(service, secrets: secrets) }
        #if NEXTUP_MAC_TRIAL
        if trialAccess.allDebridKey() != nil { return TrialDebrid(access: trialAccess) }
        #endif
        return nil
    }

    // MARK: Addons

    static let cinemetaURL = "https://v3-cinemeta.strem.io/manifest.json"

    #if os(macOS)
    @ObservationIgnored private var addingDefaultCinemeta = false
    private static let cinemetaPrepared = "nextup.defaultCinemeta.v1"

    func installCinemetaIfNeeded() async {
        guard !addingDefaultCinemeta, !defaults.defaults.bool(forKey: Self.cinemetaPrepared) else { return }
        if addons.contains(where: { $0.manifest.id == "com.linvo.cinemeta" }) {
            defaults.defaults.set(true, forKey: Self.cinemetaPrepared)
            return
        }
        addingDefaultCinemeta = true
        defer { addingDefaultCinemeta = false }
        guard var addon = try? await addonClient.install(Self.cinemetaURL),
              addon.manifest.id == "com.linvo.cinemeta",
              addon.manifestURL.host == "v3-cinemeta.strem.io",
              !Task.isCancelled,
              !UserDefaults.standard.bool(forKey: MacLocalReset.marker) else { return }
        addon.manifest.resources.removeAll { $0.name != "catalog" && $0.name != "meta" }
        guard !addon.manifest.catalogs.isEmpty else { return }
        if !addons.contains(where: { $0.manifest.id == addon.manifest.id }) {
            addons.append(addon)
        }
        defaults.defaults.set(true, forKey: Self.cinemetaPrepared)
    }
    #endif

    func install(addonURL: String) async throws {
        let addon = try await addonClient.install(addonURL)
        if let index = addons.firstIndex(where: { $0.manifest.id == addon.manifest.id }) {
            addons[index] = addon
        } else {
            addons.append(addon)
        }
    }

    func removeAddons(at offsets: IndexSet) {
        #if os(macOS)
        if offsets.contains(where: { addons.indices.contains($0) && addons[$0].manifest.id == "com.linvo.cinemeta" }) {
            defaults.defaults.set(true, forKey: Self.cinemetaPrepared)
        }
        #endif
        addons.remove(atOffsets: offsets)
    }

    func moveAddons(from source: IndexSet, to destination: Int) {
        addons.move(fromOffsets: source, toOffset: destination)
    }

    // MARK: Providers

    /// Torrent providers (the Flutter app's downloadable search engines).
    let providers = ProviderStore()
    /// Bumped when providers are installed, removed or switched on/off.
    private(set) var providersRevision = 0
    func providersChanged() { providersRevision += 1 }

    /// Addon answers fetched ahead of time (when a title page opens), kept for five minutes.
    /// Used by AppModel+Sources.
    @ObservationIgnored var addonStreamCache: [String: (date: Date, task: Task<StreamLookup, Never>)] = [:]

    // MARK: Favorites and watchlist

    func isFavorite(_ item: MediaItem) -> Bool { favorites.contains { $0.id == item.id } }

    func toggleFavorite(_ item: MediaItem) {
        if isFavorite(item) { favorites.removeAll { $0.id == item.id } } else { favorites.insert(item, at: 0) }
    }

    /// Marks a movie or episode finished: it leaves Continue Watching, joins the watched history,
    /// and the trackers are notified without waiting for them.
    func markWatched(_ item: MediaItem, season: Int? = nil, episode: Int? = nil) {
        setWatched(true, item: item, season: season, episodes: episode.map { [$0] } ?? [])
        guard mdblist.isConfigured else { return }
        let ep = season.flatMap { s in episode.map { (season: s, number: $0) } }
        scrobble(.stop, item: item, episode: ep, progress: 100, trakt: false, simkl: false)
    }

    // MARK: Progress

    func continueWatching() -> [WatchProgress] {
        let revision = progressRevision
        if let progressSnapshot, progressSnapshot.revision == revision { return progressSnapshot.entries }
        let entries = progress.all()
        progressSnapshot = (revision, entries)
        return entries
    }

    func record(_ entry: WatchProgress) {
        progress.record(entry)
        progressRevision += 1
        if entry.isFinished, !(entry.position == 1 && entry.duration == 1) {
            // Played to the end here: the scrobble tells Trakt, so its copy can show it at once.
            let episodes = entry.season.flatMap { s in entry.episode.map { [(season: s, episode: $0)] } } ?? []
            watchedHistory.set(true, item: entry.item, episodes: episodes, alsoTrakt: trakt.isSignedIn)
        }
        // Finishing an episode of a show that keeps its next episodes: queue the one that's now due.
        if entry.season != nil, entry.isFinished, downloads.autoDownloadCount(for: entry.item.id) > 0,
           autoDownloadTriggers[entry.item.id] != entry.playbackKey {
            autoDownloadTriggers[entry.item.id] = entry.playbackKey
            Task { await topUpAutoDownloads(for: entry.item) }
        }
    }

    /// Where this title was left on this device, whichever id it was played by.
    func resumeEntry(for item: MediaItem) -> WatchProgress? {
        let entries = continueWatching()
        return entries.firstIndex(of: item).map { entries[$0] }
    }

    @ObservationIgnored var manualWatchEdit: Task<Void, Never>?

    func queueManualWatchEdit(_ edit: @escaping @MainActor () async -> Void) {
        let previous = manualWatchEdit
        manualWatchEdit = Task {
            await previous?.value
            await edit()
        }
    }

    func removeFromContinueWatching(_ item: MediaItem) {
        progress.remove(item)
        progressRevision += 1
    }
}

/// Everything the player needs, so a Mac player window can be restored from it.
struct PlaybackRequest: Codable, Hashable, Identifiable {
    var url: URL
    var item: MediaItem
    var season: Int?
    var episode: Int?
    var episodeTitle: String?
    var sourceLabel: String?
    /// A separate audio stream to play with `url` (YouTube serves HD video without sound).
    var audioURL: URL? = nil
    /// A trailer or clip: no resume, progress, Trakt, subtitles or Up Next.
    var clip: Bool? = nil

    var id: String { url.absoluteString }
    var isClip: Bool { clip ?? false }

    var displayTitle: String {
        guard let season, let episode else { return item.title }
        return "\(item.title) · " + Episode.formatLine(season: season, episode: episode, title: episodeTitle)
    }

    var playbackKey: String { item.playbackKey(season: season, episode: episode) }
}
