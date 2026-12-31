import SwiftUI
import NextupKit
#if os(iOS)
import AVFoundation
#endif

/// The player: mpv's picture with system controls on Liquid Glass. Close, AirPlay, Picture in Picture
/// and options at the top; skip back, play/pause and skip forward in the centre; the title's details
/// (left) and scrubber at the bottom. Skip Intro, Up Next and registered overlays (such as X-Ray) float above.
struct MPVPlayerScreen: View {
    let session: MPVSession
    let onClose: () -> Void
    @State private var scrubbing: Double?
    @State private var size: CGSize = .zero
    @State private var detailsFrame: CGRect = .zero
    @State private var detailTab: PlayerDetailTab = .info
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Until the picture first moves, the title's art and a spinner cover the screen.
    @State private var started = false
    @State private var closing = false
    #if os(iOS)
    @State private var landscapeTimelineFrame: CGRect = .zero
    @State private var landscapeScrubbing = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// iPhone, either way round: a smaller logo and a two-line description.
    private var compact: Bool { horizontalSizeClass == .compact || verticalSizeClass == .compact }
    private var landscapePhone: Bool { verticalSizeClass == .compact }
    private var landscapeChrome: Bool { size.width > size.height && size.height > 0 }

    private var subtitlePositionLimit: Double? {
        guard landscapeChrome, session.controlsVisible, !onTV else { return nil }
        return PlayerChromeLayout.subtitlePositionLimit(timelineTop: Double(landscapeTimelineFrame.minY),
                                                        playerHeight: Double(size.height))
    }

    private var lowerOverlayClearance: CGFloat {
        guard landscapeChrome, landscapeTimelineFrame.height > 0 else { return 72 }
        return max(72, size.height - landscapeTimelineFrame.minY + 8)
    }
    #else
    private let compact = false
    private let landscapePhone = false
    private let lowerOverlayClearance: CGFloat = 72
    #endif

    private var player: MPVPlayer { session.player }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            video
                .ignoresSafeArea()
                .allowsHitTesting(false)
            PlayerGestures(session: session)
                .ignoresSafeArea()
            if player.isBuffering && player.failure == nil && !onTV && started {
                ProgressView().controlSize(.large).tint(.white)
            }
            if !started && player.failure == nil && !onTV {
                PlaybackLoadingView(item: session.request.item, logoURL: session.info.logoURL,
                                    subtitle: session.info.episodeLine, message: "Opening the stream…", onCancel: closePlayer)
                    .transition(.opacity)
            }
            if let failure = player.failure {
                ContentUnavailableView {
                    Label("Can't Play", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Close", action: closePlayer).buttonStyle(.glass)
                }
            }
            // X-Ray and friends are for the film itself, not its trailer.
            if !session.request.isClip {
                ForEach(PlayerOverlays.registered, id: \.id) { overlay in
                    overlay.view(context)
                }
            }
            Group {
                controls
                transport.ignoresSafeArea()
            }
            .opacity(session.controlsVisible ? 1 : 0)
            .allowsHitTesting(session.controlsVisible)
            .animation(.easeInOut(duration: 0.25), value: session.controlsVisible)
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: pausedPanelShowing)
            SkipAndUpNext(session: session)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.bottom, session.controlsVisible ? lowerOverlayClearance : 0)
                .animation(.smooth, value: session.controlsVisible)
        }
        .coordinateSpace(.named(PlayerOverlaySpace.player))
        .overlay(alignment: .top) {
            if let flash = session.flash { PlayerFlash(flash: flash).padding(.top, 72).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: session.flash == nil)
        .overlay(alignment: .top) {
            topControls
                .opacity(session.controlsVisible ? 1 : 0)
                .allowsHitTesting(session.controlsVisible)
                .animation(.easeInOut(duration: 0.25), value: session.controlsVisible)
        }
        .preferredColorScheme(.dark)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
        .onChange(of: player.isLoaded && !player.isBuffering, initial: true) { _, playing in
            if playing { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) { started = true } }
        }
        .onChange(of: session.request.playbackKey) {
            started = false
            detailTab = .info
            #if os(iOS)
            finishLandscapeScrub(commit: false)
            #endif
        }
        .onChange(of: session.isPaused) { _, paused in
            if !paused { detailTab = .info }
        }
        .onChange(of: player.failure) { _, failure in
            // Don't come back to a source that can't be played.
            let request = session.request
            if failure != nil { session.appModel.forgetSource(of: request.item, season: request.season, episode: request.episode) }
        }
        #if os(iOS)
        .statusBarHidden(!session.controlsVisible)
        .persistentSystemOverlays(.hidden)
        .onChange(of: subtitlePositionLimit, initial: true) { _, limit in
            session.setSubtitlePositionLimit(limit)
        }
        .onAppear { session.setSubtitlePositionLimit(subtitlePositionLimit) }
        .onChange(of: landscapeChrome) { _, wide in
            if !wide {
                finishLandscapeScrub(commit: true)
                landscapeTimelineFrame = .zero
            } else {
                // Rotation can end a portrait drag without delivering its editing callback.
                scrubbing = nil
            }
        }
        .onDisappear {
            finishLandscapeScrub(commit: false)
            session.setSubtitlePositionLimit(nil)
        }
        #else
        .onContinuousHover { phase in
            if case .active = phase { session.showControls() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            session.beginMenuTracking()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            session.endMenuTracking()
        }
        // A still mouse disappears with the controls, as in QuickTime and TV; moving it brings both back.
        .onChange(of: session.controlsVisible) { _, visible in
            if !visible { NSCursor.setHiddenUntilMouseMoves(true) }
        }
        .onDisappear { NSCursor.setHiddenUntilMouseMoves(false) }
        .background { PlayerKeys(session: session, onClose: onClose) }
        .focusedSceneValue(\.playerSession, session)
        #endif
    }

    private var context: PlayerOverlayContext {
        PlayerOverlayContext(request: session.request, position: session.position, duration: session.duration,
                             detailsFrame: detailsFrame, detailTab: $detailTab, showsPausedPanel: pausedPanelShowing,
                             isCompact: compact, isPaused: session.isPaused, controlsVisible: session.controlsVisible,
                             subtitleCue: player.subtitleCue,
                             play: { _ = session.play() }, pause: { session.pause() }, seek: { session.seek(to: $0) },
                             playEpisode: { episode in Task { await session.play(episode: episode) } })
    }

    /// Info uses the playing layout; only a different, available tab hides the normal details.
    private var pausedPanelShowing: Bool {
        !closing && (started || onTV) && player.failure == nil && session.controlsVisible && session.isPaused
            && !session.request.isClip && !PlayerOverlays.registered.isEmpty
    }

    private func closePlayer() {
        guard !closing else { return }
        closing = true
        onClose()
    }

    private var onTV: Bool {
        #if os(iOS)
        session.airPlay.isActive
        #else
        false
        #endif
    }

    @ViewBuilder
    private var video: some View {
        #if os(iOS)
        if session.airPlay.isActive {
            ContentUnavailableView("Playing on \(session.airPlay.routeName ?? "TV")", systemImage: "airplay.video",
                                   description: Text(session.request.displayTitle))
        } else {
            MPVVideoView(player: player)
        }
        #else
        MPVVideoView(player: player)
        #endif
    }

    private func transportButton(_ title: String, _ symbol: String, size: CGFloat, glyph: CGFloat,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) { PlayerGlyph(symbol: symbol, size: size, glyph: glyph) }
            .accessibilityLabel(title)
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
    }

    /// Back, play/pause and forward, centred on the whole screen whatever the bars above and below hold.
    private var transport: some View {
        GlassEffectContainer(spacing: compact ? 28 : 40) {
            HStack(spacing: compact ? 28 : 40) {
                transportButton("Back 10 Seconds", "gobackward.10", size: compact ? 60 : 68, glyph: compact ? 26 : 30) {
                    session.skip(-10)
                }
                transportButton(session.isPaused ? "Play" : "Pause", session.isPaused ? "play.fill" : "pause.fill",
                                size: compact ? 88 : 100, glyph: compact ? 42 : 48) {
                    session.togglePause()
                }
                .keyboardShortcut(.space, modifiers: [])
                transportButton("Forward 10 Seconds", "goforward.10", size: compact ? 60 : 68, glyph: compact ? 26 : 30) {
                    session.skip(10)
                }
            }
        }
    }

    private var topControls: some View {
        HStack(spacing: 12) {
            transportButton("Close", "xmark", size: PlayerGlyph.barSize, glyph: PlayerGlyph.barGlyph, action: closePlayer)
                .keyboardShortcut(.cancelAction)
            #if os(iOS)
            if landscapeChrome {
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.info.title).font(.headline).lineLimit(1)
                    if let episode = session.info.episodeLine {
                        Text(episode).font(.subheadline).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                    }
                }
                .shadow(color: .black.opacity(0.75), radius: 5)
                .accessibilityElement(children: .combine)
            }
            #endif
            Spacer()
            #if os(iOS)
            AirPlayButton()
                .frame(width: PlayerGlyph.barSize, height: PlayerGlyph.barSize)
                .glassEffect(.regular.interactive(), in: .circle)
            if session.pictureInPicture.isPossible {
                transportButton("Picture in Picture", "pip.enter", size: PlayerGlyph.barSize, glyph: PlayerGlyph.barGlyph) {
                    session.pictureInPicture.start()
                }
            }
            if !landscapeChrome { MPVOptionsMenu(session: session) }
            #else
            MPVOptionsMenu(session: session)
            #endif
        }
        .padding(.horizontal)
        #if os(macOS)
        // Leave room for the fullscreen window controls and menu-bar reveal area.
        .padding(.top, 28)
        #else
        .padding(.top, 8)
        #endif

        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var controls: some View {
        #if os(iOS)
        if landscapeChrome {
            landscapeControls
        } else {
            standardControls
        }
        #else
        standardControls
        #endif
    }

    private var standardControls: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(alignment: .leading, spacing: 8) {
                let showsDetails = !pausedPanelShowing || detailTab == .info
                PlayerInfoBlock(info: session.info, compact: compact, short: landscapePhone)
                    .heroScaled(compact ? 1 : HeroScale.factor(for: size))
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(PlayerOverlaySpace.player)) }) {
                        detailsFrame = $0
                    }
                    .opacity(showsDetails ? 1 : 0)
                    .accessibilityHidden(!showsDetails)
                MPVOptionsMenu(session: session, timeline: true)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                HStack(spacing: 12) {
                    Text(MPVOptionsMenu.clock(scrubbing ?? session.position)).monospacedDigit()
                    Slider(value: Binding(get: { scrubbing ?? session.position },
                                          set: { scrubbing = $0; session.showControls() }),
                           in: 0...max(session.duration, 1), onEditingChanged: { editing in
                        if !editing, let target = scrubbing {
                            session.seek(to: target)
                            scrubbing = nil
                        }
                    })
                    Text("-" + MPVOptionsMenu.clock(max(0, session.duration - (scrubbing ?? session.position)))).monospacedDigit()
                }
                .font(.caption)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .foregroundStyle(.white)
    }
    #if os(iOS)
    /// In landscape the picture stays clean while controls are hidden. The familiar centre
    /// transport remains, with a light timeline and independently tappable glass actions below it.
    private var landscapeControls: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 4) {
                // Keep the existing paused Info/InSight/Up Next anchor, but do not cover the
                // subtitles with a large title block while the video is playing.
                if session.isPaused && !session.request.isClip {
                    let showsDetails = !pausedPanelShowing || detailTab == .info
                    PlayerInfoBlock(info: session.info, compact: compact, short: landscapePhone)
                        .heroScaled(compact ? 1 : HeroScale.factor(for: size))
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(PlayerOverlaySpace.player)) }) {
                            detailsFrame = $0
                        }
                        .opacity(showsDetails ? 1 : 0)
                        .accessibilityHidden(!showsDetails)
                }

                VStack(spacing: 3) {
                    landscapeScrubber
                    MPVOptionsMenu(session: session, landscapePills: true)
                }
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(PlayerOverlaySpace.player)) }) {
                    landscapeTimelineFrame = $0
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .background(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
                    .padding(.top, -24)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.white)
    }

    private var landscapeScrubber: some View {
        let duration = session.duration.isFinite ? max(0, session.duration) : 0
        let position = scrubbing ?? session.position
        let now = position.isFinite ? min(max(position, 0), duration) : 0
        return HStack(spacing: 12) {
            Text(MPVOptionsMenu.clock(now))
                .monospacedDigit()
                .accessibilityHidden(true)
            Slider(value: Binding(get: { now }, set: { value in
                session.showControls()
                if landscapeScrubbing {
                    scrubbing = value
                } else {
                    // VoiceOver's increment/decrement may change a Slider without a touch drag.
                    session.seek(to: value)
                }
            }), in: 0...max(duration, 1), onEditingChanged: { editing in
                if editing {
                    if !landscapeScrubbing {
                        landscapeScrubbing = true
                        scrubbing = now
                        session.beginMenuTracking()
                    }
                } else {
                    finishLandscapeScrub(commit: true)
                }
            })
            .tint(.white)
            .controlSize(.small)
            .frame(minHeight: 44)
            .disabled(duration <= 0)
            .accessibilityLabel("Playback position")
            .accessibilityValue(Text("\(MPVOptionsMenu.clock(now)) elapsed, \(MPVOptionsMenu.clock(max(0, duration - now))) remaining"))
            Text("-" + MPVOptionsMenu.clock(max(0, duration - now)))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.88))
                .accessibilityHidden(true)
        }
        .font(.subheadline.weight(.medium))
    }

    private func finishLandscapeScrub(commit: Bool) {
        guard landscapeScrubbing else { return }
        if commit, let target = scrubbing { session.seek(to: target) }
        scrubbing = nil
        landscapeScrubbing = false
        session.endMenuTracking()
    }
    #endif

}

/// What a key just did: "Muted", the volume level, the subtitles chosen…
private struct PlayerFlash: View {
    let flash: MPVSession.Flash

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: flash.symbol).frame(minWidth: 24)
            if let text = flash.text { Text(text).lineLimit(1) }
            if let level = flash.level {
                ProgressView(value: level).frame(width: 140)
                Text(level, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
        }
        .font(.headline)
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
    }
}

/// One symbol in a round player control. Every control in a row shares a size, so the glass circles
/// line up: 48 points in the top bar, larger for the transport in the middle.
struct PlayerGlyph: View {
    static let barSize: CGFloat = 48
    static let barGlyph: CGFloat = 19

    let symbol: String
    var size: CGFloat = barSize
    var glyph: CGFloat = barGlyph

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: glyph, weight: .semibold))
            .quickIconSwap()
            .frame(width: size, height: size)
            .contentShape(.circle)
    }
}
