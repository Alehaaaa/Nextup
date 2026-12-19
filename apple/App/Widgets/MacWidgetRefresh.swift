#if os(macOS)
import AppKit
import ImageIO
import NextupKit
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit

private struct WidgetCandidate: Equatable {
    let item: MediaItem
    let subtitle: String
    var season: Int? = nil
    var episode: Int? = nil
    var progress: Double? = nil
    var still: URL? = nil

    var artURL: URL? {
        [still, item.backdropURL, item.posterURL].compactMap { $0 }.lazy.compactMap { url -> URL? in
            guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
                  url.query == nil, url.fragment == nil, TMDBArtworkRendition(url) != nil else { return nil }
            return TMDBArtworkRendition.lightweightBackdrop(url) ?? url
        }.first
    }

    var card: NextupWidgetCard {
        NextupWidgetCard(title: String(item.title.prefix(160)), subtitle: String(subtitle.prefix(160)),
                         id: item.id, mediaKind: item.kind.rawValue, tmdbID: item.tmdbID,
                         imdbID: item.imdbID, year: item.year, season: season, episode: episode,
                         progress: progress.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil },
                         artKey: artURL?.lastPathComponent)
    }
}

extension AppModel {
    fileprivate var widgetCandidates: [WidgetShelf: [WidgetCandidate]] {
        let trakt = widgetTraktResume
        let paused = self.trakt.isSignedIn && trakt?.account == accountsRevision ? trakt?.entries ?? [] : []
        let resume = mergedContinueWatching(paused: paused)
        let saved = Array(watchlist.prefix(4))
        let spotlight = widgetSpotlight?.account == accountsRevision ? widgetSpotlight?.titles ?? [] :
            (hasTMDB ? savedPublicSpotlight() : [])
        let onDeck = watchlist.filter { item in
            item.kind == .movie && !isMovieWatched(item) &&
                !resume.contains { $0.progress > 0 && $0.item.isSameTitle(as: item) }
        }
        let top = Array(onDeck.prefix(2))
        func simple(_ item: MediaItem) -> WidgetCandidate {
            .init(item: item, subtitle: item.year.map(String.init) ?? (item.kind == .movie ? "Film" : "Series"))
        }
        func episodeCard(_ item: MergedResume) -> WidgetCandidate {
            let art = item.episodeArtwork
            let episode = item.episodeRoute?.episode
            let hidden = art.map { !$0.started && hidesSpoilers(item.item, season: $0.season, episode: $0.number) } ?? false
            let useStill = !hidden && preferences.continueWatchingArtwork == .thumbnail
            let subtitle = hidden ? episode.map { Episode.formatCode(season: $0.season, episode: $0.number) } ?? "Next episode" : item.caption
            return .init(item: item.item, subtitle: subtitle, season: art?.season ?? episode?.season,
                         episode: art?.number ?? episode?.number, progress: item.progress,
                         still: useStill ? art?.still : nil)
        }
        return [
            .upNext: Array(resume.lazy.filter { $0.progress == 0 && $0.episodeRoute != nil }.prefix(4)).map(episodeCard),
            .resume: Array(resume.lazy.filter { $0.progress > 0 && $0.progress < 1 }.prefix(4)).map(episodeCard),
            .watchlist: saved.map(simple),
            .spotlight: Array(spotlight.prefix(4)).map(simple),
            .doubleFeature: top.count == 2 ? top.map(simple) : []
        ]
    }

    func widgetMedia(for shelf: WidgetShelf, id: String) -> MediaItem? {
        widgetCandidates[shelf]?.first(where: { $0.item.id == id })?.item
    }
}

struct MacWidgetRefreshView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let rows = model.widgetCandidates
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .task(id: rows) {
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled, !UserDefaults.standard.bool(forKey: MacLocalReset.marker) else { return }
                await Self.publish(rows)
            }
    }

    @MainActor private static func publish(_ rows: [WidgetShelf: [WidgetCandidate]]) async {
        let previous = NextupWidgetSnapshot.load()
        var snapshot = NextupWidgetSnapshot(rows: rows.mapValues { $0.map(\.card) })
        var needed: [String: URL] = [:]
        for candidate in rows.values.joined() {
            if let url = candidate.artURL { needed[url.lastPathComponent] = url }
        }
        snapshot.artworks = previous.artworks.filter { needed[$0.key] != nil }
        if snapshot != previous {
            snapshot.store()
            WidgetCenter.shared.reloadAllTimelines()
        }
        let missing = needed.filter { snapshot.artworks[$0.key] == nil }.sorted { $0.key < $1.key }
        var hasNewArt = false
        for offset in stride(from: 0, to: missing.count, by: 3) {
            guard !Task.isCancelled else { return }
            let batch = missing.dropFirst(offset).prefix(3)
            let artwork = await withTaskGroup(of: (String, Data?).self) { group in
                for (key, url) in batch {
                    group.addTask {
                        guard !Task.isCancelled,
                              let image = await HeroImageStore.shared.load(url) else { return (key, nil) }
                        return (key, await Task.detached(priority: .utility) { jpeg(image) }.value)
                    }
                }
                var found: [String: Data] = [:]
                for await (key, image) in group { found[key] = image }
                return found
            }
            snapshot.artworks.merge(artwork) { old, _ in old }
            hasNewArt = hasNewArt || !artwork.isEmpty
        }
        guard !Task.isCancelled, !UserDefaults.standard.bool(forKey: MacLocalReset.marker),
              hasNewArt else { return }
        snapshot.store()
        WidgetCenter.shared.reloadAllTimelines()
    }

    nonisolated private static func jpeg(_ image: CGImage) -> Data? {
        let scale = min(1, 320.0 / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let thumbnail = context.makeImage() else { return nil }
        for quality in [0.72, 0.48] {
            let data = NSMutableData()
            guard let sink = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(sink, thumbnail, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(sink), data.length <= 24 * 1_024 { return data as Data }
        }
        return nil
    }
}
#endif
