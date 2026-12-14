import ImageIO
import SwiftUI

/// Spotlight and title page artwork, decoded and kept in memory, so the page a spotlight title
/// opens draws the same art and logo in its very first frame instead of loading them again.
@MainActor
final class HeroImageStore {
    static let shared = HeroImageStore()
    private let cache = NSCache<NSURL, CGImage>()
    private var running: [URL: Task<CGImage?, Never>] = [:]

    private init() { cache.totalCostLimit = 300 << 20 }

    func image(_ url: URL?) -> CGImage? { url.flatMap { cache.object(forKey: $0 as NSURL) } }

    func load(_ url: URL) async -> CGImage? {
        if let image = image(url) { return image }
        if let task = running[url] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            // Drawn once here in the screen's own pixel format, so the first frame that shows it
            // has nothing left to decode or convert.
            guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return image }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return context.makeImage() ?? image
        }
        running[url] = task
        let image = await task.value
        running[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height) }
        return image
    }
}

/// A picture from `HeroImageStore`: at once when it is already in memory, else faded in.
struct HeroImage<Placeholder: View>: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    /// Drawn until the picture is in; `true` once it has failed.
    @ViewBuilder var placeholder: (Bool) -> Placeholder
    @State private var loaded: URL?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image = HeroImageStore.shared.image(url) {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                placeholder(failed || url == nil)
            }
        }
        // Reading `loaded` is what redraws this once the picture is in.
        .animation(.easeOut(duration: 0.25), value: loaded)
        .task(id: url) {
            guard let url, HeroImageStore.shared.image(url) == nil else { return }
            failed = false
            let image = await HeroImageStore.shared.load(url)
            if Task.isCancelled { return }
            if image == nil { failed = true } else { loaded = url }
        }
    }
}

/// Full-width art that takes exactly the size it is offered.
struct HeroArt: View {
    let url: URL?

    var body: some View {
        Rectangle().fill(.clear)
            .overlay { HeroImage(url: url) { _ in Rectangle().fill(.quaternary) } }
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
            HeroImage(url: url, contentMode: .fit) { failed in name.opacity(failed ? 1 : 0) }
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
