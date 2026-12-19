import SwiftUI
import NextupKit

// MARK: - Overlays

/// What an overlay drawn over the player (such as X-Ray) can read and do.
struct PlayerOverlayContext {
    let request: PlaybackRequest
    let position: Double
    let duration: Double
    let detailsFrame: CGRect
    let detailTab: Binding<PlayerDetailTab>
    let showsPausedPanel: Bool
    let isCompact: Bool
    let isPaused: Bool
    let controlsVisible: Bool
    /// The subtitle line on screen, in file time, when a subtitle track is on.
    let subtitleCue: SubtitleCue?
    let play: () -> Void
    let pause: () -> Void
    let seek: (Double) -> Void
    /// Switches to another episode of the show being watched.
    var playEpisode: (Episode) -> Void = { _ in }
}

/// Shared coordinates and tab selection for overlays aligned with the player's normal details.
enum PlayerOverlaySpace: Hashable { case player }

enum PlayerDetailTab: String, Identifiable {
    case info, insight, upNext
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .info: return "Info"
        case .insight: return "InSight"
        case .upNext: return "Up Next"
        }
    }
}

/// Extra layers over the video, above the picture and below the controls. Features register once at
/// launch: `PlayerOverlays.register(id: "xray") { context in AnyView(XRayOverlay(context: context)) }`.
@MainActor
enum PlayerOverlays {
    struct Overlay {
        let id: String
        let view: (PlayerOverlayContext) -> AnyView
    }

    private(set) static var registered: [Overlay] = []

    static func register(id: String, view: @escaping (PlayerOverlayContext) -> AnyView) {
        registered.removeAll { $0.id == id }
        registered.append(Overlay(id: id, view: view))
    }
}

// MARK: - Presenting

#if os(iOS)
/// Opens the player full screen. One session plays at a time; it outlives the full-screen view while
/// Picture in Picture is up.
@MainActor
enum NativePlayer {
    private static var session: MPVSession?
    private static var host: UIViewController?

    static func present(_ request: PlaybackRequest, model: AppModel) {
        // A second play tap must not stack a host over one that's already on screen.
        guard host?.presentingViewController == nil, let presenter = topViewController() else { return }
        finish()
        let session = MPVSession(request: request, model: model)
        let host = UIHostingController(rootView: MPVPlayerScreen(session: session) { NativePlayer.close() })
        host.modalPresentationStyle = .fullScreen
        host.modalTransitionStyle = .crossDissolve
        // Controls float over video, so they always use the dark look, even when the app is in light mode.
        host.overrideUserInterfaceStyle = .dark
        host.view.backgroundColor = .black

        let pip = session.pictureInPicture
        pip.onStart = { [weak host] in
            // Started from the button inside the app: step aside so the app can be used.
            if UIApplication.shared.applicationState == .active, host?.presentingViewController != nil {
                host?.dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
            }
        }
        pip.onRestore = { [weak host] completion in
            guard let host, self.host === host else { completion(false); return }
            if host.presentingViewController != nil { completion(true); return }
            guard let top = topViewController() else { completion(false); return }
            top.present(host, animated: !UIAccessibility.isReduceMotionEnabled) { completion(true) }
        }
        pip.onStop = { [weak host] in
            // Closed from the floating window: playback is over.
            if let host, self.host === host, host.presentingViewController == nil { finish() }
        }

        self.session = session
        self.host = host
        presenter.present(host, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// The close button.
    static func close() {
        guard let host, !host.isBeingDismissed else { return }
        guard host.presentingViewController != nil else { finish(); return }
        // Keep the last frame in the host until UIKit's fade has finished.
        session?.pause()
        host.dismiss(animated: !UIAccessibility.isReduceMotionEnabled) {
            guard self.host === host else { return }
            finish()
        }
    }

    private static func finish() {
        session?.close()
        session = nil
        host = nil
    }

    private static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
#endif

#if os(macOS)
/// The player inside the main window, over everything else; closing it goes back to the page.
struct InlinePlayer: View {
    @Environment(AppModel.self) private var model
    let request: PlaybackRequest
    @State private var session: MPVSession?

    var body: some View {
        Group {
            if let session {
                MPVPlayerScreen(session: session) { close() }
            } else {
                PlaybackLoadingView(item: request.item, subtitle: PlayerInfo(request: request).episodeLine,
                                    message: "Opening the stream…", onCancel: close)
                    .onExitCommand(perform: close)
            }
        }
        .ignoresSafeArea()
        .task(id: request.id) {
            // Give the native window a chance to present the player shell first.
            await Task.yield()
            guard !Task.isCancelled, session == nil, model.nowPlaying?.id == request.id else { return }
            session = MPVSession(request: request, model: model)
        }
        .onDisappear { session?.close() }
    }

    private func close() {
        guard model.nowPlaying?.id == request.id else { return }
        // Keep the last frame through the dismissal. onDisappear tears down mpv.
        model.nowPlaying = nil
    }
}
#endif

// MARK: - Other players

/// Another app that can take over a stream.
struct ExternalPlayer: Identifiable {
    let name: String
    let url: URL
    var id: String { name }

    static func options(for url: URL) -> [ExternalPlayer] {
        let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        var options: [ExternalPlayer] = []
        #if os(iOS)
        if let vlc = URL(string: "vlc-x-callback://x-callback-url/stream?url=\(encoded)") { options.append(ExternalPlayer(name: "VLC", url: vlc)) }
        if let infuse = URL(string: "infuse://x-callback-url/play?url=\(encoded)") { options.append(ExternalPlayer(name: "Infuse", url: infuse)) }
        #endif
        options.append(ExternalPlayer(name: "Browser", url: url))
        return options
    }
}

/// Shown with a system alert when a stream can't be found or resolved.
struct PlaybackFailure: Identifiable {
    let request: PlaybackRequest
    let message: String
    var id: String { request.id }
}
