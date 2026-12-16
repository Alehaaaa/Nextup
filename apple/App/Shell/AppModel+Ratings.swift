import Foundation
import NextupKit

struct DetailHeaderSeed {
    let detail: MediaDetail?
    let ratings: [Rating]?
    let at = Date()
}

extension AppModel {
    func detailHeaderKey(_ item: MediaItem) -> String {
        let identity = item.tmdbID.map { "tmdb:\($0)" } ?? item.imdbID ?? item.id
        return "\(item.kind):\(identity):\(item.simklAnimeID.map(String.init(describing:)) ?? "-")|\(accountsRevision)"
    }

    func cachedDetailHeader(_ item: MediaItem) -> DetailHeaderSeed? {
        guard let entry = detailHeaderCache[detailHeaderKey(item)],
              Date().timeIntervalSince(entry.at) < 300 else { return nil }
        return entry
    }

    func rememberDetailHeader(_ item: MediaItem, detail: MediaDetail?, scores: [Rating]?) {
        guard detail != nil || scores != nil else { return }
        let key = detailHeaderKey(item)
        if detailHeaderCache[key] == nil, detailHeaderCache.count >= 48,
           let oldest = detailHeaderCache.min(by: { $0.value.at < $1.value.at })?.key {
            detailHeaderCache.removeValue(forKey: oldest)
        }
        let old = cachedDetailHeader(item)
        detailHeaderCache[key] = DetailHeaderSeed(detail: detail ?? old?.detail, ratings: scores ?? old?.ratings)
    }

    /// Stay behind the visible poster loads. Only stable, visible tiles get spare capacity.
    func warmDetailHeader(_ item: MediaItem) async {
        guard item.tmdbID != nil || (item.imdbID != nil && hasRatingProvider) else { return }
        let key = detailHeaderKey(item)
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled, key == detailHeaderKey(item), cachedDetailHeader(item) == nil,
              warmingDetailHeaders.count < 2, !warmingDetailHeaders.contains(key) else { return }
        let now = Date()
        detailHeaderPrefetches.removeAll { now.timeIntervalSince($0) > 60 }
        // Avoid eager lookups for whole catalogs and burning paid-provider quotas.
        guard detailHeaderPrefetches.count < 12 else { return }
        detailHeaderPrefetches.append(now)
        warmingDetailHeaders.insert(key)
        defer { warmingDetailHeaders.remove(key) }
        let revision = accountsRevision
        let client = tmdb
        let detail: MediaDetail?
        if client.isConfigured, let id = item.tmdbID {
            detail = try? await client.detail(kind: item.kind, tmdbID: id)
        } else {
            detail = nil
        }
        guard !Task.isCancelled, accountsRevision == revision else { return }
        let full = detail.map { item.filled(from: $0.item) } ?? item
        rememberDetailHeader(item, detail: detail, scores: nil)
        async let logo: Void = warmDetailLogo(detail?.logoURL)
        let scores = (full.imdbID != nil || !hasRatingProvider) ? await ratingCandidates(for: full) : nil
        _ = await logo
        guard !Task.isCancelled, accountsRevision == revision else { return }
        rememberDetailHeader(item, detail: detail, scores: scores)
    }

    private func warmDetailLogo(_ url: URL?) async {
        if let url { _ = await HeroImageStore.shared.load(url, priority: .utility) }
    }

    var omdb: OMDbClient {
        let secrets = self.secrets
        return OMDbClient { secrets.string(for: SecretKey.omdbKey) }
    }

    /// Whether any service beyond TMDB can supply scores.
    var hasRatingProvider: Bool { omdb.isConfigured || mdblist.isConfigured }

    /// Score fetches only change with the title or provider connection, not display settings.
    func ratingRequestKey(for item: MediaItem) -> String {
        "\(item.kind):\(item.imdbID ?? item.id)|\(accountsRevision)"
    }

    func ratingCandidates(for item: MediaItem) async -> [Rating] {
        await RatingsStore.shared.ratings(for: item, omdb: omdb, mdblist: mdblist)
    }

    /// Keep candidates unfiltered in view caches so switching sources is immediate.
    func displayedRatings(_ candidates: [Rating], catalogScore: Double? = nil) -> [Rating] {
        preferences.syncedRatings.display(candidates, catalogScore: catalogScore)
    }

    /// Settings → Clear Cache: TMDB, addon, rating and other saved answers, plus artwork.
    func clearCaches() async {
        await ResponseCache.shared.clear()
        URLCache.shared.removeAllCachedResponses()
        Log.info("Caches cleared", "cache")
    }

    func cacheSize() async -> Int64 {
        await ResponseCache.shared.size() + Int64(URLCache.shared.currentDiskUsage)
    }
}
