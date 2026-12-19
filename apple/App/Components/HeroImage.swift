import Foundation
import NextupKit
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

    static func spotlightPreview(_ url: URL?) -> URL? {
        url.flatMap(lightweightBackdrop)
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
    private var recentFailures: [URL: Date] = [:]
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

    func load(_ url: URL, priority: TaskPriority = .userInitiated) async -> CGImage? {
        if let image = image(url) { return image }
        if let task = running[url] { return await task.value }
        if let expires = recentFailures[url], expires > Date() { return nil }
        let task = Task.detached(priority: priority) { () -> CGImage? in
            let start = ContinuousClock.now
            let provider = url.host == "image.tmdb.org" ? "TMDB" : "catalog"
            let data: Data
            do {
                let (body, response) = try await URLSession.shared.data(from: url)
                if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
                    Log.info("\(provider) artwork HTTP \(status)", "artwork")
                    return nil
                }
                data = body
            } catch {
                let error = error as NSError
                if error.code != NSURLErrorCancelled {
                    Log.info("\(provider) artwork request failed (\(error.domain) \(error.code))", "artwork")
                }
                return nil
            }
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                Log.info("\(provider) artwork response is not a decodable image", "artwork")
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 1_920
            ]
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            let elapsed = start.duration(to: .now)
            if image == nil { Log.info("\(provider) artwork decode failed", "artwork") }
            else if elapsed > .seconds(2) { Log.info("\(provider) artwork loaded in \(elapsed)", "artwork") }
            return image
        }
        running[url] = task
        let image = await task.value
        running[url] = nil
        if image == nil {
            if recentFailures.count >= 128 { recentFailures = recentFailures.filter { $0.value > Date() } }
            if recentFailures.count < 128 { recentFailures[url] = Date().addingTimeInterval(15) }
        } else {
            recentFailures[url] = nil
        }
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
    var blursLowResolutionPreview = false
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
        if let image = sameArtworkPreview(for: target) {
            let isLowResolution = blursLowResolutionPreview && HeroImageStore.shared.image(previewURL) === image
            return Preview(image: image, isFallback: isLowResolution)
        }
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
    var spotlightPreviewURL: URL? = nil
    var progressive = false

    var body: some View {
        let preview = spotlightPreviewURL ?? (progressive ? TMDBArtworkRendition.spotlightPreview(url) : nil)
        Rectangle().fill(.clear)
            .overlay {
                HeroImage(url: url, showsCachedPreview: true, previewURL: preview,
                          progressiveURL: preview, blursLowResolutionPreview: preview != nil,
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
    var showsLoadingPlaceholder = false

    private var placeholder: some View {
        LoadingText(sample: "Featured Title", font: .largeTitle.bold(), centered: centered)
            .accessibilityLabel(title)
    }

    var body: some View {
        if let url {
            HeroImage(url: url, contentMode: .fit, frozen: frozen) { failed in
                if showsLoadingPlaceholder && !failed { placeholder } else { name }
            }
                .heroFrame(maxWidth: isCompact ? 260 : 340, maxHeight: isCompact ? 90 : 110,
                           alignment: centered ? .bottom : .bottomLeading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
        } else if showsLoadingPlaceholder {
            placeholder
        } else {
            name
        }
    }

    private var name: some View {
        Text(title).heroFont(.largeTitle, .bold).lineLimit(2).minimumScaleFactor(0.6)
            .multilineTextAlignment(centered ? .center : .leading)
    }
}
