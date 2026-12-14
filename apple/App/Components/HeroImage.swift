import Foundation
import ImageIO
import SwiftUI

/// Shared artwork loader: one request and decoded cache entry per URL. Keep decoding off
/// the main actor and cap sources that would otherwise allocate full-resolution bitmaps.
@MainActor
final class HeroImageStore {
    static let shared = HeroImageStore()
    private let cache = NSCache<NSURL, CGImage>()
    private var running: [URL: Task<CGImage?, Never>] = [:]
    private var cachedVariants: [String: URL] = [:]

    private init() { cache.totalCostLimit = 96 << 20 }

    func image(_ url: URL?) -> CGImage? { url.flatMap { cache.object(forKey: $0 as NSURL) } }

    /// Same TMDB artwork, another already-loaded size. A preview never starts a download.
    func preview(_ url: URL?) -> CGImage? {
        guard let url, let key = artworkKey(url), let variant = cachedVariants[key], variant != url else { return nil }
        return image(variant)
    }

    private func artworkKey(_ url: URL) -> String? {
        let path = url.pathComponents
        guard url.host == "image.tmdb.org", path.count == 5, path[1] == "t", path[2] == "p" else { return nil }
        return path[4]
    }

    func load(_ url: URL) async -> CGImage? {
        if let image = image(url) { return image }
        if let task = running[url] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 1_920
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        running[url] = task
        let image = await task.value
        running[url] = nil
        if let image {
            cache.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
            if let key = artworkKey(url) {
                if cachedVariants.count >= 512 { cachedVariants = cachedVariants.filter { self.image($0.value) != nil } }
                if cachedVariants.count < 512 { cachedVariants[key] = url }
            }
        }
        return image
    }
}

/// Display a cached image immediately; otherwise keep the placeholder behind the fade, so
/// the artwork does not change size or flash the background when its request completes.
struct HeroImage<Placeholder: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let url: URL?
    var contentMode: ContentMode = .fill
    var showsCachedPreview = false
    var previewURL: URL? = nil
    @ViewBuilder var placeholder: (Bool) -> Placeholder
    @State private var displayed: CGImage?
    @State private var displayedURL: URL?
    @State private var failedURL: URL?

    var body: some View {
        let ready = displayedURL == url ? displayed : nil
        let cached = HeroImageStore.shared.image(url)
        let active = ready ?? cached
        ZStack {
            // Reserve the placeholder's size when there is no image, and when its fade begins.
            if active == nil || showsCachedPreview {
                placeholder(url == nil || failedURL == url)
            }
            if active == nil, showsCachedPreview, let url, failedURL != url,
               let preview = HeroImageStore.shared.preview(url) ?? HeroImageStore.shared.image(previewURL) {
                picture(preview).blur(radius: 12, opaque: true).opacity(0.65).transition(.opacity)
            }
            if let image = active {
                picture(image).transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: displayedURL)
        .task(id: url) {
            guard let url else { displayed = nil; displayedURL = nil; failedURL = nil; return }
            if let cached = HeroImageStore.shared.image(url) {
                displayed = cached
                displayedURL = url
                failedURL = nil
                return
            }
            displayed = nil
            displayedURL = nil
            failedURL = nil
            let image = await HeroImageStore.shared.load(url)
            guard !Task.isCancelled else { return }
            if let image {
                displayed = image
                displayedURL = url
            } else {
                failedURL = url
            }
        }
    }

    private func picture(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: contentMode)
    }
}

/// Full-width art that takes exactly the size it is offered.
struct HeroArt: View {
    let url: URL?

    var body: some View {
        Rectangle().fill(.clear)
            .overlay { HeroImage(url: url, showsCachedPreview: true) { _ in ArtworkPlaceholder() } }
            .clipped()
    }
}

/// A title's logo, the same size in the spotlight and on its page; its name when there is none.
struct HeroLogo: View {
    @Environment(\.isCompactWidth) private var isCompact
    let url: URL?
    let title: String
    /// Centred on the iPhone's title page, under the leading edge everywhere else.
    var centered = false

    var body: some View {
        if let url {
            HeroImage(url: url, contentMode: .fit) { _ in name }
                .heroFrame(maxWidth: isCompact ? 260 : 340, maxHeight: isCompact ? 90 : 110,
                           alignment: centered ? .bottom : .bottomLeading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
        } else {
            name
        }
    }

    private var name: some View {
        Text(title).heroFont(.largeTitle, .bold).lineLimit(2).minimumScaleFactor(0.6)
            .multilineTextAlignment(centered ? .center : .leading)
    }
}
