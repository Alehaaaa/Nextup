import Foundation
import MediaPlayer
import SwiftUI

/// Publishes what is playing to the system: Control Center, the Now Playing widget and the lock screen
/// show it, and media keys, headphones and AirPods control it.
@MainActor
final class NowPlaying {
    private struct State: Equatable {
        var key: String
        var title: String
        var subtitle: String?
        var season: Int?
        var duration: Double
        var rate: Double
        var paused: Bool
        var artwork: URL?
        var hasNext: Bool
        var loaded: Bool
    }

    /// The player that owns the system's controls, so one closing late doesn't clear its successor's.
    private static weak var current: NowPlaying?

    private weak var session: MPVSession?
    private var targets: [(MPRemoteCommand, Any)] = []
    private var scanTask: Task<Void, Never>?
    private var published: State?
    private var publishedPosition = 0.0
    private var publishedAt = Date.distantPast
    private var artworkURL: URL?
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?

    init(session: MPVSession) {
        self.session = session
        Self.current = self
        register()
    }

    // MARK: Commands

    /// Everything that applies to a film or an episode gets a handler; what doesn't apply right now is
    /// switched off in `publish`, so the system offers only what works.
    private func register() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.preferredIntervals = [10]
        center.changePlaybackRateCommand.supportedPlaybackRates = [0.5, 0.75, 1, 1.25, 1.5, 2]
        on(center.playCommand) { session, _ in session.play() ? .success : .commandFailed }
        on(center.pauseCommand) { session, _ in session.pause(); return .success }
        on(center.togglePlayPauseCommand) { session, _ in
            if session.isPaused {
                guard session.play() else { return .commandFailed }
            } else { session.pause() }
            session.showControls()
            return .success
        }
        on(center.stopCommand) { session, _ in session.pause(); return .success }
        on(center.skipBackwardCommand) { session, value in Self.skip(session, -(value ?? 10)) }
        on(center.skipForwardCommand) { session, value in Self.skip(session, value ?? 10) }
        on(center.changePlaybackPositionCommand) { session, position in
            guard let position, session.duration > 0 else { return .commandFailed }
            session.seek(to: position)
            session.showControls()
            return .success
        }
        on(center.changePlaybackRateCommand) { session, rate in
            guard let rate, rate > 0 else { return .commandFailed }
            session.player.setSpeed(rate)
            return .success
        }
        // Held down: scan until let go.
        on(center.seekForwardCommand) { [weak self] session, value in self?.scan(session, 10, began: value == 1) ?? .commandFailed }
        on(center.seekBackwardCommand) { [weak self] session, value in self?.scan(session, -10, began: value == 1) ?? .commandFailed }
        on(center.nextTrackCommand) { session, _ in
            if session.nextEpisode != nil {
                Task { await session.skipToNext() }
                return .success
            }
            #if os(macOS)
            // A film has no next: the Mac's ⏭ key sends only this command, so it skips ahead instead.
            return Self.skip(session, 10)
            #else
            return .noSuchContent
            #endif
        }
        #if os(macOS)
        on(center.previousTrackCommand) { session, _ in Self.skip(session, -10) }
        #endif
    }

    private static func skip(_ session: MPVSession, _ seconds: Double) -> MPRemoteCommandHandlerStatus {
        guard session.player.isLoaded, session.duration > 0 else { return .noActionableNowPlayingItem }
        // Stops short of the end, so a key press never finishes what is playing.
        let target = session.position + seconds
        session.seek(to: seconds > 0 ? max(session.position, min(target, session.duration - 3)) : target)
        session.showControls()
        return .success
    }

    private func scan(_ session: MPVSession, _ step: Double, began: Bool) -> MPRemoteCommandHandlerStatus {
        scanTask?.cancel()
        scanTask = nil
        guard began else { return .success }
        scanTask = Task { [weak session] in
            while !Task.isCancelled, let session, Self.skip(session, step) == .success {
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        return .success
    }

    private typealias Action = @MainActor @Sendable (MPVSession, Double?) -> MPRemoteCommandHandlerStatus

    private func on(_ command: MPRemoteCommand, _ action: @escaping Action) {
        command.isEnabled = true
        let target = command.addTarget { @Sendable [weak self] event in
            let value: Double?
            switch event {
            case let event as MPChangePlaybackPositionCommandEvent: value = event.positionTime
            case let event as MPChangePlaybackRateCommandEvent: value = Double(event.playbackRate)
            case let event as MPSkipIntervalCommandEvent: value = event.interval
            case let event as MPSeekCommandEvent: value = event.type == .beginSeeking ? 1 : 0
            default: value = nil
            }
            // The system calls on the main thread and wants the real outcome back; should it ever call
            // from another, the command still runs.
            guard Thread.isMainThread else {
                Task { @MainActor in _ = self?.perform(action, value) }
                return .success
            }
            return MainActor.assumeIsolated { self?.perform(action, value) ?? .noActionableNowPlayingItem }
        }
        targets.append((command, target))
    }

    private func perform(_ action: Action, _ value: Double?) -> MPRemoteCommandHandlerStatus {
        guard Self.current === self, let session, session.player.failure == nil else { return .noActionableNowPlayingItem }
        let status = action(session, value)
        update()
        return status
    }

    // MARK: Info

    /// Called on every tick, and at once on play, pause and seek; publishes only what changed, as the system moves the time on by itself.
    func update() {
        guard Self.current === self, let session else { return }
        let request = session.request
        let stopped = session.isPaused || session.player.isBuffering
        let state = State(key: request.playbackKey, title: session.info.title, subtitle: session.info.episodeLine, season: request.season,
                          duration: session.duration, rate: stopped ? 0 : session.player.speed, paused: session.isPaused,
                          artwork: request.item.posterURL ?? request.item.backdropURL, hasNext: session.nextEpisode != nil,
                          loaded: session.player.isLoaded)
        let position = session.position
        let expected = publishedPosition + Date().timeIntervalSince(publishedAt) * (published?.rate ?? 0)
        guard state != published || abs(position - expected) > 1.5 else { return }
        published = state
        publish(state, position: position)
        loadArtwork(state.artwork)
    }

    private func publish(_ state: State, position: Double) {
        publishedPosition = position
        publishedAt = Date()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: state.subtitle ?? state.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: state.rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        // Without a length it is a live channel: the system then shows "Live" in place of the timeline.
        if state.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = state.duration
        } else if state.loaded {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
        }
        // An episode shows its own name, with the show's and season underneath.
        if state.subtitle != nil { info[MPMediaItemPropertyArtist] = state.title }
        if let season = state.season { info[MPMediaItemPropertyAlbumTitle] = season == 0 ? "Specials" : "Season \(season)" }
        if let artwork, artworkURL == state.artwork { info[MPMediaItemPropertyArtwork] = artwork }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        #if os(macOS)
        // The Mac has no audio session to tell from, so this has to be set on every play and pause.
        center.playbackState = state.paused ? .paused : .playing
        #endif
        let commands = MPRemoteCommandCenter.shared()
        let seekable = state.duration > 0
        for command in [commands.skipForwardCommand, commands.skipBackwardCommand, commands.seekForwardCommand,
                        commands.seekBackwardCommand, commands.changePlaybackPositionCommand] as [MPRemoteCommand] {
            Self.enable(command, seekable)
        }
        #if os(macOS)
        Self.enable(commands.nextTrackCommand, state.hasNext || seekable)
        Self.enable(commands.previousTrackCommand, seekable)
        #else
        Self.enable(commands.nextTrackCommand, state.hasNext)
        #endif
    }

    /// Every write is announced to the whole system, so only real changes are written.
    private static func enable(_ command: MPRemoteCommand, _ on: Bool) {
        if command.isEnabled != on { command.isEnabled = on }
    }

    private func loadArtwork(_ url: URL?) {
        guard url != artworkURL else { return }
        artworkURL = url
        artwork = nil
        artworkTask?.cancel()
        guard let url else { return }
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled,
                  let self, self.artworkURL == url, let made = Self.makeArtwork(data) else { return }
            self.artwork = made
            if let session = self.session, let state = self.published, Self.current === self {
                self.publish(state, position: session.position)
            }
        }
    }

    /// Outside the main actor: the system asks for the picture on a thread of its own.
    nonisolated private static func makeArtwork(_ data: Data) -> MPMediaItemArtwork? {
        #if os(macOS)
        guard let size = NSImage(data: data)?.size else { return nil }
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in NSImage(data: data) ?? NSImage() }
        #else
        guard let size = UIImage(data: data)?.size else { return nil }
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in UIImage(data: data) ?? UIImage() }
        #endif
    }

    func stop() {
        artworkTask?.cancel()
        scanTask?.cancel()
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        guard Self.current === self else { return }
        Self.current = nil
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        #if os(macOS)
        center.playbackState = .stopped
        #endif
    }
}
