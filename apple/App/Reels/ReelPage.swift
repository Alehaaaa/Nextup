import AVKit
import SwiftUI
import NextupKit

/// One discovery page: a single shared native player, title art and compact discovery actions.
struct ReelPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let feed: ReelsFeed
    let reel: Reel
    let isCurrent: Bool
    let insets: EdgeInsets
    @Binding var muted: Bool
    @Binding var fillVideo: Bool
    var next: () -> Void
    let index: Int
    @State private var expanded = false

    private var playback: ReelsPlayback { feed.playback }
    private var prepared: PreparedReel? { feed.asset(for: reel) }
    private var ownsPlayer: Bool { isCurrent && playback.currentID == reel.id }
    private var failed: Bool { feed.hasFailed(reel) || (ownsPlayer && playback.failed) }
    private var clipLabel: String {
        let type = prepared?.resolvedType ?? reel.clipType
        let label: String
        switch type {
        case "Clip": label = "Scene"
        case "Teaser": label = "Teaser"
        default: label = "Trailer"
        }
        return prepared?.isFallback == true ? label + " · alternate" : label
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            if !ownsPlayer || !playback.ready {
                HeroArt(url: reel.item.backdropURL ?? reel.item.posterURL, progressive: true)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            if ownsPlayer, let source = prepared {
                PlayerLayer(player: playback.player, fillVideo: fillVideo) { ready in
                    guard isCurrent else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        playback.frameReady(ready, id: reel.id, asset: source.asset)
                    }
                }
                // During preparation, keep the poster visible rather than a black player layer.
                .opacity(playback.ready ? 1 : 0.001)
                .contentShape(Rectangle())
                .onTapGesture { playback.toggle(id: reel.id) }
                .onLongPressGesture(minimumDuration: 0.4, maximumDistance: 12) {
                    playback.boost(true, id: reel.id)
                } onPressingChanged: { pressing in
                    if !pressing { playback.boost(false, id: reel.id) }
                }
                .accessibilityHidden(true)
            }

            if failed {
                VStack(spacing: 12) {
                    Label("This clip couldn't play", systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                    HStack {
                        Button("Try Again") { Task { await feed.retry(reel) } }
                        Button("Next Clip", action: next)
                    }
                    .buttonStyle(.glass)
                }
                .padding(22)
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if ownsPlayer && playback.userPaused {
                Button { playback.toggle(id: reel.id) } label: {
                    Image(systemName: "play.fill").font(.system(size: 44, weight: .semibold))
                        .padding(18)
                }.buttonStyle(.glass).buttonBorderShape(.circle)
                    .accessibilityLabel("Play clip")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isCurrent && (!ownsPlayer || !playback.ready || playback.waiting) {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            if ownsPlayer && playback.boosted {
                Label("2×", systemImage: "forward.fill")
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, insets.top + 52)
                    .allowsHitTesting(false)
            }

            LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0),
                                   .init(color: .clear, location: 0.22),
                                   .init(color: .clear, location: 0.43),
                                   .init(color: .black.opacity(0.85), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .bottom, spacing: 14) {
                    titleInfo
                    Spacer(minLength: 0)
                    actions
                }
                if ownsPlayer && playback.duration > 0 && !failed { progress }
                if isCurrent && index == 0 {
                    Label("Swipe up for the next clip", systemImage: "chevron.up")
                        .font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, insets.bottom + 12)
        }
        .clipped()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onChange(of: isCurrent, initial: true) { _, now in
            if now { start() } else { expanded = false; playback.deactivate(id: reel.id) }
        }
        .onChange(of: prepared?.preparedAt) { _, _ in if isCurrent { start() } }
        .onChange(of: scenePhase) { _, phase in if phase == .active, !ownsPlayer, isCurrent { start() } }
        .onChange(of: muted) { _, value in if ownsPlayer { playback.setMuted(value) } }
        .onDisappear { playback.deactivate(id: reel.id) }
    }

    private var titleInfo: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let logo = reel.logo {
                HeroImage(url: logo, contentMode: .fit) { _ in
                    Text(reel.item.title).font(.title2.bold())
                }
                .frame(maxWidth: 240, maxHeight: 75, alignment: .bottomLeading)
                .accessibilityLabel(reel.item.title)
            } else {
                Text(reel.item.title).font(.title2.bold()).lineLimit(2)
            }
            if model.hasRatingProvider || !(feed.ratings(for: reel) ?? []).isEmpty {
                Group {
                    if let ratings = feed.ratings(for: reel), !ratings.isEmpty {
                        RatingsRow(ratings: ratings).transition(.opacity)
                    } else { Color.clear }
                }
                .frame(height: 22, alignment: .leading)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: feed.ratings(for: reel)?.count)
            }
            HStack(spacing: 8) {
                Text(clipLabel.uppercased())
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.white.opacity(0.18), in: Capsule())
                Text([reel.item.year.map(String.init), reel.item.kind == .movie ? "Movie" : "TV show"]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.8))
            }
            if !feed.trailersOnly {
                let name = prepared?.resolvedName ?? reel.clipName
                if !name.isEmpty { Text(name).font(.subheadline.weight(.semibold)).lineLimit(1) }
            }
            if !reel.item.overview.isEmpty {
                // Compact by default. Spoiler-conscious users can deliberately reveal text.
                if !model.preferences.hideSpoilers || expanded {
                    Text(reel.item.overview).font(.subheadline).foregroundStyle(.white.opacity(0.84))
                        .lineLimit(expanded ? 7 : 2)
                        .frame(maxWidth: 560, alignment: .leading)
                }
                Button(expanded ? "Less" : (model.preferences.hideSpoilers ? "Show synopsis" : "More")) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expanded.toggle() }
                }
                .font(.caption.weight(.semibold)).buttonStyle(.plain)
                .foregroundStyle(.white)
            }
            NavigationLink(value: reel.item) {
                Label(reel.item.kind == .movie ? "View Movie" : "View Series", systemImage: "info.circle")
                    .frame(minHeight: 28)
            }.buttonStyle(.glassProminent)
                .padding(.top, 4)
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button { muted.toggle() } label: {
                Label(muted ? "Unmute" : "Mute", systemImage: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            Button { model.toggleWatchlist(reel.item) } label: {
                Label(model.isOnWatchlist(reel.item) ? "Remove from watchlist" : "Add to watchlist",
                      systemImage: model.isOnWatchlist(reel.item) ? "bookmark.fill" : "bookmark")
            }
            Button { model.toggleFavorite(reel.item) } label: {
                Label(model.isFavorite(reel.item) ? "Remove favorite" : "Favorite",
                      systemImage: model.isFavorite(reel.item) ? "heart.fill" : "heart")
            }
            Menu {
                Button {
                    feed.record(reel, interested: true, model: model)
                } label: {
                    Label(feed.feedback.preferred.contains { $0.isSameTitle(as: reel.item) } ? "More like this (saved)" : "More like this",
                          systemImage: feed.feedback.preferred.contains { $0.isSameTitle(as: reel.item) } ? "hand.thumbsup.fill" : "hand.thumbsup")
                }
                Button("Not interested", systemImage: "hand.thumbsdown") {
                    feed.record(reel, interested: false, model: model)
                    playback.pause()
                    next()
                }
                Button(fillVideo ? "Fit whole frame" : "Fill screen",
                       systemImage: fillVideo ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                    fillVideo.toggle()
                }
                Button("Next clip", systemImage: "chevron.down", action: next)
                TitleContextMenu(item: reel.item)
            } label: { Label("Clip options", systemImage: "ellipsis") }
            .accessibilityLabel("Clip options")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
    }

    private var progress: some View {
        HStack(spacing: 10) {
            Text(stamp(playback.elapsed)).font(.caption2.monospacedDigit())
            Slider(value: Binding(get: { min(playback.elapsed, playback.duration) },
                                  set: { playback.scrub(to: $0, id: reel.id) }),
                   in: 0...max(0.1, playback.duration), onEditingChanged: { playback.editScrub($0, id: reel.id) })
                .tint(.white).accessibilityLabel("Clip progress")
            Text(stamp(playback.duration)).font(.caption2.monospacedDigit())
        }.foregroundStyle(.white.opacity(0.88))
    }

    private func stamp(_ seconds: Double) -> String {
        let safe = seconds.isFinite ? max(0, min(seconds, 86_400)) : 0
        let integer = Int(safe)
        return String(format: "%d:%02d", integer / 60, integer % 60)
    }

    private func start() {
        guard isCurrent, scenePhase == .active, let prepared else { return }
        let currentReel = reel
        playback.activate(id: currentReel.id, asset: prepared.asset, muted: muted) { [weak feed = feed] in
            feed?.markFailed(currentReel)
        }
    }
}

/// A bare `AVPlayerLayer`: video only, no controls, filling the page.
private struct PlayerLayer {
    let player: AVPlayer
    let fillVideo: Bool
    let onFrameReady: @MainActor (Bool) -> Void

    final class Coordinator {
        var observation: NSKeyValueObservation?

        @MainActor func observe(_ layer: AVPlayerLayer, ready: @escaping @MainActor (Bool) -> Void) {
            observation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { layer, _ in
                let visible = layer.isReadyForDisplay
                Task { @MainActor in ready(visible) }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
}

#if os(iOS)
extension PlayerLayer: UIViewRepresentable {
    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.videoGravity = fillVideo ? .resizeAspectFill : .resizeAspect
        view.playerLayer.player = player
        context.coordinator.observe(view.playerLayer, ready: onFrameReady)
        return view
    }

    static func dismantleUIView(_ view: LayerView, coordinator: Coordinator) {
        coordinator.observation = nil
        view.playerLayer.player = nil
    }

    func updateUIView(_ view: LayerView, context: Context) {
        view.playerLayer.videoGravity = fillVideo ? .resizeAspectFill : .resizeAspect
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
            context.coordinator.observe(view.playerLayer, ready: onFrameReady)
        }
    }
}
#else
extension PlayerLayer: NSViewRepresentable {
    final class LayerView: NSView {
        let playerLayer = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = playerLayer
            playerLayer.videoGravity = .resizeAspect
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    }

    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.videoGravity = fillVideo ? .resizeAspectFill : .resizeAspect
        view.playerLayer.player = player
        context.coordinator.observe(view.playerLayer, ready: onFrameReady)
        return view
    }

    static func dismantleNSView(_ view: LayerView, coordinator: Coordinator) {
        coordinator.observation = nil
        view.playerLayer.player = nil
    }

    func updateNSView(_ view: LayerView, context: Context) {
        view.playerLayer.videoGravity = fillVideo ? .resizeAspectFill : .resizeAspect
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
            context.coordinator.observe(view.playerLayer, ready: onFrameReady)
        }
    }
}
#endif
