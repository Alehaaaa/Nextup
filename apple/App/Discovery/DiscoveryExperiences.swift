#if os(iOS)
import SwiftUI
import CoreGraphics
import NextupKit

/// Entry points sit above the ordinary Discover catalog without replacing its source picker.
struct DiscoverExperiences: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Explore").font(.title3.bold())
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { cards }
                VStack(spacing: 10) { cards }
            }
        }
        .padding(.bottom, 4)
    }

    @ViewBuilder private var cards: some View {
        tile("Movie DNA", subtitle: "Your taste, decoded", symbol: "waveform.path", tint: .purple, page: .movieDNA)
        tile("Universes", subtitle: "Explore film collections", symbol: "circle.hexagongrid", tint: .blue, page: .universes)
        tile("Orbit", subtitle: "Find a film by color", symbol: "circle.grid.cross", tint: .orange, page: .orbit)
    }

    private func tile(_ title: String, subtitle: String, symbol: String, tint: Color, page: AppPage) -> some View {
        NavigationLink(value: page) {
            VStack(alignment: .leading, spacing: 7) {
                Image(systemName: symbol).font(.title2.weight(.medium)).foregroundStyle(tint)
                Text(title).font(.headline).fixedSize(horizontal: true, vertical: false)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(minWidth: 105, maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.10), in: .rect(cornerRadius: Theme.corner))
            .overlay { RoundedRectangle(cornerRadius: Theme.corner).strokeBorder(tint.opacity(0.18)) }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

private enum DiscoveryCatalog {
    static func distinct(_ items: [MediaItem], limit: Int) -> [MediaItem] {
        var result: [MediaItem] = []
        for item in items where !result.contains(where: { $0.isSameTitle(as: item) }) {
            result.append(item)
            if result.count >= limit { break }
        }
        return result
    }

    static func enrich(_ items: [MediaItem], client: TMDBClient) async -> [TasteCandidate] {
        var result: [TasteCandidate] = []
        for start in stride(from: 0, to: items.count, by: 4) {
            guard !Task.isCancelled else { break }
            let batch = Array(items[start..<min(start + 4, items.count)])
            let resolved = await withTaskGroup(of: (Int, MediaItem).self) { group in
                for (i, item) in batch.enumerated() {
                    group.addTask {
                        guard item.tmdbID == nil, !Task.isCancelled,
                              let imdb = item.imdbID, let found = try? await client.find(imdbID: imdb),
                              found.kind == item.kind else { return (i, item) }
                        return (i, item.filled(from: found))
                    }
                }
                var values: [(Int, MediaItem)] = []
                for await value in group { values.append(value) }
                return values.sorted { $0.0 < $1.0 }.map { $0.1 }
            }
            result += await TasteCatalog.enrich(resolved, with: client)
        }
        return result
    }
}

struct MovieDNAView: View {
    @Environment(AppModel.self) private var model
    @State private var dna: MovieDNA?
    @State private var recommendations: [MediaItem] = []
    @State private var loading = false
    @State private var issue: String?
    @State private var refresh = UUID()

    private struct Key: Hashable {
        let accounts: Int
        let ratings: Int
        let favorites: [String]
        let history: [String]
        let refresh: UUID
    }
    private var key: Key {
        Key(accounts: model.accountsRevision, ratings: model.tasteShelfRevision,
            favorites: model.favorites.map(\.id), history: model.watchedHistory.recentlyWatched(limit: 18).map { $0.item.id }, refresh: refresh)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 9) {
                    Label("Movie DNA", systemImage: "waveform.path").font(.largeTitle.bold())
                    Text("Your reactions, favorites and viewing history. Actual Taste Match votes count the most; viewing alone is a weak clue.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let dna {
                        HStack(alignment: .top, spacing: 16) {
                            metric("\(dna.ratedTitles)", "Rated")
                            metric("\(dna.favoriteTitles)", "Favorite clues")
                            metric("\(dna.watchedSample)", "History sample")
                        }
                        Label(dna.confidence, systemImage: "chart.bar.xaxis")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    NavigationLink(value: AppPage.tasteMatch) {
                        Label("Refine with Taste Match", systemImage: "sparkles.rectangle.stack")
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                }
                .padding(20)
                .background(.regularMaterial, in: .rect(cornerRadius: 22))

                if loading { ProgressView("Reading your taste…").frame(maxWidth: .infinity) }
                if let dna, !dna.traits.isEmpty {
                    VStack(alignment: .leading, spacing: 13) {
                        Text("Your strongest signals").font(.title3.bold())
                        ForEach(Array(dna.traits.prefix(10))) { trait in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(trait.facet.label).font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text("\(trait.support) titles").font(.caption).foregroundStyle(.secondary)
                                }
                                ProgressView(value: max(0, min(1, (trait.score - 0.5) * 2)))
                                    .tint(Theme.accent)
                                    .accessibilityLabel(trait.facet.label)
                                    .accessibilityValue("\(trait.support) supporting titles")
                            }
                        }
                    }
                } else if !loading {
                    Text("A few more ratings or favorites will make this more useful.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !recommendations.isEmpty {
                    Text("For your DNA").font(.title3.bold())
                    LazyVGrid(columns: Theme.posterGrid, alignment: .leading, spacing: 16) {
                        ForEach(recommendations) { item in
                            NavigationLink(value: item) { PosterCard(item: item, caption: Format.yearAndRating(item)) }
                                .buttonStyle(.plain)
                                .titleContextMenu(for: item) { TitleContextMenu(item: item) }
                        }
                    }
                }
                if let issue {
                    Text(issue).font(.callout).foregroundStyle(.secondary)
                    Button("Try Again") { refresh = UUID() }.buttonStyle(.bordered)
                }
            }.padding(Theme.gutter)
        }
        .navigationTitle("Movie DNA").inlineTitle()
        .task(id: key) { await load(key) }
        .refreshable { refresh = UUID() }
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title2.bold().monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor private func load(_ request: Key) async {
        loading = true; issue = nil; dna = nil; recommendations = []
        let journal = TasteJournal.read(model.defaults)
        let tmdb = model.tmdb
        let favorites = DiscoveryCatalog.distinct(model.favorites, limit: 18)
        let history = DiscoveryCatalog.distinct(model.watchedHistory.recentlyWatched(limit: 18).map(\.item), limit: 18)
        // Give the user a meaningful result with no connection, using existing reactions.
        dna = MovieDNA(profile: journal.profile, favorites: favorites.map {
            TasteCandidate(item: $0, facets: TMDBClient.basicTasteFacets(for: $0))
        }, watched: history.map { TasteCandidate(item: $0, facets: TMDBClient.basicTasteFacets(for: $0)) })
        defer { if !Task.isCancelled && key == request { loading = false } }
        guard tmdb.isConfigured else {
            issue = "Connect TMDB to add genres, themes, and personalized film suggestions."
            return
        }
        let favored = await DiscoveryCatalog.enrich(favorites, client: tmdb)
        let watched = await DiscoveryCatalog.enrich(history, client: tmdb)
        guard !Task.isCancelled, key == request else { return }
        let result = MovieDNA(profile: journal.profile, favorites: favored, watched: watched)
        dna = result
        // Explicit negative reactions must not be reintroduced by favourites or history.
        let negatives = Set(journal.profile.ratingHistory.filter { [.pass, .hate].contains($0.vote) }.map(\.id))
        let seeds = DiscoveryCatalog.distinct(journal.anchors + favored.map(\.item), limit: 6).filter {
            $0.tmdbID != nil && negatives.isDisjoint(with: $0.playbackKeys(season: nil, episode: nil))
        }
        guard !seeds.isEmpty else { return }
        let nearby = await TasteCatalog.neighbours(Array(seeds.prefix(4)), with: tmdb)
        guard !Task.isCancelled, key == request else { return }
        let clean = DiscoveryCatalog.distinct(nearby.filter { item in
            item.kind == .movie && item.posterURL != nil && !model.isTasteWatched(item) &&
            negatives.isDisjoint(with: item.playbackKeys(season: nil, episode: nil)) &&
            !seeds.contains(where: { $0.isSameTitle(as: item) })
        }, limit: 22)
        let enriched = await DiscoveryCatalog.enrich(clean, client: tmdb)
        guard !Task.isCancelled, key == request else { return }
        recommendations = Array(enriched.enumerated().sorted {
            let a = result.affinity(for: $0.element), b = result.affinity(for: $1.element)
            return a == b ? $0.offset < $1.offset : a > b
        }.prefix(15).map { $0.element.item })
        if recommendations.isEmpty { issue = "No new suggestions returned. You can refine your ratings or try again." }
    }
}

struct UniversesView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var refs: [TMDBRef] = []
    @State private var busy = true
    @State private var error = false
    @State private var refresh = UUID()

    private struct Key: Hashable { let query: String; let accounts: Int; let refresh: UUID }
    private var key: Key { Key(query: query.trimmingCharacters(in: .whitespacesAndNewlines), accounts: model.accountsRevision, refresh: refresh) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Follow a film universe in release order. See what you’ve watched and what’s next.")
                    .foregroundStyle(.secondary).font(.subheadline)
                if !model.hasTMDB {
                    ContentUnavailableView("Connect TMDB", systemImage: "film.stack", description: Text("Collections use the official TMDB catalog."))
                } else if busy && refs.isEmpty {
                    ProgressView("Finding universes…").frame(maxWidth: .infinity).padding(.top, 40)
                } else if error && refs.isEmpty {
                    ContentUnavailableView { Label("Couldn’t load collections", systemImage: "wifi.exclamationmark") } description: { Text("Check your connection and try again.") } actions: {
                        Button("Try Again") { refresh = UUID() }
                    }
                } else if refs.isEmpty {
                    ContentUnavailableView("No collections found", systemImage: "film.stack", description: Text("Try a franchise name in Search."))
                } else {
                    Text(key.query.isEmpty ? "Explore collections" : "Search results").font(.title3.bold())
                    LazyVStack(spacing: 12) {
                        ForEach(refs) { ref in
                            NavigationLink(value: AppPage.universe(ref)) {
                                HStack(spacing: 14) {
                                    HeroArt(url: ref.imageURL).frame(width: 124, height: 75)
                                        .clipShape(.rect(cornerRadius: 10))
                                    Text(ref.name).font(.headline).multilineTextAlignment(.leading)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                }.padding(10).background(.primary.opacity(0.055), in: .rect(cornerRadius: Theme.corner))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.padding(Theme.gutter)
        }
        .navigationTitle("Universes")
        .searchable(text: $query, prompt: "Search film collections")
        .task(id: key) { await load(key) }
        .refreshable { refresh = UUID() }
    }

    @MainActor private func load(_ request: Key) async {
        busy = true; error = false; refs = []
        defer { if !Task.isCancelled, key == request { busy = false } }
        guard model.hasTMDB else { return }
        let tmdb = model.tmdb
        if !request.query.isEmpty {
            do {
                try await Task.sleep(for: .milliseconds(300))
                let found = try await tmdb.searchCollections(request.query)
                guard !Task.isCancelled, key == request else { return }
                var seen = Set<Int>()
                refs = found.filter { seen.insert($0.id).inserted }
            } catch {
                if !Task.isCancelled, key == request { self.error = true }
            }
            return
        }
        do {
            let popular = try await tmdb.list(.popularMovies)
            guard !Task.isCancelled, key == request else { return }
            let local = model.favorites + model.watchedHistory.recentlyWatched(limit: 10).map(\.item)
            let seeds = DiscoveryCatalog.distinct(Array(local.filter { $0.kind == .movie }.prefix(10)) + popular, limit: 24)
            var seen = Set<Int>()
            for start in stride(from: 0, to: seeds.count, by: 4) {
                let found = await withTaskGroup(of: (Int, TMDBRef?).self) { group in
                    for (i, item) in seeds[start..<min(start + 4, seeds.count)].enumerated() {
                        group.addTask { (i, try? await tmdb.collectionReference(for: item)) }
                    }
                    var result: [(Int, TMDBRef?)] = []
                    for await value in group { result.append(value) }
                    return result.sorted { $0.0 < $1.0 }.compactMap { $0.1 }
                }
                guard !Task.isCancelled, key == request else { return }
                refs += found.filter { seen.insert($0.id).inserted }
            }
        } catch { if !Task.isCancelled, key == request { self.error = true } }
    }
}

struct UniverseTimelineView: View {
    @Environment(AppModel.self) private var model
    let ref: TMDBRef
    @State private var detail: CollectionDetail?
    @State private var loading = true
    @State private var failed = false
    @State private var retry = UUID()
    private struct Key: Hashable { let accounts: Int; let retry: UUID }
    private var key: Key { Key(accounts: model.accountsRevision, retry: retry) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HeroArt(url: detail?.ref.imageURL ?? ref.imageURL)
                    .aspectRatio(16/9, contentMode: .fit).clipShape(.rect(cornerRadius: 18))
                Text(ref.name).font(.largeTitle.bold())
                if let detail {
                    let released = detail.releasedParts()
                    let watched = released.filter { model.isMovieWatched($0) }.count
                    if !released.isEmpty {
                        Text("\(watched) of \(released.count) released films watched").font(.headline)
                        ProgressView(value: Double(watched), total: Double(released.count)).tint(Theme.accent)
                    }
                    if !detail.overview.isEmpty { Text(detail.overview).font(.subheadline).foregroundStyle(.secondary) }
                    if let next = released.first(where: { !model.isMovieWatched($0) }) {
                        NavigationLink(value: next) {
                            Label("Next unwatched: \(next.title)", systemImage: "play.circle")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.borderedProminent)
                    }
                    Text("Release timeline").font(.title3.bold())
                    ForEach(Array(detail.parts.enumerated()), id: \.element.id) { index, item in
                        NavigationLink(value: item) {
                            HStack(alignment: .center, spacing: 14) {
                                VStack(spacing: 7) {
                                    Image(systemName: model.isMovieWatched(item) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(model.isMovieWatched(item) ? Theme.accent : Color.secondary)
                                    if index + 1 < detail.parts.count { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 1, height: 36) }
                                }.accessibilityHidden(true)
                                ArtworkImage(url: item.posterURL).frame(width: 56, height: 84)
                                    .clipShape(.rect(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).font(.headline)
                                    if let id = item.tmdbID, let date = detail.releaseDates[id] {
                                        Text(date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Text(item.year.map(String.init) ?? "Date unannounced").font(.caption).foregroundStyle(.secondary)
                                    }
                                    if model.isMovieWatched(item) { Text("Watched").font(.caption).foregroundStyle(Theme.accent) }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                } else if loading {
                    ProgressView("Loading collection…").frame(maxWidth: .infinity)
                } else if failed {
                    Button("Couldn’t load. Try Again") { retry = UUID() }.buttonStyle(.bordered)
                }
            }.padding(Theme.gutter)
        }.navigationTitle("Universe").inlineTitle()
        .task(id: key) {
            let request = key
            loading = true; failed = false; detail = nil
            do {
                let item = try await model.tmdb.collection(id: ref.id)
                guard !Task.isCancelled, key == request else { return }
                detail = item
            } catch { if !Task.isCancelled, key == request { failed = true } }
            if !Task.isCancelled, key == request { loading = false }
        }
    }
}

private struct OrbitSwatch: Identifiable, Sendable {
    let name: String
    let color: OrbitColor
    var id: String { name }
    var display: Color { Color(red: color.red, green: color.green, blue: color.blue) }
    static let all: [Self] = [
        .init(name: "Crimson", color: .init(0.76, 0.13, 0.17)),
        .init(name: "Amber", color: .init(0.93, 0.52, 0.17)),
        .init(name: "Gold", color: .init(0.89, 0.78, 0.29)),
        .init(name: "Forest", color: .init(0.20, 0.48, 0.31)),
        .init(name: "Teal", color: .init(0.13, 0.59, 0.60)),
        .init(name: "Blue", color: .init(0.21, 0.36, 0.78)),
        .init(name: "Violet", color: .init(0.58, 0.32, 0.74)),
        .init(name: "Monochrome", color: .init(0.34, 0.34, 0.34))
    ]
}

private struct OrbitSample: Identifiable, Sendable {
    let item: MediaItem
    let scores: [String: Double]
    var id: String { item.id }

    static func pixels(in image: CGImage) -> [OrbitColor] {
        let side = 18
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let rendered = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let cg = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            cg.interpolationQuality = .medium
            cg.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard rendered else { return [] }
        return stride(from: 0, to: rgba.count, by: 4).compactMap { i in
            guard rgba[i+3] > 200 else { return nil }
            let a = Double(rgba[i+3])
            return OrbitColor(Double(rgba[i])/a, Double(rgba[i+1])/a, Double(rgba[i+2])/a)
        }
    }
}

struct OrbitView: View {
    @Environment(AppModel.self) private var model
    @State private var selected = "Teal"
    @State private var samples: [OrbitSample] = []
    @State private var busy = true
    @State private var issue: String?
    @State private var refresh = UUID()
    private struct Key: Hashable { let accounts: Int; let refresh: UUID }
    private var key: Key { Key(accounts: model.accountsRevision, refresh: refresh) }
    private var swatch: OrbitSwatch { OrbitSwatch.all.first { $0.name == selected } ?? OrbitSwatch.all[0] }
    private var ranked: [MediaItem] {
        let name = swatch.name
        var scored: [(item: MediaItem, score: Double)] = []
        for sample in samples {
            let score: Double = sample.scores[name] ?? 0
            if score > 0.025 {
                scored.append((item: sample.item, score: score))
            }
        }
        scored.sort { lhs, rhs in
            if lhs.score == rhs.score {
                return lhs.item.id < rhs.item.id
            }
            return lhs.score > rhs.score
        }
        let top = scored.prefix(24)
        return top.map { $0.item }
    }

    var body: some View {
        let shown = ranked
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Find your next film by color.").font(.title2.bold())
                    Text("Orbit samples real movie artwork, then ranks its palette by perceptual color similarity. It’s a visual discovery tool, not a cinematography rating.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 65), spacing: 12)], spacing: 12) {
                        ForEach(OrbitSwatch.all) { color in
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { selected = color.name }
                            } label: {
                                VStack(spacing: 6) {
                                    Circle().fill(color.display).frame(width: 44, height: 44)
                                        .overlay {
                                            if color.name == selected { Image(systemName: "checkmark").font(.headline.bold()).foregroundStyle(.white).shadow(radius: 3) }
                                        }
                                        .padding(4).overlay { Circle().strokeBorder(color.name == selected ? Color.primary : .clear, lineWidth: 2) }
                                    Text(color.name).font(.caption).foregroundStyle(.primary)
                                }.frame(maxWidth: .infinity)
                            }.buttonStyle(.plain).accessibilityAddTraits(color.name == selected ? [.isSelected] : [])
                        }
                    }
                }.padding(18).background(swatch.display.opacity(0.10), in: .rect(cornerRadius: 20))
                if busy { ProgressView("Sampling artwork…").frame(maxWidth: .infinity) }
                Text("\(swatch.name) Orbit").font(.title3.bold())
                if !shown.isEmpty {
                    LazyVGrid(columns: Theme.posterGrid, alignment: .leading, spacing: 16) {
                        ForEach(shown) { item in
                            NavigationLink(value: item) { PosterCard(item: item, caption: Format.yearAndRating(item)) }
                                .buttonStyle(.plain)
                                .titleContextMenu(for: item) { TitleContextMenu(item: item) }
                        }
                    }
                } else if !busy {
                    Text(issue ?? "No strong color matches in this sample. Choose another palette or refresh.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Refresh Artwork") { refresh = UUID() }.buttonStyle(.bordered)
                }
                if !samples.isEmpty { Text("Sampled \(samples.count) movie artworks").font(.caption).foregroundStyle(.secondary) }
            }.padding(Theme.gutter)
        }.navigationTitle("Orbit")
        .task(id: key) { await load(key) }
        .refreshable { refresh = UUID() }
    }

    @MainActor private func load(_ request: Key) async {
        samples = []; busy = true; issue = nil
        defer { if key == request, !Task.isCancelled { busy = false } }
        guard model.hasTMDB else { issue = "Connect TMDB to browse movie artwork."; return }
        let tmdb = model.tmdb
        async let trending = try? tmdb.list(.trendingMovies)
        async let popular = try? tmdb.list(.popularMovies, page: 2)
        let (trendingItems, popularItems) = await (trending, popular)
        let catalog = (trendingItems ?? []) + (popularItems ?? [])
        guard key == request, !Task.isCancelled else { return }
        let candidates = DiscoveryCatalog.distinct(catalog, limit: 40)
        for start in stride(from: 0, to: candidates.count, by: 4) {
            let batch = Array(candidates[start..<min(start + 4, candidates.count)])
            let results = await withTaskGroup(of: (Int, OrbitSample?).self) { group in
                for (index, item) in batch.enumerated() {
                    group.addTask {
                        guard !Task.isCancelled, let url = item.backdropURL ?? item.posterURL,
                              url.host == "image.tmdb.org", url.scheme == "https",
                              let image = await HeroImageStore.shared.load(TMDBArtworkRendition.lightweightBackdrop(url) ?? url)
                        else { return (index, nil) }
                        let pixels = OrbitSample.pixels(in: image)
                        guard !pixels.isEmpty else { return (index, nil) }
                        let scores = Dictionary(uniqueKeysWithValues: OrbitSwatch.all.map { ($0.name, OrbitColor.match(pixels, target: $0.color)) })
                        return (index, OrbitSample(item: item, scores: scores))
                    }
                }
                var found: [(Int, OrbitSample?)] = []
                for await result in group { found.append(result) }
                return found.sorted { $0.0 < $1.0 }.compactMap { $0.1 }
            }
            guard !Task.isCancelled, key == request else { return }
            samples += results
        }
        if samples.isEmpty { issue = "Couldn’t sample the catalog’s artwork." }
    }
}
#endif
