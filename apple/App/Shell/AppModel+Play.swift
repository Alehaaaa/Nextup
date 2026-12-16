import Foundation
import NextupKit

/// The source a movie or episode last played from. Kept on this device only: it never goes into
/// sync, because links and cached files belong to the account and device that opened them.
struct RememberedSource: Codable {
    var keys: [String]
    var stream: StremioStream
}

/// What Play does, the same from the spotlight and from a title's page.
extension AppModel {
    private static let rememberedKey = "nextup.rememberedSources.v1"
    private static let rememberedCap = 100

    // MARK: Remembered sources

    func rememberSource(_ stream: StremioStream, for target: SourceTarget) {
        let keys = target.item.playbackKeys(season: target.season, episode: target.episode)
        var list = defaults.load([RememberedSource].self, key: Self.rememberedKey) ?? []
        list.removeAll { !Set($0.keys).isDisjoint(with: keys) }
        list.insert(RememberedSource(keys: keys, stream: stream), at: 0)
        defaults.save(Array(list.prefix(Self.rememberedCap)), key: Self.rememberedKey)
    }

    func rememberedSource(for target: SourceTarget) -> StremioStream? {
        let keys = target.item.playbackKeys(season: target.season, episode: target.episode)
        return (defaults.load([RememberedSource].self, key: Self.rememberedKey) ?? [])
            .first { !Set($0.keys).isDisjoint(with: keys) }?.stream
    }

    func forgetSource(of item: MediaItem, season: Int?, episode: Int?) {
        let keys = item.playbackKeys(season: season, episode: episode)
        var list = defaults.load([RememberedSource].self, key: Self.rememberedKey) ?? []
        list.removeAll { !Set($0.keys).isDisjoint(with: keys) }
        defaults.save(list, key: Self.rememberedKey)
    }

    /// The source a half-watched title was playing from, opened again. Nil when there is none, the
    /// title isn't half-watched, or the source no longer works (it is then forgotten).
    private func reopenSource(for target: SourceTarget) async -> (resolved: ResolvedStream, label: String)? {
        guard resumePosition(for: target.item, season: target.season, episode: target.episode) != nil,
              let stream = rememberedSource(for: target) else { return nil }
        do {
            let resolved = try await withTimeout(seconds: 20) { try await self.resolve(stream, for: target) }
            // A saved link can expire; a debrid torrent was just given a fresh one.
            if stream.url != nil { try await Self.checkReachable(resolved.url) }
            Log.info("Resuming from the same source as last time", "sources")
            return (resolved, stream.headline)
        } catch {
            if Task.isCancelled { return nil }
            Log.info("Last time's source no longer opens: \(Log.describe(error))", "sources")
            forgetSource(of: target.item, season: target.season, episode: target.episode)
            return nil
        }
    }

    /// Asks for the first bytes only, as some hosts refuse HEAD.
    nonisolated private static func checkReachable(_ url: URL) async throws {
        guard !url.isFileURL else { return }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        request.setValue("Nextup/1.0", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        bytes.task.cancel()
        if let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
            throw URLError(.resourceUnavailable)
        }
    }

    /// A source for playing without asking: the one a half-watched title used last, else the best.
    func playableSource(for target: SourceTarget) async throws -> (resolved: ResolvedStream, label: String?) {
        if let same = await reopenSource(for: target) { return (same.resolved, same.label) }
        try Task.checkCancellation()
        let best = try await autoResolve(target, remember: true)
        return (best, best.filename)
    }

    // MARK: Play

    func seriesPlayback(of item: MediaItem, seasons: [SeasonSummary]) -> SeriesPlaybackSelection {
        SeriesPlaybackSelection.resolve(item: item, seasons: seasons, history: watchedHistory,
                                        progress: resumeEntry(for: item))
    }

    /// The next, or the real in-progress, episode when there is one.
    func nextUp(of item: MediaItem, seasons: [SeasonSummary]) -> (season: Int, episode: Int, resume: Bool)? {
        guard item.kind == .series else { return nil }
        return seriesPlayback(of: item, seasons: seasons).continuation
    }

    /// Honor explicit resets even if a stale seek arrives from another device.
    func resumePosition(for item: MediaItem, season: Int?, episode: Int?) -> Double? {
        if let season, let episode,
           watchedHistory.isMarkedUnwatched(item, season: season, episode: episode) {
            guard let entry = resumeEntry(for: item), entry.season == season, entry.episode == episode,
                  watchedHistory.permitsResume(entry, for: item) else { return nil }
        }
        return progress.position(for: item, season: season, episode: episode)
    }

    func localPlaybackURL(for target: SourceTarget) -> URL? {
        target.item.playbackKeys(season: target.season, episode: target.episode)
            .lazy.compactMap { self.downloads.localURL(for: $0) }.first
    }

    /// Plays a movie or episode the way Settings says: the downloaded file if there is one; the same
    /// source as last time when it is half-watched; then the best source, or `pick` to choose one.
    /// `pick` also runs when no source opens by itself (`failed`).
    func startPlayback(_ target: SourceTarget, logoURL: URL?, play: PlayAction?,
                       pick: @escaping @MainActor (_ target: SourceTarget, _ failed: Bool) -> Void) {
        guard preparingPlayback == nil else { return }
        let item = target.item
        func request(_ url: URL, _ label: String?) -> PlaybackRequest {
            PlaybackRequest(url: url, item: item, season: target.season, episode: target.episode,
                            episodeTitle: target.episodeTitle, sourceLabel: label)
        }
        if let local = localPlaybackURL(for: target) {
            play?.callAsFunction(request(local, "Downloaded"))
            return
        }
        let automatic = preferences.playMode == .automatic
        let canResume = progress.position(for: item, season: target.season, episode: target.episode) != nil
            && rememberedSource(for: target) != nil
        guard automatic || canResume else { pick(target, false); return }

        var subtitle: String?
        if let season = target.season, let episode = target.episode {
            subtitle = Episode.formatLine(season: season, episode: episode, title: target.episodeTitle)
        }
        preparingPlayback = PlaybackPreparation(item: item, logoURL: logoURL, subtitle: subtitle,
                                                message: canResume ? "Opening the same source as last time…" : "Finding the best source…")
        preparingTask = Task {
            let started = ContinuousClock.now
            do {
                let found: (resolved: ResolvedStream, label: String?)?
                if automatic {
                    // Never longer than a minute and a half: then the sheet opens to pick by hand.
                    found = try await withTimeout(seconds: 90) { try await self.playableSource(for: target) }
                } else {
                    found = await self.reopenSource(for: target).map { ($0.resolved, $0.label) }
                }
                guard !Task.isCancelled else { return }
                PlaybackTiming.elapsed(found == nil ? "source_preparation_no_match" : "source_preparation_succeeded", since: started)
                preparingPlayback = nil
                if let found { play?.callAsFunction(request(found.resolved.url, found.label)) } else { pick(target, false) }
            } catch {
                guard !Task.isCancelled else { return }
                PlaybackTiming.elapsed("source_preparation_failed", since: started)
                Log.info("Best source: none opened (\(Log.describe(error)))", "sources")
                preparingPlayback = nil
                pick(target, true)
            }
        }
    }
}

/// Runs `work`, giving up with a timeout error after `seconds`.
func withTimeout<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw URLError(.timedOut)
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}
