import SwiftUI
import NextupKit

extension AppModel {
    /// In the watched history (Trakt's or this device's), finished, or before the episode
    /// Continue Watching is on.
    func isEpisodeWatched(_ item: MediaItem, season: Int, episode: Int) -> Bool {
        if watchedHistory.isEpisodeWatched(item, season: season, episode: episode) { return true }
        guard !watchedHistory.isMarkedUnwatched(item, season: season, episode: episode), let entry = resumeEntry(for: item),
              watchedHistory.permitsResume(entry, for: item),
              let s = entry.season, let e = entry.episode else { return false }
        if season != s { return season < s }
        return episode < e || (episode == e && entry.isFinished)
    }

    /// With Hide Spoilers on: true for an episode that is neither watched nor started.
    func hidesSpoilers(_ item: MediaItem, season: Int?, episode: Int?) -> Bool {
        guard preferences.hideSpoilers, let season, let episode else { return false }
        if isEpisodeWatched(item, season: season, episode: episode) { return false }
        return resumePosition(for: item, season: season, episode: episode) == nil
    }
}

/// A fine, still grain over a blurred picture, so it reads as frosted film instead of flat smears.
private struct FilmGrain: View {
    /// Grey noise around mid-grey, which lightens and darkens the picture equally.
    private static let tile: CGImage? = {
        let side = 256
        var random = SystemRandomNumberGenerator()
        // Two dice average out to mostly small differences and few strong ones, like film.
        let pixels = (0..<side * side).map { _ in
            UInt8((Int.random(in: 0...255, using: &random) + Int.random(in: 0...255, using: &random)) / 2)
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()

    var body: some View {
        if let tile = Self.tile {
            Image(decorative: tile, scale: 2)
                .resizable(resizingMode: .tile)
                .blendMode(.overlay)
                .opacity(0.35)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// Blurs an unwatched episode's still, title or synopsis when Hide Spoilers is on.
    func spoilerBlur(_ active: Bool, radius: CGFloat = 6, opaque: Bool = false) -> some View {
        blur(radius: active ? radius : 0, opaque: opaque)
            .overlay { if active, opaque { FilmGrain() } }
            .accessibilityHidden(active)
            .animation(.default, value: active)
    }
}
