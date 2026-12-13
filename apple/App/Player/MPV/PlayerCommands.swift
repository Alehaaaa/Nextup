#if os(macOS)
import AppKit
import SwiftUI

/// What the keyboard and the Playback menu can do in the player.
enum PlayerCommand: String, CaseIterable, Identifiable {
    case playPause, back, forward, backLong, forwardLong, previousFrame, nextFrame
    case skipIntro, nextEpisode
    case mute, volumeUp, volumeDown, nextAudio
    case nextSubtitles
    case slower, faster, fill, fullScreen, info, close

    var id: String { rawValue }

    /// The Playback menu, in groups.
    static let menu: [[PlayerCommand]] = [
        [.playPause, .back, .forward, .backLong, .forwardLong, .previousFrame, .nextFrame],
        [.skipIntro, .nextEpisode],
        [.mute, .volumeUp, .volumeDown],
        [.nextAudio, .nextSubtitles, .slower, .faster],
        [.fullScreen, .fill, .info, .close],
    ]

    var title: String {
        switch self {
        case .playPause: return "Play/Pause"
        case .back: return "Back 10 Seconds"
        case .forward: return "Forward 10 Seconds"
        case .backLong: return "Back 30 Seconds"
        case .forwardLong: return "Forward 30 Seconds"
        case .previousFrame: return "Previous Frame"
        case .nextFrame: return "Next Frame"
        case .skipIntro: return "Skip Intro"
        case .nextEpisode: return "Next Episode"
        case .mute: return "Mute"
        case .volumeUp: return "Volume Up"
        case .volumeDown: return "Volume Down"
        case .nextAudio: return "Next Audio Track"
        case .nextSubtitles: return "Next Subtitles"
        case .slower: return "Slower"
        case .faster: return "Faster"
        case .fill: return "Zoom to Fill"
        case .fullScreen: return "Full Screen"
        case .info: return "Show or Hide Info"
        case .close: return "Close Player"
        }
    }

    /// The key shown beside it in the menu. Several have a second key too (see `init(event:)`).
    var shortcut: KeyboardShortcut {
        switch self {
        case .playPause: return .init(.space, modifiers: [])
        case .back: return .init(.leftArrow, modifiers: [])
        case .forward: return .init(.rightArrow, modifiers: [])
        case .backLong: return .init(.leftArrow, modifiers: .shift)
        case .forwardLong: return .init(.rightArrow, modifiers: .shift)
        case .previousFrame: return .init(",", modifiers: [])
        case .nextFrame: return .init(".", modifiers: [])
        case .skipIntro: return .init("s", modifiers: [])
        case .nextEpisode: return .init("n", modifiers: [])
        case .mute: return .init("m", modifiers: [])
        case .volumeUp: return .init(.upArrow, modifiers: [])
        case .volumeDown: return .init(.downArrow, modifiers: [])
        case .nextAudio: return .init("a", modifiers: [])
        case .nextSubtitles: return .init("c", modifiers: [])
        case .slower: return .init("-", modifiers: [])
        case .faster: return .init("+", modifiers: [])
        case .fill: return .init("z", modifiers: [])
        case .fullScreen: return .init("f", modifiers: [])
        case .info: return .init("i", modifiers: [])
        case .close: return .init(.escape, modifiers: [])
        }
    }

    /// Holding the key down keeps going; the rest act once per press.
    var repeats: Bool {
        switch self {
        case .back, .forward, .backLong, .forwardLong, .previousFrame, .nextFrame, .volumeUp, .volumeDown: return true
        default: return false
        }
    }

    init?(event: NSEvent) {
        let shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 49: self = .playPause
        case 53: self = .close
        case 123: self = shift ? .backLong : .back
        case 124: self = shift ? .forwardLong : .forward
        case 125: self = .volumeDown
        case 126: self = .volumeUp
        default:
            // By character rather than key position, so it follows the keyboard's layout.
            switch event.characters?.lowercased() {
            case "k": self = .playPause
            case "j": self = .back
            case "l": self = .forward
            case ",": self = .previousFrame
            case ".": self = .nextFrame
            case "s": self = .skipIntro
            case "n": self = .nextEpisode
            case "m": self = .mute
            case "a": self = .nextAudio
            case "c": self = .nextSubtitles
            case "-", "<": self = .slower
            case "+", "=", ">": self = .faster
            case "z": self = .fill
            case "f": self = .fullScreen
            case "i": self = .info
            default: return nil
            }
        }
    }
}

extension MPVSession {
    func run(_ command: PlayerCommand) {
        switch command {
        case .close:
            if window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) } else { onClose?() }
            return
        case .fullScreen: window?.toggleFullScreen(nil); return
        case .info: toggleControls(); return
        default: break
        }
        // The rest need something playing.
        guard player.isLoaded, player.failure == nil else { return }
        switch command {
        case .playPause: togglePause()
        case .back: jump(-10)
        case .forward: jump(10)
        case .backLong: jump(-30)
        case .forwardLong: jump(30)
        case .previousFrame: player.stepFrame(forward: false)
        case .nextFrame: player.stepFrame(forward: true)
        case .skipIntro: skipIntro()
        case .nextEpisode:
            if nextEpisode == nil { flash("forward.end.fill", "No Next Episode") } else { Task { await skipToNext() } }
        case .mute:
            player.setMuted(!player.isMuted)
            flashVolume()
        case .volumeUp, .volumeDown:
            player.setMuted(false)
            player.setVolume(player.volume + (command == .volumeUp ? 5 : -5))
            flashVolume()
        case .nextAudio:
            let tracks = player.tracks.filter { $0.kind == .audio }
            guard tracks.count > 1 else { flash("waveform", tracks.first?.title ?? "No Other Audio"); return }
            let index = tracks.firstIndex(where: \.selected).map { ($0 + 1) % tracks.count } ?? 0
            player.select(tracks[index], kind: .audio)
            flash("waveform", tracks[index].title)
        case .nextSubtitles:
            let tracks = player.tracks.filter { $0.kind == .sub }
            guard !tracks.isEmpty else { flash("captions.bubble", "No Subtitles in This File"); return }
            // Each track in turn, then off.
            let index = tracks.firstIndex(where: \.selected).map { $0 + 1 } ?? 0
            let track = index < tracks.count ? tracks[index] : nil
            player.select(track, kind: .sub)
            flash(track == nil ? "captions.bubble" : "captions.bubble.fill", track?.title ?? "Subtitles Off")
        case .slower, .faster:
            let speeds = [0.5, 0.75, 1, 1.25, 1.5, 2]
            let now = player.speed
            let speed = command == .faster ? speeds.first { $0 > now } ?? 2 : speeds.last { $0 < now } ?? 0.5
            player.setSpeed(speed)
            flash("gauge.with.dots.needle.67percent", speed == 1 ? "Normal Speed" : String(format: "%g×", speed))
        case .fill:
            player.fillsScreen.toggle()
            flash(player.fillsScreen ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
                  player.fillsScreen ? "Zoom to Fill" : "Fit to Screen")
        case .fullScreen, .info, .close: break
        }
    }

    /// 0–9: to that tenth of the film.
    func jump(toTenth tenth: Int) {
        guard player.isLoaded, duration > 0 else { return }
        seek(to: duration * Double(tenth) / 10)
        showControls()
    }

    /// Stops just short of the end, so holding the key never finishes the film or episode.
    private func jump(_ seconds: Double) {
        guard duration > 0 else { return }
        seek(to: seconds > 0 ? max(position, min(position + seconds, duration - 3)) : position + seconds)
        showControls()
    }

    private func flashVolume() {
        let level = player.isMuted ? 0 : player.volume / 100
        flash(level == 0 ? "speaker.slash.fill" : level < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill",
              player.isMuted ? "Muted" : nil, level: player.isMuted ? nil : level)
    }
}

/// Catches keys pressed in the player's window, whatever has the focus there. Other windows (Settings,
/// Subtitle Style), open menus and combinations with ⌘, ⌃ or ⌥ are left alone.
struct PlayerKeys: NSViewRepresentable {
    let session: MPVSession
    let onClose: () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.session = session
        session.onClose = onClose
        session.window = view.window
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

    final class KeyView: NSView {
        weak var session: MPVSession?
        private var monitor: Any?
        private var normalPresentation: NSApplication.PresentationOptions?
        private var fullscreenDelegate: FullscreenDelegate?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            session?.window = window
            let delegate = FullscreenDelegate(forwardingTo: window.delegate)
            delegate.window = window
            fullscreenDelegate = delegate
            window.delegate = delegate
            let center = NotificationCenter.default
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didBecomeKeyNotification,
                         NSWindow.didResignKeyNotification] {
                center.addObserver(self, selector: #selector(presentationDidChange(_:)), name: name, object: window)
            }
            center.addObserver(self, selector: #selector(presentationWillExitFullScreen(_:)),
                               name: NSWindow.willExitFullScreenNotification, object: window)
            updatePresentation()
            // A search field behind the player must not keep the keyboard.
            window.makeFirstResponder(nil)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) == true } ? nil : event
            }
        }

        @objc private func presentationDidChange(_ notification: Notification) {
            updatePresentation()
        }

        @objc private func presentationWillExitFullScreen(_ notification: Notification) {
            restorePresentation()
        }

        private func updatePresentation() {
            guard let window, window.isKeyWindow, window.styleMask.contains(.fullScreen) else {
                restorePresentation()
                return
            }
            let options = NSApp.presentationOptions
            if normalPresentation == nil { normalPresentation = fullscreenDelegate?.originalOptions ?? options }
            // Auto-hide still reveals the system bar at the screen edge. While this fullscreen
            // player has focus, hide it completely using AppKit's presentation mode.
            let fullscreen = FullscreenDelegate.playerOptions(options)
            if options != fullscreen { NSApp.presentationOptions = fullscreen }
        }

        private func restorePresentation() {
            guard let normalPresentation else { return }
            self.normalPresentation = nil
            NSApp.presentationOptions = normalPresentation
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            restorePresentation()
            if let fullscreenDelegate, let window = fullscreenDelegate.window,
               window.delegate === fullscreenDelegate {
                window.delegate = fullscreenDelegate.original
            }
            fullscreenDelegate = nil
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let session, let window, event.window === window, window.attachedSheet == nil,
                  event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
            if let command = PlayerCommand(event: event) {
                if !event.isARepeat || command.repeats { session.run(command) }
                return true
            }
            if let digit = event.characters.flatMap(Int.init), (0...9).contains(digit) {
                if !event.isARepeat { session.jump(toTenth: digit) }
                return true
            }
            return false
        }
    }
}

/// Supplies the presentation options as AppKit enters the native fullscreen Space.
private final class FullscreenDelegate: NSObject, NSWindowDelegate {
    weak var window: NSWindow?
    weak var original: (any NSWindowDelegate)?

    private(set) var originalOptions: NSApplication.PresentationOptions?

    init(forwardingTo original: (any NSWindowDelegate)?) {
        self.original = original
    }

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        let options = original?.window?(window, willUseFullScreenPresentationOptions: proposedOptions) ?? proposedOptions
        originalOptions = options
        return Self.playerOptions(options)
    }

    static func playerOptions(_ options: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        options.subtracting([.autoHideMenuBar, .autoHideDock, .autoHideToolbar])
            .union([.fullScreen, .hideMenuBar, .hideDock])
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }
}

struct PlayerSessionKey: FocusedValueKey {
    typealias Value = MPVSession
}

extension FocusedValues {
    /// The player in the front window, for the Playback menu.
    var playerSession: MPVSession? {
        get { self[PlayerSessionKey.self] }
        set { self[PlayerSessionKey.self] = newValue }
    }
}

/// The Playback menu. Its items exist only while the player's window is in front: single-letter
/// shortcuts would otherwise take letters typed in search and settings fields.
struct PlaybackCommands: Commands {
    @FocusedValue(\.playerSession) private var session

    var body: some Commands {
        CommandMenu("Playback") {
            if let session {
                ForEach(Array(PlayerCommand.menu.enumerated()), id: \.offset) { _, group in
                    Section {
                        ForEach(group) { command in
                            Button(command.title) { session.run(command) }
                                .keyboardShortcut(command.shortcut)
                        }
                    }
                }
            } else {
                Text("Nothing Playing")
            }
        }
    }
}
#endif
