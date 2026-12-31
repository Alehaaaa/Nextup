import AVKit
import SwiftUI
import NextupKit

/// Vertical title discovery: swipe one page at a time while a single native player follows
/// only the settled page. Changing a filter creates a distinct feed without racing its old tasks.
struct ReelsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("nextup.clips.scope") private var storedScope = ClipFeedScope.forYou.rawValue
    @AppStorage("nextup.clips.trailersOnly") private var trailersOnly = false
    @AppStorage("nextup.clips.muted") private var muted = false
    @AppStorage("nextup.clips.fillVideo") private var fillVideo = true

    @State private var feed = ReelsFeed()
    @State private var current: String?
    @State private var visible: String?
    @State private var scrolling = false
    @State private var active = false
    @State private var refreshRevision = 0
    @State private var prepareRevision = 0
    @State private var pendingAdvanceFrom: String?
    @State private var activeKey: FeedKey?
    @State private var resetFeedback = false
    #if os(macOS)
    @State private var index = 0
    #endif

    private struct FeedKey: Hashable {
        let scope: ClipFeedScope
        let trailers: Bool
        let account: Int
        let refresh: Int
    }
    private struct PrepareKey: Hashable {
        let identity: ObjectIdentifier
        let active: Bool
        let current: String?
        let count: Int
        let revision: Int
    }
    private var scope: ClipFeedScope { ClipFeedScope(rawValue: storedScope) ?? .forYou }
    private var effectiveTrailers: Bool { trailersOnly || model.preferences.hideSpoilers }
    private var key: FeedKey {
        FeedKey(scope: scope, trailers: effectiveTrailers, account: model.accountsRevision, refresh: refreshRevision)
    }

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let page = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            #if os(macOS)
            SnapPager(axis: .vertical, index: $index, count: feed.reels.count,
                      isActive: model.nowPlaying == nil && model.preparingPlayback == nil,
                      content: [AnyHashable(feed.reels.map(\.id)), AnyHashable(current), AnyHashable(active),
                                AnyHashable(insets.top), AnyHashable(insets.bottom)]) { number in
                if feed.reels.indices.contains(number) {
                    pageView(feed.reels[number], insets: insets, index: number)
                        .id(feed.reels[number].id)
                }
            }
            .frame(width: page.width, height: page.height)
            .ignoresSafeArea()
            .task(id: index) {
                try? await Task.sleep(for: .milliseconds(260))
                if !Task.isCancelled, feed.reels.indices.contains(index) { current = feed.reels[index].id }
            }
            #else
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(feed.reels.enumerated()), id: \.element.id) { number, reel in
                        pageView(reel, insets: insets, index: number)
                            .frame(width: page.width, height: page.height)
                            .id(reel.id)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(0, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
            .scrollPosition(id: $visible)
            .onScrollPhaseChange { _, phase in
                scrolling = phase != .idle
                if !scrolling, let visible, current != visible { current = visible }
            }
            .onChange(of: visible) { _, now in
                if !scrolling, let now, current != now { current = now }
            }
            .scrollIndicators(.hidden)
            .ignoresSafeArea()
            #endif
        }
        .background(.black)
        .overlay {
            if feed.reels.isEmpty {
                VStack(spacing: 14) {
                    if let message = feed.message {
                        ContentUnavailableView("Clips", systemImage: "play.rectangle.on.rectangle", description: Text(message))
                        Button("Try Again") { refreshRevision += 1 }.buttonStyle(.glassProminent)
                    } else {
                        ProgressView(scope == .forYou ? "Finding clips for you…" : "Finding clips…")
                    }
                }
                .padding()
                .environment(\.colorScheme, .dark)
            }
        }
        .overlay(alignment: .top) {
            if let message = feed.message, !feed.reels.isEmpty, !feed.canLoadMore {
                HStack(spacing: 12) {
                    Text(message).font(.caption.weight(.medium)).lineLimit(2)
                    Button("More") { Task { await feed.loadMore(model: model, forceRetry: true) } }
                        .buttonStyle(.bordered)
                }
                .padding(12)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                .foregroundStyle(.white).environment(\.colorScheme, .dark)
                .padding(.horizontal, Theme.gutter).padding(.top, 55)
            }
        }
        .navigationTitle("Clips")
        .inlineTitle()
        .toolbar {
            ToolbarItem(placement: .principal) {
                Menu {
                    Picker("Clips feed", selection: $storedScope) {
                        ForEach(ClipFeedScope.allCases) { mode in Text(mode.title).tag(mode.rawValue) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(scope.title).font(.headline)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                    }
                }
                .accessibilityLabel("Clips feed: \(scope.title)")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Toggle("Trailers & teasers only", isOn: $trailersOnly)
                        .disabled(model.preferences.hideSpoilers)
                    if model.preferences.hideSpoilers {
                        Text("Enabled by Hide Spoilers. Trailers may still contain spoilers.")
                    }
                    Toggle("Fill screen", isOn: $fillVideo)
                    Toggle("Mute clips", isOn: $muted)
                    Button("Refresh feed", systemImage: "arrow.clockwise") { refreshRevision += 1 }
                    Button("Reset clip preferences", systemImage: "slider.horizontal.3") { resetFeedback = true }
                } label: { Label("Clips settings", systemImage: "ellipsis.circle") }
            }
        }
        .confirmationDialog("Reset your clip suggestions?", isPresented: $resetFeedback) {
            Button("Reset clip feedback", role: .destructive) {
                feed.resetFeedback(model: model)
                refreshRevision += 1
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This clears More like this and Not interested feedback on this device. Favorites, Taste Match and watch history are unchanged.") }
        .task(id: key) {
            let currentKey = key
            // Returning from title detail keeps the same scroll position and discovery queue.
            if activeKey == currentKey {
                if feed.reels.isEmpty, feed.canLoadMore { await feed.loadMore(model: model) }
                return
            }
            activeKey = currentKey
            let preference = model.defaults.load(ClipFeedback.self, key: ReelsFeed.feedbackKey) ?? ClipFeedback()
            let nextFeed = ReelsFeed(scope: currentKey.scope, trailersOnly: currentKey.trailers, feedback: preference)
            feed.stop()
            current = nil; visible = nil; pendingAdvanceFrom = nil
            #if os(macOS)
            index = 0
            #endif
            feed = nextFeed
            await nextFeed.loadMore(model: model)
        }
        .task(id: PrepareKey(identity: ObjectIdentifier(feed), active: active, current: current,
                             count: feed.reels.count, revision: prepareRevision)) {
            guard active else { return }
            if current == nil { selectFirstIfNeeded() }
            guard let reel = feed.reels.first(where: { $0.id == current }) else { return }
            let activeFeed = feed
            let model = model
            if let index = activeFeed.reels.firstIndex(where: { $0.id == reel.id }),
               index >= activeFeed.reels.count - 5 {
                Task { await activeFeed.loadMore(model: model) }
            }
            await activeFeed.prepare(around: reel) { await model.ratings(for: $0) }
        }
        .onChange(of: feed.reels.count) { _, _ in
            selectFirstIfNeeded()
            if let pendingAdvanceFrom, pendingAdvanceFrom == current { advance() }
        }
        .onChange(of: current) { _, value in
            if pendingAdvanceFrom != value { pendingAdvanceFrom = nil }
        }
        .onAppear { active = true; prepareRevision += 1 }
        .onDisappear { active = false; feed.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { feed.playback.pause(requestedID: current) }
        }
        .onChange(of: model.nowPlaying != nil || model.preparingPlayback != nil) { _, playing in
            if playing { feed.playback.pause(requestedID: current) }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable {
                feed.playback.pause(requestedID: current)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: raw) == .began {
                feed.playback.pause(requestedID: current)
            }
        }
        #endif
    }

    private func pageView(_ reel: Reel, insets: EdgeInsets, index: Int) -> some View {
        ReelPage(feed: feed, reel: reel,
                 isCurrent: active && current == reel.id && model.nowPlaying == nil && model.preparingPlayback == nil,
                 insets: insets, muted: $muted, fillVideo: $fillVideo, next: advance, index: index)
    }

    private func selectFirstIfNeeded() {
        guard current == nil, let first = feed.reels.first else { return }
        current = first.id
        visible = first.id
    }

    private func advance() {
        guard let current, let position = feed.reels.firstIndex(where: { $0.id == current }) else { return }
        if feed.reels.indices.contains(position + 1) {
            pendingAdvanceFrom = nil
            let next = feed.reels[position + 1].id
            #if os(macOS)
            index = position + 1
            #else
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) { visible = next }
            #endif
        } else if feed.canLoadMore {
            pendingAdvanceFrom = current
            let activeFeed = feed
            Task {
                await activeFeed.loadMore(model: model)
                guard activeFeed === feed else { return }
                if !activeFeed.isLoading && !activeFeed.canLoadMore { pendingAdvanceFrom = nil }
            }
        }
    }
}
