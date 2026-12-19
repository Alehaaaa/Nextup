import AppKit
import SwiftUI
import WidgetKit

@main
struct NextupMacWidgets: WidgetBundle {
    var body: some Widget {
        ShelfWidget(shelf: .upNext)
        ShelfWidget(shelf: .resume)
        ShelfWidget(shelf: .watchlist)
        ShelfWidget(shelf: .spotlight)
        ShelfWidget(shelf: .doubleFeature)
    }
}

private struct ShelfWidget: Widget {
    let shelf: WidgetShelf

    init() { shelf = .upNext }
    init(shelf: WidgetShelf) { self.shelf = shelf }
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: shelf.kind, provider: ShelfProvider(shelf: shelf)) { entry in
            ShelfWidgetView(entry: entry)
        }
        .configurationDisplayName(shelf.title)
        .description(shelf.summary)
        .supportedFamilies(shelf == .doubleFeature ? [.systemMedium, .systemLarge] : [.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct ShelfEntry: TimelineEntry {
    var date = Date()
    let shelf: WidgetShelf
    var items: [NextupWidgetCard] = []
    var art: [String: Data] = [:]
    var preview = false
}

private struct ShelfProvider: TimelineProvider {
    let shelf: WidgetShelf

    func placeholder(in context: Context) -> ShelfEntry {
        let cards = (0..<4).map { index in
            NextupWidgetCard(title: ["The Long Way Home", "After the Rain", "Across the Water", "Night Train"][index],
                             subtitle: shelf == .upNext ? "S02E03 · Next episode" : shelf == .resume ? "32 min left" : "Film",
                             id: "sample-\(index)", mediaKind: "movie", tmdbID: nil, imdbID: nil,
                             year: nil, season: nil, episode: nil, progress: shelf == .resume ? 0.62 : nil, artKey: nil)
        }
        return ShelfEntry(shelf: shelf, items: cards, preview: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (ShelfEntry) -> Void) {
        let entry = snapshot()
        completion(context.isPreview && entry.items.isEmpty ? placeholder(in: context) : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ShelfEntry>) -> Void) {
        completion(Timeline(entries: [snapshot()], policy: .after(.now.addingTimeInterval(60 * 60))))
    }

    private func snapshot() -> ShelfEntry {
        let snapshot = NextupWidgetSnapshot.load()
        return ShelfEntry(shelf: shelf, items: Array((snapshot.rows[shelf] ?? []).prefix(4)), art: snapshot.artworks)
    }
}

private struct ShelfWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ShelfEntry
    private var small: Bool { family == .systemSmall }
    private var limit: Int { small ? 1 : family == .systemLarge && entry.shelf != .doubleFeature ? 4 : 2 }
    private var purple: Color { Color(red: 0.71, green: 0.61, blue: 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: small ? 6 : 8) {
            Label(entry.shelf.title, systemImage: entry.shelf.symbol)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .labelStyle(ShelfHeaderStyle(tint: purple))
            if entry.items.isEmpty {
                Link(destination: entry.shelf.link()) {
                    VStack(alignment: .leading, spacing: 5) {
                        Image(systemName: entry.shelf.symbol).font(.title2).foregroundStyle(purple)
                        Text(entry.shelf.emptyHint).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            } else {
                GeometryReader { proxy in
                    let columns = small ? 1 : 2
                    let twoRows = limit == 4 && entry.items.count > 2
                    let height = max(36, (proxy.size.height - (twoRows ? 8 : 0)) / (twoRows ? 2 : 1))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: columns), spacing: 8) {
                        ForEach(Array(entry.items.prefix(limit))) { item in
                            let tile = WidgetTile(item: item, artwork: item.artKey.flatMap { entry.art[$0] },
                                                  symbol: entry.shelf.symbol, height: height, preview: entry.preview)
                            if small || entry.preview { tile }
                            else { Link(destination: entry.shelf.link(card: item)) { tile }.buttonStyle(.plain) }
                        }
                    }
                }
            }
        }
        .widgetURL(small && !entry.preview ? entry.items.first.map { entry.shelf.link(card: $0) } ?? entry.shelf.link() : entry.shelf.link())
        .containerBackground(for: .widget) {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                LinearGradient(colors: [.purple.opacity(0.17), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }
}

private struct ShelfHeaderStyle: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.foregroundStyle(tint).widgetAccentable()
            configuration.title
        }
    }
}

private struct WidgetTile: View {
    let item: NextupWidgetCard
    let artwork: Data?
    let symbol: String
    let height: CGFloat
    let preview: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Color.clear.overlay {
                if let artwork, let image = NSImage(data: artwork) {
                    Image(nsImage: image).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill()
                } else {
                    LinearGradient(colors: [.indigo.opacity(0.75), .purple.opacity(0.35), .black.opacity(0.65)],
                                   startPoint: .topTrailing, endPoint: .bottomLeading)
                    Image(systemName: symbol).font(.title2).foregroundStyle(.white.opacity(preview ? 0.8 : 0.55))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let progress = item.progress, progress > 0, progress < 1 {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.black.opacity(0.55))
                            Capsule().fill(Color(red: 0.78, green: 0.65, blue: 1))
                                .frame(width: proxy.size.width * progress)
                        }
                    }
                    .frame(height: 3).padding(5)
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .accessibilityHidden(true)
            Text(item.title).font(.caption.weight(.semibold)).lineLimit(1)
            Text(item.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(height: height, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
