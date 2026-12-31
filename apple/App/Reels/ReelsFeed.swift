import AVKit
import SwiftUI
import NextupKit

/// One clip in the feed, identified by its original catalog/video key.
struct Reel: Identifiable, Hashable, Sendable {
    let item: MediaItem
    let clipKey: String
    let clipName: String
    let clipType: String
    let alternatives: [TMDBClient.Video]
    var logo: URL?
    var id: String { clipKey }
}

/// A resolved source is ephemeral; never persists a playback URL or video file.
struct PreparedReel {
    let asset: AVAsset
    let resolvedKey: String
    let resolvedName: String
    let resolvedType: String
    let isFallback: Bool
    let preparedAt: Date
}

/// Builds a continuing discovery feed from the configured TMDB catalog, using the existing
/// YouTube/IMDb playback workflow. The title queue, bounded warm window and explicit feedback are
/// independent of the app's normal watch history.
@MainActor
@Observable
final class ReelsFeed {
    private(set) var reels: [Reel] = []
    private(set) var isLoading = false
    private(set) var message: String?
    private(set) var canLoadMore = true
    let scope: ClipFeedScope
    let trailersOnly: Bool
    private(set) var feedback: ClipFeedback

    let playback = ReelsPlayback()
    private var assets: [String: PreparedReel] = [:]
    private var failed: Set<String> = []
    private var ratingsByTitle: [String: [Rating]] = [:]
    @ObservationIgnored private var resolving: Set<String> = []
    @ObservationIgnored private var ratingsLoading: Set<String> = []
    @ObservationIgnored private var queue = ClipTitleQueue()
    @ObservationIgnored private var seenClipKeys: Set<String> = []
    @ObservationIgnored private var page = 1
    @ObservationIgnored private var savedOffset = 0
    @ObservationIgnored private var savedTitles: [MediaItem]?
    @ObservationIgnored private var pendingPersonalized: [MediaItem] = []
    @ObservationIgnored private var lastPersonalizationSeed: String?
    @ObservationIgnored private var focusID: String?
    @ObservationIgnored private var warmIDs: Set<String> = []

    static let feedbackKey = "nextup.clips.feedback.v1"

    init(scope: ClipFeedScope = .forYou, trailersOnly: Bool = false, feedback: ClipFeedback = .init()) {
        self.scope = scope
        self.trailersOnly = trailersOnly
        self.feedback = feedback
    }

    private var lists: [TMDBClient.ListKind] {
        switch scope {
        case .forYou: return [.trendingMovies, .trendingSeries, .popularMovies, .popularSeries]
        case .movies: return [.trendingMovies, .popularMovies, .topRatedMovies]
        case .shows: return [.trendingSeries, .popularSeries, .topRatedSeries]
        case .watchlist: return []
        }
    }

    func asset(for reel: Reel) -> PreparedReel? { assets[reel.id] }
    func hasFailed(_ reel: Reel) -> Bool { failed.contains(reel.id) }
    func ratings(for reel: Reel) -> [Rating]? { ratingsByTitle[reel.item.id] }

    func record(_ reel: Reel, interested: Bool, model: AppModel) {
        feedback.record(reel.item, interested: interested)
        model.defaults.save(feedback, key: Self.feedbackKey)
        if !interested {
            // Retain already visited pages for stable scroll positions; never show this title again
            // on a later feed/batch. The caller advances beyond the current title.
            lastPersonalizationSeed = nil
        }
    }

    func resetFeedback(model: AppModel) {
        feedback = ClipFeedback()
        model.defaults.save(feedback, key: Self.feedbackKey)
        lastPersonalizationSeed = nil
    }

    func stop() {
        playback.endSession()
        focusID = nil
        warmIDs = []
        assets.removeAll()
    }

    /// Keep a bounded set of warm assets, including a few behind the current page. Do not retain
    /// dozens of AVURLAssets after long sessions; resolved URLs are also rechecked after aging.
    func setFocus(_ reel: Reel) {
        guard let index = reels.firstIndex(where: { $0.id == reel.id }) else { return }
        focusID = reel.id
        if let source = assets[reel.id], Date().timeIntervalSince(source.preparedAt) > 20 * 60 {
            assets[reel.id] = nil
        }
        let window = reels[max(0, index - 2)..<min(reels.count, index + 5)]
        warmIDs = Set(window.map(\.id))
        assets = assets.filter { warmIDs.contains($0.key) }
        let titleIDs = Set(window.map { $0.item.id })
        // Ratings are small, but a long feed should not make them unbounded either.
        if ratingsByTitle.count > 40 { ratingsByTitle = ratingsByTitle.filter { titleIDs.contains($0.key) } }
    }

    func loadMore(model: AppModel, forceRetry: Bool = false) async {
        guard !isLoading, canLoadMore || forceRetry else { return }
        let tmdb = model.tmdb
        guard tmdb.isConfigured else {
            message = "Clips use TMDB. Add a TMDB token in Settings."
            canLoadMore = false
            return
        }
        isLoading = true
        let account = model.accountsRevision
        defer { isLoading = false }
        if forceRetry { canLoadMore = true; message = nil }
        let startingCount = reels.count

        // Continue through empty pages/batches automatically, but bound work and provide a real
        // retry/refresh when no catalog results survive.
        for _ in 0..<4 {
            guard !Task.isCancelled, model.accountsRevision == account else { return }
            if scope == .forYou && page == 1 && reels.isEmpty {
                // Start with charts immediately. A small sample of titles the user already saved
                // provides useful initial variety without a separate recommendation request.
                pendingPersonalized = Array(model.watchlist.filter {
                    $0.tmdbID != nil && (!model.preferences.hideWatchedInDiscovery || !model.isTasteWatched($0))
                }.prefix(6))
            }
            if scope == .forYou && !reels.isEmpty {
                let anchors = feedback.preferred + TasteJournal.read(model.defaults).anchors + model.favorites
                let positive = anchors.filter { $0.tmdbID != nil && !feedback.excludes($0) }
                let first = positive.first.map(ClipTitleQueue.key)
                if let first, first != lastPersonalizationSeed {
                    lastPersonalizationSeed = first
                    var seeds: [MediaItem] = []
                    for item in positive where !seeds.contains(where: { $0.isSameTitle(as: item) }) {
                        seeds.append(item)
                        if seeds.count == 3 { break }
                    }
                    // Metadata only; blend neighbors of the user's real preferences with fresh
                    // charts. Keep enough chart entries that one franchise cannot own the feed.
                    let neighbors = await TasteCatalog.neighbours(seeds, with: tmdb)
                    guard !Task.isCancelled, model.accountsRevision == account else { return }
                    queue.blendInPersonalized(Array(neighbors.filter {
                        !model.preferences.hideWatchedInDiscovery || !model.isTasteWatched($0)
                    }.prefix(24)), feedback: feedback)
                }
            }

            // Fill the queue before it runs dry. Unlike the prior prefix(16) drop, all
            // fetched candidates survive until their own turn.
            if queue.count < 8 {
                let fetched = await candidates(model: model, tmdb: tmdb)
                guard !Task.isCancelled, model.accountsRevision == account else { return }
                if let fetched {
                    let allowed = fetched.filter { scope == .watchlist || !model.preferences.hideWatchedInDiscovery || !model.isTasteWatched($0) }
                    let combined = ClipDiscoveryPolicy.blend(personalized: pendingPersonalized, discovery: allowed)
                    pendingPersonalized = []
                    queue.enqueue(combined, scope: scope, feedback: feedback)
                } else if !pendingPersonalized.isEmpty {
                    queue.enqueue(pendingPersonalized, scope: scope, feedback: feedback)
                    pendingPersonalized = []
                } else if queue.isEmpty {
                    canLoadMore = false
                    message = "Couldn't refresh the clip catalog. Try again."
                    return
                }
            }

            var batch = queue.take(12, feedback: feedback)
            if scope == .forYou, let lastKind = reels.last?.item.kind {
                // A modest balance of films and TV without delaying all completed lookups.
                var alternating: [MediaItem] = []
                var last = lastKind
                while !batch.isEmpty {
                    let index = batch.firstIndex { $0.kind != last } ?? 0
                    let item = batch.remove(at: index)
                    alternating.append(item)
                    last = item.kind
                }
                batch = alternating
            }
            if batch.isEmpty {
                if scope == .watchlist && savedOffset >= (savedTitles?.count ?? 0) {
                    canLoadMore = false
                    message = startingCount == 0 ? "No clips from your watchlist yet." : "You've reached the end of your watchlist."
                    return
                }
                continue
            }
            // Resolve small groups, preserving the queue order within each group. This avoids
            // request storms while giving the first group a chance to enter the feed promptly.
            for start in stride(from: 0, to: batch.count, by: 4) {
                guard !Task.isCancelled, model.accountsRevision == account else { return }
                let groupItems = Array(batch[start..<min(start + 4, batch.count)])
                let trailersOnly = self.trailersOnly
                var received: [(Int, Reel)] = []
                await withTaskGroup(of: (Int, Reel?).self) { group in
                    for (index, item) in groupItems.enumerated() {
                        group.addTask { (index, await Self.makeReel(item, tmdb: tmdb, trailersOnly: trailersOnly)) }
                    }
                    for await (order, reel) in group {
                        if let reel { received.append((order, reel)) }
                    }
                }
                guard !Task.isCancelled, model.accountsRevision == account else { return }
                for (_, reel) in received.sorted(by: { $0.0 < $1.0 }) where !feedback.excludes(reel.item) {
                    if seenClipKeys.insert(reel.id).inserted { reels.append(reel) }
                }
                if !reels.isEmpty { message = nil }
            }
            if reels.count > startingCount { return }
        }
        canLoadMore = false
        message = reels.isEmpty ? "No clips found right now. Try again or change filters." : "No new clips right now. Try again."
    }

    private func candidates(model: AppModel, tmdb: TMDBClient) async -> [MediaItem]? {
        if scope == .watchlist {
            if savedTitles == nil {
                await model.refreshRemoteWatchlists()
                var saved: [MediaItem] = []
                let combined = model.watchlist + model.connectedWatchlistServices.flatMap { model.remoteWatchlists[$0] ?? [] }
                for item in combined where !saved.contains(where: { $0.isSameTitle(as: item) }) { saved.append(item) }
                savedTitles = saved
            }
            let saved = savedTitles ?? []
            guard savedOffset < saved.count else { return [] }
            let slice = Array(saved[savedOffset..<min(saved.count, savedOffset + 20)])
            savedOffset += slice.count
            var result: [(Int, MediaItem)] = []
            await withTaskGroup(of: (Int, MediaItem?).self) { group in
                for (i, title) in slice.enumerated() {
                    group.addTask {
                        if title.tmdbID != nil { return (i, title) }
                        guard let imdb = title.imdbID, let found = try? await tmdb.find(imdbID: imdb), found.kind == title.kind else { return (i, nil) }
                        return (i, title.filled(from: found))
                    }
                }
                for await (i, item) in group { if let item { result.append((i, item)) } }
            }
            return result.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let page = self.page
        var fetched: [(Int, [MediaItem])] = []
        await withTaskGroup(of: (Int, [MediaItem]?).self) { group in
            for (index, list) in lists.enumerated() {
                group.addTask { (index, try? await tmdb.list(list, page: page)) }
            }
            for await (index, titles) in group {
                if let titles { fetched.append((index, titles)) }
            }
        }
        guard !fetched.isEmpty else { return nil } // don't skip a failed catalog page
        self.page += 1
        let batches = fetched.sorted { $0.0 < $1.0 }.map(\.1)
        var merged: [MediaItem] = []
        for i in 0..<(batches.map(\.count).max() ?? 0) {
            for list in batches where list.indices.contains(i) { merged.append(list[i]) }
        }
        return merged
    }

    nonisolated private static func makeReel(_ title: MediaItem, tmdb: TMDBClient, trailersOnly: Bool) async -> Reel? {
        guard let id = title.tmdbID,
              let videos = try? await tmdb.videos(kind: title.kind, tmdbID: id) else { return nil }
        let ordered = ClipDiscoveryPolicy.bestVideos(videos, trailersOnly: trailersOnly)
        guard let clip = ordered.first else { return nil }
        var item = title
        async let logo = try? await tmdb.logo(kind: title.kind, tmdbID: id)
        if item.imdbID == nil { item.imdbID = try? await tmdb.externalIMDbID(kind: title.kind, tmdbID: id) }
        return Reel(item: item, clipKey: clip.key, clipName: clip.name, clipType: clip.type,
                    alternatives: Array(ordered.dropFirst().prefix(1)), logo: await logo ?? nil)
    }

    /// Keep one foreground lookup and a short rolling window ahead. Apple-native player remains
    /// singular; AVURLAsset preflight warms only the bounded URL metadata cache.
    func prepare(around reel: Reel, ratings: @escaping @Sendable @MainActor (MediaItem) async -> [Rating]) async {
        guard let index = reels.firstIndex(where: { $0.id == reel.id }) else { return }
        setFocus(reel)
        YouTubePlayback.promote(reel.clipKey)
        let upcoming = Array(reels[index..<min(reels.count, index + 3)])
        await withTaskGroup(of: Void.self) { group in
            for (offset, candidate) in upcoming.enumerated() {
                group.addTask { await self.resolve(candidate, foreground: offset == 0) }
                group.addTask { await self.loadRatings(candidate, ratings) }
            }
        }
    }

    private func loadRatings(_ reel: Reel, _ load: @Sendable @MainActor (MediaItem) async -> [Rating]) async {
        let id = reel.item.id
        guard ratingsByTitle[id] == nil, ratingsLoading.insert(id).inserted else { return }
        defer { ratingsLoading.remove(id) }
        ratingsByTitle[id] = await load(reel.item)
    }

    func retry(_ reel: Reel) async {
        failed.remove(reel.id)
        playback.deactivate(id: reel.id)
        if let source = assets.removeValue(forKey: reel.id) {
            YouTubePlayback.invalidate(source.resolvedKey)
        }
        YouTubePlayback.invalidate(reel.clipKey)
        await resolve(reel, foreground: true)
    }

    func markFailed(_ reel: Reel) {
        if let source = assets.removeValue(forKey: reel.id) { YouTubePlayback.invalidate(source.resolvedKey) }
        failed.insert(reel.id)
    }

    private func resolve(_ reel: Reel, foreground: Bool) async {
        guard warmIDs.contains(reel.id), assets[reel.id] == nil, !failed.contains(reel.id),
              resolving.insert(reel.id).inserted else { return }
        defer { resolving.remove(reel.id) }
        let candidates = [(reel.clipKey, reel.clipName, reel.clipType)]
            + reel.alternatives.map { ($0.key, $0.name, $0.type) }
        for (key, name, type) in candidates {
            guard warmIDs.contains(reel.id) else { return }
            if let muxed = await YouTubePlayback.source(videoID: key, purpose: .clip, foreground: foreground)?.muxed {
                guard warmIDs.contains(reel.id) else { return }
                let asset = AVURLAsset(url: muxed)
                assets[reel.id] = PreparedReel(asset: asset, resolvedKey: key, resolvedName: name,
                                                resolvedType: type, isFallback: key != reel.clipKey, preparedAt: Date())
                // Warm the next item's native metadata without retaining media files or a second
                // decoder. Publish the asset first so foreground activation never waits on warmup.
                if !foreground { _ = try? await asset.load(.isPlayable) }
                return
            }
        }
        guard warmIDs.contains(reel.id) else { return }
        if let imdb = reel.item.imdbID, let stream = await IMDbTrailer.resolve(imdbID: imdb) {
            guard warmIDs.contains(reel.id) else { return }
            assets[reel.id] = PreparedReel(asset: AVURLAsset(url: stream.url), resolvedKey: reel.clipKey,
                                            resolvedName: "Trailer", resolvedType: "Trailer", isFallback: true,
                                            preparedAt: Date())
        } else if warmIDs.contains(reel.id) {
            failed.insert(reel.id)
        }
    }
}
