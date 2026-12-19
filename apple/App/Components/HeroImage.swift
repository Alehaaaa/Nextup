import Foundation
import ImageIO
import SwiftUI

/// TMDB's rendition sizes are URL components, not separate artwork identities.
struct TMDBArtworkRendition {
    private enum Size {
        case original
        case width(Int)
        case height(Int)
    }

    let identity: String
    private let size: Size

    init?(_ url: URL) {
        let path = url.pathComponents
        guard url.host == "image.tmdb.org", path.count == 5, path[1] == "t", path[2] == "p",
              var key = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let rendition = path[3]
        if rendition == "original" {
            size = .original
        } else if let pixels = Int(rendition.dropFirst()), pixels > 0 {
            switch rendition.first {
            case "w": size = .width(pixels)
            case "h": size = .height(pixels)
            default: return nil
            }
        } else {
            return nil
        }
        // Keep any non-size URL components as part of the identity.
        key.path = "/t/p/\(path[4])"
        guard let identity = key.string else { return nil }
        self.identity = identity
    }

    /// Downsize only public TMDB backdrops; don't rewrite arbitrary addon URLs.
    static func lightweightBackdrop(_ url: URL) -> URL? {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, Self(url) != nil,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.path = "/t/p/w300/" + url.lastPathComponent
        guard let preview = components.url, canUpgrade(preview, to: url) else { return nil }
        return preview
    }

    /// Keep a matched navigation image when detail supplies different artwork or a smaller size.
    static func canUpgrade(_ current: URL, to candidate: URL) -> Bool {
        guard let old = Self(current), let new = Self(candidate), old.identity == new.identity else { return false }
        switch (old.size, new.size) {
        case (.original, _): return false
        case (_, .original): return true
        case let (.width(lhs), .width(rhs)), let (.height(lhs), .height(rhs)): return rhs > lhs
        default: return false // Different size axes cannot be compared without the image dimensions.
        }
    }
}

/// Shared artwork loader: one request and decoded cache entry per URL. Keep decoding off
/// the main actor and cap sources that would otherwise allocate full-resolution bitmaps.
@MainActor
final class HeroImageStore {
    static let shared = HeroImageStore()
    private let cache = NSCache<NSURL, CGImage>()
    private var running: [URL: Task<CGImage?, Never>] = [:]
    private var cachedVariants: [String: Set<URL>] = [:]

    private init() { cache.totalCostLimit = 96 << 20 }

    func image(_ url: URL?) -> CGImage? { url.flatMap { cache.object(forKey: $0 as NSURL) } }

    /// Only TMDB's size component may differ; never carry a previous episode's still across a reuse.
    func representsSameArtwork(_ lhs: URL, as rhs: URL) -> Bool {
        if lhs == rhs { return true }
        guard let key = artworkKey(lhs) else { return false }
        return key == artworkKey(rhs)
    }

    /// The sharpest live decoded variant, not simply the last size that finished loading.
    /// This is deliberately cache-only, so fast scrolling never starts preview downloads.
    func preview(_ url: URL) -> CGImage? {
        guard let key = artworkKey(url), let variants = cachedVariants[key] else { return nil }
        return variants.lazy.filter { $0 != url }.compactMap { self.image($0) }
            .max { pixelCount($0) < pixelCount($1) }
    }

    fileprivate func pixelCount(_ image: CGImage) -> Int { image.width * image.height }

    private func artworkKey(_ url: URL) -> String? {
        TMDBArtworkRendition(url)?.identity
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
                if cachedVariants.count >= 512 {
                    cachedVariants = cachedVariants.compactMapValues { variants in
                        let live = variants.filter { self.image($0) != nil }
                        return live.isEmpty ? nil : live
                    }
                }
                if cachedVariants[key] != nil || cachedVariants.count < 512 {
                    var variants = cachedVariants[key, default: []].filter { self.image($0) != nil }
                    if variants.count < 8 { variants.insert(url) }
                    cachedVariants[key] = variants
                }
            }
        }
        return image
    }
}

/// The artwork visible when a Spotlight card is opened. Keep a cold placeholder or a
/// decoded image stable until the measured navigation animation has settled.
enum HeroImageSnapshot {
    case picture(CGImage)
    case placeholder

    @MainActor static func capture(_ url: URL?, preview: Bool = false) -> Self {
        guard let url else { return .placeholder }
        let exact = HeroImageStore.shared.image(url)
        let variant = preview ? HeroImageStore.shared.preview(url) : nil
        let image = [exact, variant].compactMap { $0 }.max { $0.width * $0.height < $1.width * $1.height }
        return image.map(Self.picture) ?? .placeholder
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
    var progressiveURL: URL? = nil
    var keepsFallbackSharp = false
    var frozen: HeroImageSnapshot? = nil
    @ViewBuilder var placeholder: (Bool) -> Placeholder
    private struct Frame {
        let url: URL
        let image: CGImage
    }

    private struct Preview {
        let image: CGImage
        var isFallback = false
    }

    private struct Handoff {
        let id = UUID()
        let url: URL
        let preview: Preview
    }

    @State private var displayed: Frame?
    @State private var lightweight: Frame?
    @State private var handoff: Handoff?
    @State private var failedURL: URL?

    var body: some View {
        let active: CGImage? = {
            if let frozen {
                if case .picture(let image) = frozen { return image }
                return nil
            }
            return url.flatMap { target in
                if let displayed, displayed.url == target { return displayed.image }
                // Let the task stage even a warm upgrade if a lower-resolution frame is visible.
                if lightweight?.url == target ||
                    displayed.map({ HeroImageStore.shared.representsSameArtwork($0.url, as: target) }) == true {
                    return nil
                }
                return bestReadyImage(for: target)
            }
        }()
        let underlying = frozen != nil ? nil : (handoff?.url == url ? handoff?.preview :
            (active == nil ? url.flatMap { preview(for: $0) } : nil))
        ZStack {
            // Reserve the placeholder's size when there is no image, and when its fade begins.
            if active == nil || showsCachedPreview {
                placeholder(url == nil || failedURL == url).transition(.opacity)
            }
            if let underlying {
                if underlying.isFallback {
                    picture(underlying.image).blur(radius: 12, opaque: true).opacity(0.65)
                } else {
                    picture(underlying.image)
                }
            }
            if let active {
                picture(active).transition(.opacity)
            }
        }
        .task(id: ProgressiveKey(target: url, preview: progressiveURL, frozen: frozen != nil)) {
            guard frozen == nil, let url, let progressiveURL else { return }
            let store = HeroImageStore.shared
            guard store.image(url) == nil, sameArtworkPreview(for: url) == nil,
                  let preview = await store.load(progressiveURL), !Task.isCancelled,
                  store.image(url) == nil else { return }
            lightweight = Frame(url: url, image: preview)
        }
        .task(id: LoadKey(url: url, frozen: frozen != nil)) {
            guard !Task.isCancelled else { return }
            if let frozen {
                if case .picture(let image) = frozen, let url {
                    displayed = Frame(url: url, image: image)
                }
                return
            }
            handoff = nil
            failedURL = nil
            guard let url else { displayed = nil; return }
            let store = HeroImageStore.shared
            let ready: CGImage
            if let cached = bestReadyImage(for: url) {
                ready = cached
            } else {
                if let displayed, !store.representsSameArtwork(displayed.url, as: url) {
                    self.displayed = nil
                }
                guard let loaded = await store.load(url) else {
                    if !Task.isCancelled { failedURL = url }
                    return
                }
                guard !Task.isCancelled else { return }
                // Other surfaces can warm a sharper variant while this request is in flight.
                ready = bestReadyImage(for: url) ?? loaded
            }
            let frame = Frame(url: url, image: ready)
            if reduceMotion || (store.image(url) != nil && preview(for: url) == nil &&
                                active != nil) {
                // A decoded frame already drawn on the first pass does not need another fade.
                displayed = frame
            } else {
                // The small rendition may have finished while the full image was loading.
                let transition = preview(for: url).map { Handoff(url: url, preview: $0) }
                handoff = transition
                withAnimation(.easeInOut(duration: 0.24), completionCriteria: .logicallyComplete) {
                    displayed = frame
                } completion: {
                    // Hold the original under the entire fade; an old completion must not
                    // clear the handoff for a newer request after fast scrolling.
                    if handoff?.id == transition?.id { handoff = nil }
                }
            }
        }
    }

    private struct ProgressiveKey: Hashable {
        let target: URL?
        let preview: URL?
        let frozen: Bool
    }

    private struct LoadKey: Hashable {
        let url: URL?
        let frozen: Bool
    }

    /// An exact cache hit can still be lower-quality than the image already on screen.
    private func bestReadyImage(for target: URL) -> CGImage? {
        let store = HeroImageStore.shared
        guard let exact = store.image(target) else { return nil }
        if let same = sameArtworkPreview(for: target), store.pixelCount(same) > store.pixelCount(exact) {
            return same
        }
        return exact
    }

    private func sameArtworkPreview(for target: URL) -> CGImage? {
        let store = HeroImageStore.shared
        let previous = displayed.flatMap {
            store.representsSameArtwork($0.url, as: target) ? $0.image : nil
        }
        let variant = showsCachedPreview ? store.preview(target) : nil
        let small = lightweight.flatMap { $0.url == target ? $0.image : nil }
        return [previous, variant, small].compactMap { $0 }
            .max { store.pixelCount($0) < store.pixelCount($1) }
    }

    private func preview(for target: URL) -> Preview? {
        if let image = sameArtworkPreview(for: target) { return Preview(image: image) }
        guard showsCachedPreview, failedURL != target,
              let fallback = HeroImageStore.shared.image(previewURL) else { return nil }
        return Preview(image: fallback, isFallback: !keepsFallbackSharp)
    }

    private func picture(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: contentMode)
    }
}

/// Full-width art that takes exactly the size it is offered.
struct HeroArt: View {
    let url: URL?
    var frozen: HeroImageSnapshot? = nil
    var progressive = false

    var body: some View {
        Rectangle().fill(.clear)
            .overlay {
                HeroImage(url: url, showsCachedPreview: true,
                          progressiveURL: progressive ? url.flatMap(TMDBArtworkRendition.lightweightBackdrop) : nil,
                          frozen: frozen) { _ in ArtworkPlaceholder() }
            }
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
    var frozen: HeroImageSnapshot? = nil
    var stableSlot = false

    var body: some View {
        if stableSlot {
            let alignment: Alignment = centered ? .bottom : .bottomLeading
            Color.clear
                .heroFrame(width: isCompact ? 260 : 340, height: isCompact ? 90 : 110)
                .overlay(alignment: alignment) {
                    HeroImage(url: url, contentMode: .fit, frozen: frozen) { _ in
                        name.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
        } else if let url {
            HeroImage(url: url, contentMode: .fit, frozen: frozen) { _ in name }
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
