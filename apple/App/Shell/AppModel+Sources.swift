import Foundation
import NextupKit

/// Finding a title's sources (addons, then providers) and turning one into a playable URL.
/// Local, monotonic diagnostics. The phase names and elapsed time are the entire payload.
enum PlaybackTiming {
    static func elapsed(_ phase: String, since start: ContinuousClock.Instant) {
        let duration = start.duration(to: .now).components
        let milliseconds = duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000
        Log.info("\(phase) elapsed_ms=\(milliseconds)", "playback-timing")
    }
}

extension AppModel {
    /// Updates the picker as sources arrive, including while an add-on is still responding.
    func streams(for target: SourceTarget,
                 update: @MainActor (StreamLookup, _ pendingProviders: Int) -> Void = { _, _ in }) async -> StreamLookup {
        var result = StreamLookup(streams: [], failedAddons: [], askedAddons: 0)
        let (updates, search) = sourceUpdates(for: target)
        defer { search.cancel() }
        for await (lookup, pending) in updates {
            result = lookup
            update(lookup, pending)
        }
        return result
    }

    private enum SourceResponse: Sendable {
        case addons(StreamLookup)
        case provider(String, [TorrentResult]?)
        case providersFinished
    }

    /// One search per play attempt. Provider results can be consumed before the add-on deadline,
    /// and a prefetch's empty result still counts as a completed add-on lookup.
    private func sourceUpdates(for target: SourceTarget, fresh: Bool = false) -> (AsyncStream<(StreamLookup, Int)>, Task<Void, Never>) {
        let (updates, output) = AsyncStream<(StreamLookup, Int)>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            defer { output.finish() }
            let started = Date()
            var item = target.item
            let key = Self.streamCacheKey(target)
            let prefetch = (fresh ? nil : addonStreamCache[key]).flatMap { cached in
                Date().timeIntervalSince(cached.date) < 300 ? cached.task : nil
            }
            if item.imdbID == nil, let tmdbID = item.tmdbID, tmdb.isConfigured {
                item.imdbID = try? await tmdb.externalIMDbID(kind: item.kind, tmdbID: tmdbID)
            }
            guard !Task.isCancelled else { return }
            var keyword = item.title
            if let s = target.season, let e = target.episode { keyword += " " + Episode.formatCode(season: s, episode: e) }
            else if let year = item.year { keyword += " \(year)" }
            let query = TorrentQuery(imdbID: item.imdbID, keyword: keyword, isSeries: item.kind == .series,
                                     season: target.season, episode: target.episode)
            let client = addonClient, installed = addons, type = item.kind.stremioType
            let videoID = item.imdbID.map { AddonClient.videoID(imdbID: $0, season: target.season, episode: target.episode) }
            let count = providers.enabledEngines.filter(\.supportsTitles).count
            let providerStream = providers.searchEach(query)
            let (responses, input) = AsyncStream<SourceResponse>.makeStream()
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    if let prefetch {
                        input.yield(.addons(await prefetch.value))
                    } else {
                        input.yield(.addons(await Self.addonStreams(client: client, addons: installed, type: type, id: videoID)))
                    }
                }
                group.addTask {
                    for await (name, found) in providerStream { input.yield(.provider(name, found)) }
                    input.yield(.providersFinished)
                }
                var addonLookup: StreamLookup?
                var found: [TorrentResult] = []
                var failed: [String] = []
                var pending = count
                for await response in responses {
                    switch response {
                    case .addons(let lookup): addonLookup = lookup
                    case .providersFinished: pending = 0
                    case .provider(let name, let results):
                        pending -= 1
                        if let results { found.append(contentsOf: results) } else { failed.append(name) }
                    }
                    var lookup = addonLookup ?? StreamLookup(streams: [], failedAddons: [], askedAddons: 0)
                    var hashes = Set(lookup.streams.compactMap { $0.infoHash?.lowercased() })
                    lookup.streams += found.filter { hashes.insert($0.infoHash.lowercased()).inserted }.map(\.stream)
                    lookup.askedAddons += count
                    lookup.failedAddons += failed
                    output.yield((lookup, pending))
                    if pending == 0, addonLookup != nil { break }
                }
                input.finish()
            }
            Log.info("Source lookup finished in \(String(format: "%.1f", Date().timeIntervalSince(started))) s", "sources")
        }
        return (updates, task)
    }

    private static func streamCacheKey(_ target: SourceTarget) -> String {
        "\(target.item.id):\(target.season ?? 0):\(target.episode ?? 0)"
    }

    /// Starts asking the addons for a title's sources in the background, so Play finds them ready.
    func prefetchStreams(for target: SourceTarget) {
        let key = Self.streamCacheKey(target)
        if let cached = addonStreamCache[key], Date().timeIntervalSince(cached.date) < 300 { return }
        addonStreamCache = addonStreamCache.filter { Date().timeIntervalSince($0.value.date) < 300 }
        let client = addonClient, addons = self.addons, tmdb = self.tmdb
        var item = target.item
        let season = target.season, episode = target.episode
        let task = Task<StreamLookup, Never> {
            if item.imdbID == nil, let tmdbID = item.tmdbID, tmdb.isConfigured {
                item.imdbID = try? await tmdb.externalIMDbID(kind: item.kind, tmdbID: tmdbID)
            }
            let id = item.imdbID.map { AddonClient.videoID(imdbID: $0, season: season, episode: episode) }
            return await Self.addonStreams(client: client, addons: addons, type: item.kind.stremioType, id: id)
        }
        addonStreamCache[key] = (Date(), task)
    }

    nonisolated private static func addonStreams(client: AddonClient, addons: [InstalledAddon], type: String, id: String?) async -> StreamLookup {
        guard let id else { return StreamLookup(streams: [], failedAddons: [], askedAddons: 0) }
        return await client.streams(from: addons, type: type, id: id)
    }

    // MARK: Resolving sources

    enum ResolveError: LocalizedError {
        case noDebrid, nothingPlayable
        var errorDescription: String? {
            switch self {
            case .noDebrid: return "Connect Real-Debrid, TorBox or AllDebrid in Settings to use torrent sources."
            case .nothingPlayable: return "None of the sources could be opened."
            }
        }
    }

    /// Turns one addon stream into a URL the player or the downloader can open.
    func resolve(_ stream: StremioStream, for target: SourceTarget) async throws -> ResolvedStream {
        let started = ContinuousClock.now
        do {
            let resolved = try await resolveStream(stream, for: target)
            PlaybackTiming.elapsed("source_resolve_succeeded", since: started)
            Log.info("Resolved \(stream.headline) → \(Log.redact(resolved.url))", "sources")
            return resolved
        } catch {
            if !Task.isCancelled { PlaybackTiming.elapsed("source_resolve_failed", since: started) }
            Log.error("Could not open \(stream.headline): \(Log.describe(error))", "sources")
            throw error
        }
    }

    private func resolveStream(_ stream: StremioStream, for target: SourceTarget) async throws -> ResolvedStream {
        if let direct = stream.url, let url = URL(string: direct) {
            return ResolvedStream(url: url, filename: stream.behaviorHints?.filename, sizeBytes: stream.sizeBytes)
        }
        guard let magnet = stream.magnet else { throw DebridError.noPlayableFile }
        guard let debrid = activeDebrid else { throw ResolveError.noDebrid }
        let hint = FileHint(fileIndex: stream.fileIdx, filename: stream.behaviorHints?.filename,
                            season: target.season, episode: target.episode)
        return try await debrid.resolve(magnet: magnet, hint: hint)
    }

    /// Picks a source without asking: best quality first, trying a few until one opens.
    /// Used by automatic downloads, Up Next and Play Best Source. Downloads also respect the
    /// download quality cap.
    func autoResolve(_ target: SourceTarget, attempts: Int = 4, remember: Bool = false, freshSources: Bool = false) async throws -> ResolvedStream {
        let started = Date()
        let (updates, search) = sourceUpdates(for: target, fresh: freshSources)
        defer { search.cancel() }
        var tried = Set<String>()
        for await (lookup, _) in updates {
            try Task.checkCancellation()
            let cap = target.intent == .download ? preferences.downloadMaxQuality : 0
            let hasDebrid = activeDebrid != nil
            let ranked = preferences.arrange(lookup.streams, sort: .best)
                .filter { $0.url != nil || ($0.infoHash != nil && hasDebrid) }
                .filter { cap == 0 || $0.traits.quality.rawValue <= cap }
            for stream in ranked where tried.count < attempts * 2 {
                try Task.checkCancellation()
                guard tried.insert(stream.id).inserted else { continue }
                if let resolved = try? await resolve(stream, for: target) {
                    if remember { rememberSource(stream, for: target) }
                    Log.info("Best source ready in \(String(format: "%.1f", Date().timeIntervalSince(started))) s", "sources")
                    return resolved
                }
            }
            if tried.count >= attempts * 2 { break }
        }
        try Task.checkCancellation()
        throw ResolveError.nothingPlayable
    }
}
