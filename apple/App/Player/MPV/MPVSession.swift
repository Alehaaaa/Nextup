import SwiftUI
import NextupKit
#if os(iOS)
import AVFoundation
#endif

/// One viewing session in mpv, which can run through several episodes: resume and progress, Trakt,
/// subtitles, Skip Intro, Up Next, and (on iPhone and iPad) Picture in Picture and AirPlay.
@MainActor
@Observable
final class MPVSession {
    let player = MPVPlayer()
    private(set) var request: PlaybackRequest

    // Subtitles from addons (OpenSubtitles v3 and friends), added to mpv as tracks.
    private(set) var subtitleTracks: [SubtitleTrack] = []
    private(set) var addedSubtitleID: String?
    var subtitleDelay: Double = 0 { didSet { player.setSubtitleDelay(subtitleDelay) } }
    private(set) var controlsVisible = true
    /// Logo, description and facts shown above the timeline.
    private(set) var info: PlayerInfo

    /// The intro being played right now, if any: shows "Skip Intro".
    private(set) var activeIntro: SkipSegment?
    private(set) var nextEpisode: Episode?
    /// Up Next is on screen, counting down to `nextEpisode`.
    private(set) var upNextVisible = false
    private(set) var countdown = 0
    private(set) var isAdvancing = false
    /// Opening, Intro, Episode and Credits, for files without chapters of their own.
    private(set) var segmentChapters: [MPVPlayer.Chapter] = []
    var chapters: [MPVPlayer.Chapter] { player.chapters.isEmpty ? segmentChapters : player.chapters }

    /// What a key just did (volume, subtitles, speed…), shown for a moment at the top.
    struct Flash: Equatable {
        var symbol: String
        var text: String?
        var level: Double?
    }
    private(set) var flash: Flash?
    @ObservationIgnored private var flashTask: Task<Void, Never>?

    func flash(_ symbol: String, _ text: String?, level: Double? = nil) {
        flash = Flash(symbol: symbol, text: text, level: level)
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.flash = nil
        }
    }

    #if os(macOS)
    /// Set by `PlayerKeys`, for the keyboard and the Playback menu.
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var onClose: (() -> Void)?
    #endif

    #if os(iOS)
    let pictureInPicture: PictureInPicture
    let airPlay: AirPlayHandoff
    @ObservationIgnored private var mediaInterruption = PlaybackSystemMediaPolicy()
    @ObservationIgnored private var audioSessionActive = false
    #endif

    @ObservationIgnored private let model: AppModel
    var appModel: AppModel { model }
    @ObservationIgnored private var tickTimer: Timer?
    @ObservationIgnored private var nowPlaying: NowPlaying?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var segments = SkipSegments.empty
    @ObservationIgnored private var skippedIntros: Set<Double> = []
    @ObservationIgnored private var upNextDismissed = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastSaved: Double = 0
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var appliedSubtitleStyle: SubtitleStyle?
    #if os(iOS)
    /// View-local clearance, not a saved preference. Never replace mpv's rendered captions
    /// with a second SwiftUI text layer; styled and bitmap tracks keep their own renderer.
    @ObservationIgnored private var subtitlePositionLimit: Double?

    func setSubtitlePositionLimit(_ limit: Double?) {
        guard limit != subtitlePositionLimit else { return }
        subtitlePositionLimit = limit
        applySubtitleStyle()
    }
    #endif

    /// The subtitle look, shared with Settings: changes show on the playing video straight away.
    var subtitleStyle: SubtitleStyle {
        get { model.preferences.subtitleStyle }
        set { model.preferences.subtitleStyle = newValue; applySubtitleStyle() }
    }

    func applySubtitleStyle() {
        #if os(iOS)
        var style = model.preferences.subtitleStyle
        style.position = PlayerChromeLayout.subtitlePosition(preferred: style.position, limit: subtitlePositionLimit)
        #else
        let style = model.preferences.subtitleStyle
        #endif
        guard style != appliedSubtitleStyle else { return }
        appliedSubtitleStyle = style
        player.apply(style)
    }

    /// Without credits data, Up Next appears this long before the end.
    static let upNextLeadTime: Double = 35

    init(request: PlaybackRequest, model: AppModel) {
        self.request = request
        self.model = model
        info = PlayerInfo(request: request)
        #if os(iOS)
        pictureInPicture = PictureInPicture(player: player)
        airPlay = AirPlayHandoff(player: player, url: request.url)
        observeApp()
        observeSystemMedia()
        pictureInPicture.onSetPlaying = { [weak self] playing in
            if playing { self?.play() } else { self?.pause() }
        }
        #endif
        player.onEnd = { [weak self] in self?.itemEnded() }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        applySubtitleStyle()
        let nowPlaying = NowPlaying(session: self)
        self.nowPlaying = nowPlaying
        // Register Apple's remote commands before the first audio begins, not after mpv starts.
        #if os(iOS)
        _ = activateAudioSession()
        #endif
        start(request)
        showControls()
        nowPlaying.update()
        #if os(iOS)
        player.onPauseChange = { [weak pictureInPicture, weak nowPlaying] _ in
            pictureInPicture?.invalidate()
            nowPlaying?.update()
        }
        #else
        player.onPauseChange = { [weak nowPlaying] _ in nowPlaying?.update() }
        #endif
    }

    private func start(_ request: PlaybackRequest) {
        self.request = request
        activeIntro = nil
        nextEpisode = nil
        upNextVisible = false
        upNextDismissed = false
        segments = .empty
        segmentChapters = []
        skippedIntros = []
        started = false
        lastSaved = 0
        subtitleTracks = []
        addedSubtitleID = nil
        #if os(iOS)
        airPlay.url = request.url
        #endif
        let resume = request.isClip ? 0 : model.resumePosition(for: request.item, season: request.season, episode: request.episode) ?? 0
        Log.info("Play \(request.displayTitle) · source \(request.sourceLabel ?? "-") · \(Log.redact(request.url))", "player")
        #if os(iOS)
        let startPaused = mediaInterruption.mustStayPaused || !audioSessionActive
        #else
        let startPaused = false
        #endif
        player.load(request.url, startAt: resume.isFinite && resume > 0 ? resume : 0, audio: request.audioURL, startPaused: startPaused)
        if !request.isClip { Task { await loadSubtitles() } }
        info = PlayerInfo(request: request)
        let tmdb = model.tmdb
        Task { [weak self] in
            let loaded = await PlayerInfo.load(request, tmdb: tmdb)
            guard let self, self.request.playbackKey == request.playbackKey else { return }
            let ratings = self.info.ratings
            self.info = loaded
            self.info.ratings = ratings
            await self.chooseAudio(original: loaded.originalLanguage, for: request)
        }
        Task { [weak self] in
            guard let self else { return }
            let ratings = await self.model.ratings(for: request.item)
            guard self.request.playbackKey == request.playbackKey else { return }
            self.info.ratings = ratings
        }
    }

    // MARK: Controls (on the TV while AirPlay plays there)

    /// The TV, while AirPlay plays the video there.
    private var tv: AirPlayHandoff? {
        #if os(iOS)
        airPlay.isActive ? airPlay : nil
        #else
        nil
        #endif
    }

    var position: Double { tv?.position ?? player.position }
    var duration: Double { tv?.duration ?? player.duration }
    var isPaused: Bool { tv?.isPaused ?? player.isPaused }

    func togglePause() {
        if isPaused { play() } else { pause() }
        showControls()
    }

    @discardableResult
    func play() -> Bool {
        guard !closed, player.failure == nil else { return false }
        #if os(iOS)
        guard !mediaInterruption.isInterrupted, activateAudioSession() else { return false }
        mediaInterruption.userPlayed()
        #endif
        if let tv { if tv.isPaused { tv.togglePause() } } else { player.play() }
        nowPlaying?.update()
        return true
    }

    func pause() {
        #if os(iOS)
        mediaInterruption.userPaused()
        #endif
        pauseTransport()
    }

    private func pauseTransport() {
        if let tv { if !tv.isPaused { tv.togglePause() } } else { player.pause() }
        nowPlaying?.update()
    }

    func seek(to seconds: Double) {
        if let tv { tv.seek(to: seconds) } else { player.seek(to: seconds) }
        nowPlaying?.update()
    }

    func skip(_ seconds: Double) {
        seek(to: position + seconds)
        showControls()
    }

    private var trackedMenus = 0

    func beginMenuTracking() {
        trackedMenus += 1
        showControls()
    }

    func endMenuTracking() {
        trackedMenus = max(0, trackedMenus - 1)
        if trackedMenus == 0 { showControls() }
    }

    func showControls() {
        if !controlsVisible { controlsVisible = true }
        hideTask?.cancel()
        guard trackedMenus == 0 else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled, !self.isPaused else { return }
            self.controlsVisible = false
        }
    }

    func toggleControls() {
        if controlsVisible { hideTask?.cancel(); controlsVisible = false } else { showControls() }
    }

    // MARK: Ticks: progress, Trakt, Skip Intro, Up Next

    private func tick() {
        // Picks up changes made in the Subtitle Style window while this plays.
        applySubtitleStyle()
        nowPlaying?.update()
        guard player.isLoaded, !isAdvancing else { return }
        // Trailers and clips play like anything else but leave no trace.
        if request.isClip {
            started = true
            return
        }
        if !started {
            started = true
            scrobble(.start)
            Task { await prepareEpisodeExtras() }
            #if os(iOS)
            airPlay.refresh()
            #endif
        }
        save(force: false)

        let position = self.position
        let prefs = model.preferences
        activeIntro = prefs.showSkipIntro || prefs.autoSkipIntro
            ? segments.intros.first { $0.contains(position) && !skippedIntros.contains($0.start) && $0.end - position > 2 }
            : nil
        if prefs.autoSkipIntro, activeIntro != nil { skipIntro() }

        guard nextEpisode != nil, !upNextDismissed, duration > 0 else { return }
        let creditsStart = segments.outros.first?.start ?? max(0, duration - Self.upNextLeadTime)
        if position >= creditsStart, !upNextVisible {
            showUpNext()
        } else if position < creditsStart - 1, upNextVisible {
            hideUpNext()  // Seeked back out of the credits.
        }
    }

    /// Intro and credits times and the next episode, for shows.
    private func prepareEpisodeExtras() async {
        guard request.item.kind == .series, let season = request.season, let episode = request.episode else { return }
        let item = request.item, key = request.playbackKey
        async let next = model.nextEpisode(after: item, season: season, episode: episode)
        if let imdb = item.imdbID {
            let fetched = await SkipSegmentsClient().fetch(imdbID: imdb, season: season, episode: episode, duration: player.duration)
            if request.playbackKey == key {
                segments = fetched
                var marks: [MPVPlayer.Chapter] = []
                if let intro = fetched.intros.first {
                    if intro.start > 5 { marks.append(.init(title: "Opening", time: 0)) }
                    marks.append(.init(title: "Intro", time: intro.start))
                    marks.append(.init(title: "Episode", time: intro.end))
                }
                if let credits = fetched.outros.first { marks.append(.init(title: "Credits", time: credits.start)) }
                segmentChapters = marks
            }
        }
        let found = await next
        if request.playbackKey == key { nextEpisode = found }
    }

    func skipIntro() {
        guard let intro = activeIntro else { return }
        skippedIntros.insert(intro.start)
        activeIntro = nil
        seek(to: intro.end)
    }

    private func showUpNext() {
        upNextVisible = true
        countdownTask?.cancel()
        // With autoplay off the card stays up with a Play button and no countdown.
        guard model.preferences.autoplayNextEpisode else { countdown = 0; return }
        countdown = max(3, model.preferences.upNextCountdown)
        countdownTask = Task { [weak self] in
            while let self, self.countdown > 0, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                if !self.isPaused { self.countdown -= 1 }
            }
            guard let self, !Task.isCancelled else { return }
            await self.playNext()
        }
    }

    private func hideUpNext() {
        upNextVisible = false
        countdownTask?.cancel()
        countdownTask = nil
    }

    /// "Watch Credits".
    func dismissUpNext() {
        upNextDismissed = true
        hideUpNext()
    }

    private func itemEnded() {
        if nextEpisode != nil, !upNextDismissed, model.preferences.autoplayNextEpisode {
            Task { await playNext() }
        }
    }

    func playNext() async {
        guard let next = nextEpisode else { return }
        await play(episode: next)
    }

    /// The N key, pressed at any point: the episode counts as watched only from its credits on.
    func skipToNext() async {
        guard let next = nextEpisode else { return }
        await play(episode: next, finished: upNextVisible || (duration > 0 && position / duration >= 0.9))
    }

    /// Moves to any episode of this show (X-Ray's Up Next), saving where this one was left.
    /// `finished` is false when leaving early: this one then keeps its place instead of counting as watched.
    func play(episode next: Episode, finished: Bool = true) async {
        guard !isAdvancing, request.item.kind == .series else { return }
        isAdvancing = true
        hideUpNext()
        defer { isAdvancing = false }
        let finishing = request
        if finished, next == nextEpisode, duration > 0 {
            model.record(WatchProgress(item: finishing.item, season: finishing.season, episode: finishing.episode,
                                       episodeTitle: finishing.episodeTitle, position: duration, duration: duration))
        } else {
            save(force: true)
        }
        if started { scrobble(.stop, progress: finished ? 100 : nil) }
        do {
            start(try await model.playbackRequest(for: finishing.item, episode: next))
        } catch {
            Log.error("Next episode: \(Log.describe(error))", "player")
        }
    }

    // MARK: Progress and Trakt

    func save(force: Bool) {
        guard !request.isClip else { return }
        let position = self.position, duration = self.duration
        guard duration > 0, position > 5, force || abs(position - lastSaved) >= 10 else { return }
        lastSaved = position
        model.record(WatchProgress(item: request.item, season: request.season, episode: request.episode,
                                   episodeTitle: request.episodeTitle, position: position, duration: duration))
    }

    private func scrobble(_ action: TraktClient.ScrobbleAction, progress override: Double? = nil) {
        let episode = request.season.flatMap { s in request.episode.map { (season: s, number: $0) } }
        let progress = override ?? (duration > 0 ? position / duration * 100 : 0)
        // Trakt refuses to stop a scrobble under 1% ("progress_too_low").
        if action == .stop, progress < 1 { return }
        if request.isClip { return }
        model.scrobble(action, item: request.item, episode: episode, progress: progress)
    }

    func close() {
        guard !closed else { return }
        closed = true
        save(force: true)
        if !request.isClip, started { model.profileSyncRequest += 1 }
        if started { scrobble(.stop) }
        tickTimer?.invalidate()
        nowPlaying?.stop()
        hideTask?.cancel()
        countdownTask?.cancel()
        appObservers.forEach(NotificationCenter.default.removeObserver)
        appObservers = []
        #if os(iOS)
        airPlay.stop()
        pictureInPicture.invalidateController()
        #endif
        Log.info("Closed at \(Int(position)) of \(Int(duration)) s", "player")
        player.shutdown()
        #if os(iOS)
        if audioSessionActive {
            do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
            catch { Log.error("Audio session deactivation: \(Log.describe(error))", "player") }
            audioSessionActive = false
        }
        #endif
    }

    // MARK: Audio

    /// Picks the audio in the title's original language rather than trusting the file's default
    /// flag (some releases mark a dub as default); failing that, the audio language from Settings.
    /// A separate audio file from the source (already selected) is left alone.
    private func chooseAudio(original: String?, for request: PlaybackRequest) async {
        guard request.audioURL == nil, !request.isClip else { return }
        let fallback = model.preferences.audioLanguage
        let wanted = [original, fallback.isEmpty ? nil : fallback].compactMap { $0 }
        guard !wanted.isEmpty else { return }
        for _ in 0..<40 where !player.isLoaded { try? await Task.sleep(nanoseconds: 250_000_000) }
        guard self.request.playbackKey == request.playbackKey, player.isLoaded else { return }
        if let picked = player.selectAudio(languages: wanted) {
            Log.info("Audio: \(picked) (original \(original ?? "-"), default \(fallback.isEmpty ? "-" : fallback))", "player")
        }
    }

    // MARK: Subtitles

    private func loadSubtitles() async {
        guard let imdb = request.item.imdbID else { return }
        let key = request.playbackKey
        let id = AddonClient.videoID(imdbID: imdb, season: request.season, episode: request.episode)
        let found = await model.addonClient.subtitles(from: model.addons, type: request.item.kind.stremioType, id: id)
        guard request.playbackKey == key else { return }
        let preferred = model.preferences.subtitleLanguage
        subtitleTracks = found.sorted { a, b in
            let pa = SubtitleTrack.matches(a.lang, preferred: preferred), pb = SubtitleTrack.matches(b.lang, preferred: preferred)
            return pa != pb ? pa : a.languageName < b.languageName
        }
        Log.info("\(found.count) subtitles for \(id)", "subtitles")
        // The file's own subtitles in the preferred language win; otherwise add a downloaded one.
        guard !preferred.isEmpty, let first = subtitleTracks.first(where: { SubtitleTrack.matches($0.lang, preferred: preferred) }) else { return }
        for _ in 0..<20 where !player.isLoaded { try? await Task.sleep(nanoseconds: 500_000_000) }
        guard request.playbackKey == key else { return }
        let embedded = player.tracks.contains { $0.kind == .sub && $0.title.hasPrefix(SubtitleTrack.languageName(preferred)) }
        if !embedded { add(first) }
    }

    func add(_ track: SubtitleTrack) {
        addedSubtitleID = track.id
        player.addSubtitle(track.url, title: "\(track.languageName) · \(track.source)", language: track.lang)
    }

    // MARK: Background

    #if os(iOS)
    /// MPV decodes the video, but iOS owns the audio session, Now Playing and accessories.
    /// A non-mixing session is required for the system to route AirPods media commands here.
    @discardableResult
    private func activateAudioSession() -> Bool {
        let audio = AVAudioSession.sharedInstance()
        do {
            // Avoid resetting the category/route on an ordinary play/pause toggle.
            if !audioSessionActive || audio.category != .playback || audio.mode != .moviePlayback || audio.categoryOptions.contains(.mixWithOthers) {
                try audio.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo, options: [])
            }
            if !audioSessionActive {
                // The explicit route observer is the fallback if this preference is unavailable.
                try? audio.setPrefersInterruptionOnRouteDisconnect(true)
                try audio.setActive(true)
                audioSessionActive = true
            }
            return true
        } catch {
            audioSessionActive = false
            Log.error("Audio session activation: \(Log.describe(error))", "player")
            return false
        }
    }

    private func observeSystemMedia() {
        let audio = AVAudioSession.sharedInstance()
        let center = NotificationCenter.default
        appObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: audio, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
            MainActor.assumeIsolated {
                guard let self, !self.closed, let type, let interruption = AVAudioSession.InterruptionType(rawValue: type) else { return }
                switch interruption {
                case .began:
                    self.mediaInterruption.interruptionBegan(wasPlaying: !self.isPaused)
                    self.audioSessionActive = false
                    self.pauseTransport()
                case .ended:
                    let canResume = UIApplication.shared.applicationState == .active || self.pictureInPicture.isActive || self.airPlay.isActive
                    let resume = self.mediaInterruption.interruptionEnded(shouldResume: AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume), canResume: canResume)
                    if resume { _ = self.play() }
                @unknown default: break
                }
            }
        })
        appObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: audio, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
            MainActor.assumeIsolated {
                guard let self, !self.closed, reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                // Headphones removed or a wireless route lost: never continue on the phone speaker.
                // Connecting a new device or a deliberate output override is not a disconnect.
                self.mediaInterruption.routeDisconnected()
                self.pauseTransport()
            }
        })
    }

    /// iOS allows no GPU work in the background: playback pauses there unless Picture in Picture
    /// (which draws on the CPU) or AirPlay is playing.
    private func observeApp() {
        appObservers = [
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.pictureInPicture.isActive, !self.airPlay.isActive else { return }
                    self.pause()
                    self.player.suspendVideo()
                }
            },
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.pictureInPicture.isActive else { return }
                    self.player.leavePictureInPicture()
                    self.player.resumeVideo()
                }
            },
        ]
    }
    #endif
}
