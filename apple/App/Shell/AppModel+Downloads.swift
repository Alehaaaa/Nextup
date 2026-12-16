import Foundation
import NextupKit

extension AppModel {
    /// Fetches the title's page data when a download starts, so its detail page (the same one
    /// Home opens) loads from the cache when the device is offline.
    func keepForOffline(_ record: DownloadRecord) {
        let item = record.item
        Task {
            _ = await ratings(for: item)
            let tmdb = self.tmdb
            guard tmdb.isConfigured else {
                if item.kind == .series, let imdb = item.imdbID {
                    _ = try? await addonClient.meta(from: addons, type: "series", id: imdb)
                }
                return
            }
            var tmdbID = item.tmdbID
            if tmdbID == nil, let imdb = item.imdbID { tmdbID = try? await tmdb.find(imdbID: imdb)?.tmdbID }
            guard let tmdbID else { return }
            _ = try? await tmdb.detail(kind: item.kind, tmdbID: tmdbID)
            if let season = record.season { _ = try? await tmdb.season(tmdbID: tmdbID, number: season) }
        }
    }

    /// Sets how many upcoming episodes a show keeps downloaded (0 turns it off) and queues them.
    func setAutoDownload(_ item: MediaItem, count: Int) {
        downloads.setAutoDownload(item, count: count)
        if count > 0 { Task { await topUpAutoDownloads(for: item) } }
    }

    /// Low-cost for users without auto rules or downloaded episodes eligible for cleanup.
    func topUpAllAutoDownloads() async {
        cleanWatchedDownloads()
        guard !downloads.autoRules.isEmpty, !autoDownloadBatchRunning else { return }
        autoDownloadBatchRunning = true
        defer { autoDownloadBatchRunning = false }
        let account = accountsRevision
        let remote = (try? await traktPaused(includeArtwork: false)) ?? []
        guard !Task.isCancelled, accountsRevision == account else { return }
        for rule in Array(downloads.autoRules.values) {
            guard !Task.isCancelled, accountsRevision == account else { return }
            let paused = remote.first { $0.item.isSameTitle(as: rule.item) }
            await topUpAutoDownloads(for: rule.item, paused: paused)
        }
    }

    /// Start watching from a current local/Trakt pause, or the first episode after the furthest
    /// completed one. Metadata is fetched at most once per season per pass.
    func topUpAutoDownloads(for item: MediaItem, paused: TraktPausedEntry? = nil) async {
        guard downloads.autoDownloadCount(for: item.id) > 0 else { return }
        guard autoDownloadsRunning.insert(item.id).inserted else {
            autoDownloadsPending.insert(item.id)
            return
        }
        defer {
            autoDownloadsRunning.remove(item.id)
            if autoDownloadsPending.remove(item.id) != nil, !Task.isCancelled {
                Task { await topUpAutoDownloads(for: item) }
            }
        }
        let count = downloads.autoDownloadCount(for: item.id)
        let account = accountsRevision
        func stillValid() -> Bool {
            !Task.isCancelled && accountsRevision == account && downloads.autoDownloadCount(for: item.id) == count
        }
        let local = resumeEntry(for: item)
        let localPartial: (season: Int, episode: Int, date: Date)? = local.flatMap { entry in
            guard let season = entry.season, let episode = entry.episode, season > 0,
                  !entry.isFinished, entry.position > 0,
                  !watchedHistory.isWatched(item, season: season, episode: episode, since: entry.updatedAt) else { return nil }
            return (season, episode, entry.updatedAt)
        }
        let traktPartial: (season: Int, episode: Int, date: Date)? = paused.flatMap { entry in
            guard let season = entry.season, let episode = entry.episode, let date = entry.date,
                  season > 0, entry.progress > 0 else { return nil }
            return (season, episode, date)
        }
        let resume = [localPartial, traktPartial].compactMap { $0 }.max { $0.date < $1.date }
        let last = watchedHistory.furthestEpisode(of: item)
        let firstSeason = resume?.season ?? last?.season ?? 1
        guard firstSeason > 0, firstSeason <= Int.max - 6 else { return }
        let after = resume.map { max($0.episode, 1) - 1 } ?? last?.episode ?? 0

        var remaining = count
        var attempts = 0
        for offset in 0..<6 {
            let season = firstSeason + offset
            guard let entries = await episodes(of: item, season: season), !entries.isEmpty, stillValid() else { return }
            let ordered = OfflineQueuePolicy.airedEpisodes(entries, season: season, after: offset == 0 ? after : 0, asOf: Date())
            for episode in ordered.episodes {
                guard stillValid() else { return }
                let isResume = resume?.season == episode.season && resume?.episode == episode.number
                if !isResume && watchedHistory.isEpisodeWatched(item, season: episode.season, episode: episode.number)
                    && !watchedHistory.isMarkedUnwatched(item, season: episode.season, episode: episode.number) { continue }
                if let current = downloads.matchingRecord(item, season: episode.season, episode: episode.number) {
                    // A failed download needs the user's explicit Retry, and doesn't fill the queue.
                    if current.state != .failed { remaining -= 1 }
                } else {
                    // A provider outage shouldn't turn an offline top-up into a full-season crawl.
                    guard attempts < count + 3 else { return }
                    attempts += 1
                    let target = SourceTarget(item: item, season: episode.season, episode: episode.number,
                                              episodeTitle: episode.title, intent: .download)
                    if await downloadAutomatically(target, automatic: true, shouldStart: stillValid) { remaining -= 1 }
                    if downloads.automaticHold != nil { return }
                }
                if remaining <= 0 { return }
            }
            if ordered.reachedFuture { return }
        }
    }

    func cleanWatchedDownloads() {
        // Don't remove files while they're open in the embedded player, even after the end mark.
        guard nowPlaying == nil else { return }
        let history = watchedHistory
        let verifiedTrakt = trakt.isSignedIn && verifiedTraktHistoryRevision == accountsRevision ? history.trakt : .init()
        let confirmed = WatchedHistory(trakt: verifiedTrakt, local: history.local)
        downloads.cleanWatchedAutomatic { record in
            guard let season = record.season, let episode = record.episode,
                  !history.isMarkedUnwatched(record.item, season: season, episode: episode),
                  confirmed.isEpisodeWatched(record.item, season: season, episode: episode) else { return false }
            if let progress = resumeEntry(for: record.item), !progress.isFinished,
               progress.season == season, progress.episode == episode,
               !confirmed.isWatched(record.item, season: season, episode: episode, since: progress.updatedAt) {
                return false // rewatching a previously finished episode
            }
            return true
        }
    }

    /// Best Source retries resolve a fresh link when the saved request cannot be resumed.
    /// An explicit source selection is never silently replaced with another provider.
    func resumeDownload(_ id: String) {
        guard downloads.needsFreshSource(for: id) else { downloads.resume(id); return }
        guard let record = downloads.beginResolving(id) else { return }
        let account = accountsRevision
        Task {
            defer { downloads.endResolving(id) }
            let target = SourceTarget(item: record.item, season: record.season, episode: record.episode,
                                      episodeTitle: record.episodeTitle, intent: .download)
            let resolved = try? await autoResolve(target, freshSources: true)
            guard !Task.isCancelled, account == accountsRevision else { return }
            if let resolved { downloads.resumeWithFreshSource(record, resolved: resolved) }
            else { downloads.resolutionFailed(record) }
        }
    }

    /// Downloads one movie or episode with the best source. Automatic provenance is reserved
    /// for a show the user explicitly asked Nextup to keep topped up.
    @discardableResult
    func downloadAutomatically(_ target: SourceTarget, automatic: Bool = false,
                               shouldStart: @MainActor () -> Bool = { true }) async -> Bool {
        var target = target
        target.intent = .download
        guard let resolved = try? await autoResolve(target), !Task.isCancelled, shouldStart() else { return false }
        return downloads.start(url: resolved.url, item: target.item, season: target.season, episode: target.episode,
                               episodeTitle: target.episodeTitle, filename: resolved.filename, sizeBytes: resolved.sizeBytes,
                               automatic: automatic, usesBestSource: true)
    }

    /// Queues several episodes, picking sources automatically. Returns how many started.
    func downloadEpisodes(item: MediaItem, episodes: [Episode]) async -> Int {
        var started = 0
        for episode in episodes where downloads.record(for: item.playbackKey(season: episode.season, episode: episode.number)) == nil {
            let target = SourceTarget(item: item, season: episode.season, episode: episode.number,
                                      episodeTitle: episode.title, intent: .download)
            if await downloadAutomatically(target) { started += 1 }
        }
        return started
    }
}

// MARK: Downloads folder

extension AppModel {
    /// Keeps Downloads in step with the folder: video files added by hand are matched to their
    /// title and listed, and downloads whose file was deleted by hand disappear. Runs at launch,
    /// when the app comes back, when Downloads opens and whenever the folder changes.
    func syncDownloadsFolder() async {
        guard !folderSyncRunning else {
            folderSyncAgain = true
            return
        }
        folderSyncRunning = true
        defer { folderSyncRunning = false }
        repeat {
            folderSyncAgain = false
            for file in downloads.untrackedFiles() {
                let release = ReleaseName(file.lastPathComponent)
                let item = await matchRelease(release)
                // The file may have been moved away while the title was looked up.
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                let episode = release.episode
                downloads.adopt(file: file, item: item, season: episode == nil ? nil : (release.season ?? 1), episode: episode)
                Log.info("Downloads folder: added \(file.lastPathComponent) as \(item.title)", "downloads")
            }
            let dropped = downloads.refreshFromFolder()
            if dropped > 0 { Log.info("Downloads folder: \(dropped) removed by hand", "downloads") }
        } while folderSyncAgain
    }

    /// The title a release name ("Show.Name.S02E05.1080p.mkv") belongs to: a title the app already
    /// knows first (offline, and keeps progress together), then TMDB, else one named after the file.
    func matchRelease(_ release: ReleaseName) async -> MediaItem {
        let kind: MediaKind = release.episode != nil ? .series : .movie
        let name = Self.matchKey(release.title)
        let known = downloads.records.map(\.item) + continueWatching().map(\.item) + watchlist + favorites
        if let hit = known.first(where: {
            $0.kind == kind && Self.matchKey($0.title) == name && (release.year == nil || $0.year == nil || $0.year == release.year)
        }) {
            return hit
        }
        let fallback = MediaItem(kind: kind, title: release.title, year: release.year)
        guard tmdb.isConfigured, let results = try? await tmdb.search(release.title) else { return fallback }
        let sameKind = results.filter { $0.kind == kind }
        guard var best = sameKind.first(where: { release.year == nil || $0.year == release.year }) ?? sameKind.first else {
            return fallback
        }
        // With its IMDb id the title keys like everywhere else (progress, addons, Trakt).
        if best.imdbID == nil, let id = best.tmdbID, let imdb = (try? await tmdb.detail(kind: kind, tmdbID: id))?.item.imdbID {
            best.imdbID = imdb
        }
        return best
    }

    private static func matchKey(_ title: String) -> String {
        title.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
