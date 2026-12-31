import Foundation
import Observation
import QuartzCore
import Libmpv
import NextupKit

/// libmpv (through MPVKit) plays everything in Nextup: MKV, MP4, HLS, HEVC, DTS, ASS subtitles and the rest.
///
/// On iPhone and iPad mpv draws through its render API into pixel buffers that `MPVRenderer` shows on an
/// `AVSampleBufferDisplayLayer`, which is the layer Picture in Picture needs. On the Mac it draws straight
/// into a `CAMetalLayer` through MoltenVK.
///
/// State is read by polling on the main thread four times a second, which keeps the C callbacks
/// out of Swift concurrency.
@MainActor
@Observable
final class MPVPlayer {
    struct Track: Identifiable, Hashable {
        enum Kind: String { case audio, sub, video }
        var id: Int
        var kind: Kind
        var title: String
        var selected: Bool
        /// The track's language tag as the file has it ("eng", "en", "spa"…).
        var language: String? = nil
    }

    struct Chapter: Identifiable, Hashable {
        var title: String
        var time: Double
        var id: Double { time }
    }

    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPaused = false
    private(set) var isBuffering = true
    private(set) var isLoaded = false
    private(set) var reachedEnd = false
    private(set) var failure: String?
    private(set) var tracks: [Track] = []
    private(set) var chapters: [Chapter] = []
    private(set) var speed: Double = 1
    /// 0 to 100, on top of the system volume; remembered on this device.
    private(set) var volume: Double = 100
    private(set) var isMuted = false
    /// The subtitle line on screen (file time), from whichever track is selected. X-Ray syncs with it.
    private(set) var subtitleCue: SubtitleCue?
    /// Zoom to fill: the picture covers the screen and its edges are cropped, as in Apple's player.
    var fillsScreen = false {
        didSet { if fillsScreen != oldValue, let mpv = handle { mpv_set_property_string(mpv, "panscan", fillsScreen ? "1.0" : "0.0") } }
    }

    /// Called once per file when it reaches its end.
    @ObservationIgnored var onEnd: (() -> Void)?
    /// Called with the new paused state whenever it changes, for Picture in Picture and Now Playing.
    @ObservationIgnored var onPauseChange: ((Bool) -> Void)?

    /// mpv's own video output draws here (Vulkan through MoltenVK), with mpv's own colour handling.
    let layer = MPVMetalLayer()
    #if os(iOS)
    /// Picture in Picture only: mpv's software output, shown on a system video layer.
    @ObservationIgnored private(set) var renderer: MPVRenderer?
    #endif
    @ObservationIgnored private var handle: OpaquePointer?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var endReported = false
    /// The decoder in use for this file: VideoToolbox straight to the screen, VideoToolbox through
    /// memory (a fresh session, after the first one failed), or software after a second failure.
    @ObservationIgnored private var decoder = "videotoolbox"
    @ObservationIgnored private var decoderChangedAt = Date.distantPast
    @ObservationIgnored private var loggedVideo: String?
    /// The last message mpv logged, so a warning repeated every frame is written once.
    @ObservationIgnored private var lastLogText = ""
    /// The picture's time and the sound's time when the picture last moved.
    @ObservationIgnored private var stall: (video: Double, audio: Double)?

    init() {
        guard let mpv = mpv_create() else {
            failure = "The player engine could not start."
            return
        }
        handle = mpv
        var layerRef = layer
        _ = mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &layerRef)
        set("vo", "gpu-next")
        set("gpu-api", "vulkan")
        set("hwdec", "videotoolbox")
        #if os(iOS)
        // mpv's iOS AudioUnit driver otherwise sets AVAudioSession.mixWithOthers, which can
        // prevent the app from becoming Now Playing even if Swift configured .playback first.
        // Keep native decoding/output and let iOS arbitrate exclusive media ownership.
        set("audio-exclusive", "yes")
        set("input-media-keys", "no")
        #endif
        #if os(macOS)
        // AVFoundation output first: mpv's CoreAudio output crashed (hotplug_cb → mp_msg on a freed
        // log) when the audio device changed mid-start, e.g. AirPods moving to the iPhone.
        set("ao", "avfoundation,coreaudio")
        // The app handles the media keys itself (see NowPlaying).
        set("input-media-keys", "no")
        #endif
        #if os(macOS)
        if let saved = UserDefaults.standard.object(forKey: Self.volumeKey) as? Double { volume = min(100, max(0, saved)) }
        set("volume", String(volume))
        #endif
        set("video-rotate", "no")
        set("keep-open", "yes")
        set("cache", "yes")
        #if os(macOS)
        set("demuxer-max-bytes", "256MiB")
        #else
        set("demuxer-max-bytes", "150MiB")
        #endif
        // Resume after enough data has arrived to avoid several short stalls in a row.
        set("cache-pause-wait", "2")
        set("demuxer-readahead-secs", "30")
        set("subs-match-os-language", "yes")
        set("subs-fallback", "yes")
        // Subtitles sized to the picture rather than the window, so they stay the same in portrait and
        // landscape, a little smaller than mpv's default.
        set("sub-scale-with-window", "no")
        set("user-agent", "Nextup/1.0")
        _ = mpv_request_log_messages(mpv, "warn")
        if mpv_initialize(mpv) < 0 {
            failure = "The player engine could not start."
            Log.error("mpv_initialize failed", "mpv")
            return
        }
        #if os(iOS)
        renderer = MPVRenderer(mpv: mpv)
        #endif
    }

    #if os(iOS)
    /// Moves mpv's picture to the Picture in Picture layer (software drawing, allowed in the background).
    func enterPictureInPicture() {
        guard let mpv = handle, let renderer, renderer.attach() else { return }
        if decoder != "no" { mpv_set_property_string(mpv, "hwdec", "videotoolbox-copy") }
        mpv_set_property_string(mpv, "vo", "libmpv")
        Log.info("mpv draws for Picture in Picture", "mpv")
    }

    /// Back to mpv's own output on the screen.
    func leavePictureInPicture() {
        guard let mpv = handle, let renderer, renderer.isAttached else { return }
        mpv_set_property_string(mpv, "vo", "gpu-next")
        mpv_set_property_string(mpv, "hwdec", decoder)
        renderer.detach()
        Log.info("mpv draws on screen", "mpv")
    }
    #endif

    /// Added with `audio-add` once the file is open: mpv's per-file option lists split on ":",
    /// which a URL contains.
    @ObservationIgnored private var pendingAudio: URL?

    @ObservationIgnored private var loadTiming: (started: ContinuousClock.Instant, fileLoaded: Bool)?

    func load(_ url: URL, startAt seconds: Double, audio: URL? = nil, startPaused: Bool = false) {
        pendingAudio = audio
        Log.info("mpv load \(Log.redact(url)) at \(Int(seconds)) s", "mpv")
        isLoaded = false
        isBuffering = true
        reachedEnd = false
        endReported = false
        failure = nil
        tracks = []
        chapters = []
        subtitleCue = nil
        loggedVideo = nil
        suspendedTrack = nil
        stall = nil
        position = seconds
        duration = 0
        if decoder != "videotoolbox" {
            decoder = "videotoolbox"
            #if os(iOS)
            if renderer?.isAttached != true { setHardwareDecoder() }
            #else
            setHardwareDecoder()
            #endif
        }
        var options: [String] = []
        if seconds > 5 { options.append("start=\(Int(seconds))") }
        loadTiming = (.now, false)
        // Preserve a system pause if the next item resolves while a call or route loss is active.
        if startPaused { options.append("pause=yes"); setFlag("pause", true) }
        command("loadfile", url.isFileURL ? url.path : url.absoluteString, "replace", "-1", options.joined(separator: ","))
        setFlag("pause", startPaused)
        setPaused(startPaused)
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
        }
    }

    // MARK: Controls

    func togglePause() { isPaused ? play() : pause() }
    func play() { setFlag("pause", false); setPaused(false) }
    func pause() { setFlag("pause", true); setPaused(true) }

    func seek(to seconds: Double) {
        let target = max(0, seconds)
        command("seek", String(format: "%.2f", target), "absolute")
        position = target
        #if os(iOS)
        renderer?.sync(position: target, rate: isPaused ? 0 : speed)
        #endif
    }

    func skip(_ seconds: Double) { seek(to: position + seconds) }

    func setSpeed(_ value: Double) {
        set("speed", String(value))
        speed = value
    }

    private static let volumeKey = "nextup.player.volume"

    func setVolume(_ value: Double) {
        volume = min(100, max(0, value))
        set("volume", String(volume))
        UserDefaults.standard.set(volume, forKey: Self.volumeKey)
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        setFlag("mute", muted)
    }

    /// One frame on or back, pausing there.
    func stepFrame(forward: Bool) { command(forward ? "frame-step" : "frame-back-step") }

    func select(_ track: Track?, kind: Track.Kind) {
        let property = kind == .audio ? "aid" : "sid"
        if let track { set(property, String(track.id)) } else { set(property, "no") }
        readTracks()
    }

    /// Selects the first audio track in the first of `languages` (any ISO 639 form) the file has.
    /// Returns the chosen track's name, or nil when none matches (the file's own choice stays).
    @discardableResult
    func selectAudio(languages: [String]) -> String? {
        let audio = tracks.filter { $0.kind == .audio }
        guard audio.count > 1 else { return nil }
        for language in languages.map(Self.normalized) {
            if let track = audio.first(where: { $0.language.map(Self.normalized) == language }) {
                if !track.selected { select(track, kind: .audio) }
                return track.title
            }
        }
        return nil
    }

    /// "eng", "en" and "en-US" all become "en".
    static func normalized(_ code: String) -> String {
        let base = String(code.lowercased().split(separator: "-").first ?? "")
        let alpha2 = Locale.LanguageCode(base).identifier(.alpha2)
        // Bibliographic codes Locale doesn't map.
        let extra = ["fre": "fr", "ger": "de", "dut": "nl", "chi": "zh", "cze": "cs", "gre": "el", "per": "fa", "rum": "ro", "slo": "sk", "pob": "pt"]
        return alpha2 ?? extra[base] ?? base
    }

    /// Adds a downloaded subtitle file (mpv fetches the URL itself) and shows it.
    func addSubtitle(_ url: URL, title: String, language: String) {
        command("sub-add", url.absoluteString, "select", title, language)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.readTracks() }
    }

    /// Applies a subtitle look; mpv redraws the line on screen at once.
    func apply(_ style: SubtitleStyle) {
        guard let handle else { return }
        for (name, value) in style.mpvOptions {
            _ = mpv_set_property_string(handle, name, value)
        }
    }

    /// Positive values show subtitles later.
    func setSubtitleDelay(_ seconds: Double) { set("sub-delay", String(format: "%.2f", seconds)) }

    func shutdown() {
        timer?.invalidate()
        timer = nil
        guard let mpv = handle else { return }
        handle = nil
        #if os(iOS)
        renderer?.destroy()
        renderer = nil
        #endif
        command(on: mpv, "quit")
        mpv_terminate_destroy(mpv)
    }

    private func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        onPauseChange?(paused)
        #if os(iOS)
        renderer?.sync(position: position, rate: paused ? 0 : speed)
        #endif
    }

    /// VideoToolbox lost its session (it does after backgrounding or a hiccup in the hardware decoder):
    /// start a fresh one through memory, and if that fails too, decode in software for the rest of the file.
    private func hardwareDecoderFailed() {
        guard decoder != "no", Date().timeIntervalSince(decoderChangedAt) > 3 else { return }
        #if os(iOS)
        // Picture in Picture already decodes through memory, so there the next step is software.
        let drawingForPictureInPicture = renderer?.isAttached == true
        #else
        let drawingForPictureInPicture = false
        #endif
        decoder = decoder == "videotoolbox" && !drawingForPictureInPicture ? "videotoolbox-copy" : "no"
        decoderChangedAt = Date()
        setHardwareDecoder()
        Log.info(decoder == "no" ? "mpv decodes in software after the hardware decoder failed again"
                                 : "mpv restarts the hardware decoder", "mpv")
    }

    /// The sound plays on but the picture hasn't moved for a few seconds: the decoder produces no
    /// frames (a black screen with sound). Step down the decoders as if it had reported an error.
    private func watchForStalledVideo() {
        guard isLoaded, !isPaused, !isBuffering, !reachedEnd, string("vid") != "no",
              let video = double("time-pos"), let audio = double("audio-pts") else { stall = nil; return }
        guard let last = stall, last.video == video else { stall = (video, audio); return }
        guard audio - last.audio > 4, decoder != "no" else { return }
        Log.error("mpv picture stuck at \(Int(video)) s while the sound plays (\(string("hwdec-current") ?? "-"))", "mpv")
        stall = (video, audio)
        hardwareDecoderFailed()
    }

    /// One line per video configuration: codec, pixel format, colour and decoder, for the log.
    private func logVideo() {
        let line = [string("video-codec"), string("video-params/pixelformat"), string("video-params/hw-pixelformat"),
                    string("video-params/primaries"), string("video-params/gamma"),
                    "\(Int(double("dwidth") ?? 0))×\(Int(double("dheight") ?? 0))",
                    "hwdec \(string("hwdec-current") ?? "-")"]
            .compactMap { $0 }.joined(separator: " · ")
        guard line != loggedVideo else { return }
        loggedVideo = line
        Log.info("mpv video · \(line)", "mpv")
    }

    private func setHardwareDecoder() {
        guard let mpv = handle else { return }
        mpv_set_property_string(mpv, "hwdec", decoder)
    }

    /// mpv (MPVKit's MoltenVK output) reads the layer's size only when the video output is configured,
    /// never on its own after a rotation: it would keep drawing the old shape into a corner of the new
    /// drawable. Reselecting the video track reconfigures the output at the new size (a blink, playing
    /// or paused), as MPVKit's own sample does around the background.
    func refreshVideoOutput() {
        guard isLoaded, failure == nil, let mpv = handle, let track = string("vid"), track != "no" else { return }
        mpv_set_property_string(mpv, "vid", "no")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self, let mpv = self.handle, self.string("vid") == "no" else { return }
            mpv_set_property_string(mpv, "vid", track)
        }
    }

    /// The video output goes black after the app has been in the background; MPVKit's sample drops the
    /// video track there and picks it up again on return.
    @ObservationIgnored private var suspendedTrack: String?

    func suspendVideo() {
        guard isLoaded, let mpv = handle, let track = string("vid"), track != "no" else { return }
        suspendedTrack = track
        mpv_set_property_string(mpv, "vid", "no")
    }

    func resumeVideo() {
        guard let track = suspendedTrack, let mpv = handle else { return }
        suspendedTrack = nil
        mpv_set_property_string(mpv, "vid", track)
    }

    // MARK: State

    private func poll() {
        guard let mpv = handle else { return }
        while let event = mpv_wait_event(mpv, 0), event.pointee.event_id != MPV_EVENT_NONE {
            switch event.pointee.event_id {
            case MPV_EVENT_FILE_LOADED:
                if let timing = loadTiming, !timing.fileLoaded {
                    PlaybackTiming.elapsed("mpv_file_loaded", since: timing.started)
                    loadTiming?.fileLoaded = true
                }
                isLoaded = true
                if let audio = pendingAudio {
                    pendingAudio = nil
                    command("audio-add", audio.absoluteString, "select")
                }
                readTracks()
                readChapters()
                Log.info("mpv loaded · \(Int(double("duration") ?? 0)) s · \(string("video-codec") ?? "-") · \(tracks.filter { $0.kind != .video }.count) audio/subtitle tracks", "mpv")
            case MPV_EVENT_PLAYBACK_RESTART:
                if let timing = loadTiming, timing.fileLoaded {
                    // mpv reports the start of playback, also after a seek. Take only the first
                    // restart, and distinguish video from audio-only. This is not display vsync.
                    let hasVideo = (double("video-out-params/w") ?? 0) > 0
                    PlaybackTiming.elapsed(hasVideo ? "mpv_first_video_playback_restart" : "mpv_first_playback_restart", since: timing.started)
                    loadTiming = nil
                }
            case MPV_EVENT_VIDEO_RECONFIG:
                logVideo()
            case MPV_EVENT_END_FILE:
                if let data = event.pointee.data {
                    let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                    if end.reason == MPV_END_FILE_REASON_ERROR {
                        if let timing = loadTiming {
                            PlaybackTiming.elapsed("mpv_startup_failed", since: timing.started)
                            loadTiming = nil
                        }
                        let message = String(cString: mpv_error_string(end.error))
                        failure = "This file could not be played (\(message))."
                        Log.error("mpv end with error: \(message)", "mpv")
                    }
                }
            case MPV_EVENT_LOG_MESSAGE:
                if let data = event.pointee.data {
                    let msg = data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                    let text = String(cString: msg.text).trimmingCharacters(in: .whitespacesAndNewlines)
                    // Messages can hold the stream URL; drop anything that looks like one.
                    if !text.contains("://"), text != lastLogText {
                        lastLogText = text
                        let line = "mpv \(String(cString: msg.prefix)): \(text)"
                        if msg.log_level.rawValue <= MPV_LOG_LEVEL_ERROR.rawValue { Log.error(line, "mpv") } else { Log.info(line, "mpv") }
                    }
                    if text.contains("hardware accelerator failed") || text.contains("invalid session") { hardwareDecoderFailed() }
                }
            default:
                break
            }
        }
        position = double("time-pos") ?? position
        duration = double("duration") ?? duration
        setPaused(flag("pause") ?? isPaused)
        let waitingForCache = flag("paused-for-cache") ?? false
        let buffering = waitingForCache || (!isLoaded && failure == nil)
        if buffering != isBuffering {
            isBuffering = buffering
            if isLoaded {
                Log.info(buffering ? "Playback waiting for network cache" : "Playback cache recovered", "mpv")
            }
        }
        reachedEnd = flag("eof-reached") ?? false
        readSubtitleCue()
        watchForStalledVideo()
        if reachedEnd, !endReported {
            endReported = true
            onEnd?()
        }
        #if os(iOS)
        renderer?.sync(position: position, rate: isPaused || isBuffering ? 0 : speed)
        #endif
    }

    private func readSubtitleCue() {
        guard let start = double("sub-start"), let end = double("sub-end") else {
            if subtitleCue != nil { subtitleCue = nil }
            return
        }
        guard subtitleCue?.start != start || subtitleCue?.end != end else { return }
        subtitleCue = SubtitleCue(start: start, end: end, text: string("sub-text") ?? "")
    }

    private func readTracks() {
        let count = Int(double("track-list/count") ?? 0)
        var found: [Track] = []
        for index in 0..<count {
            guard let type = string("track-list/\(index)/type"), let kind = Track.Kind(rawValue: type),
                  let id = Int(string("track-list/\(index)/id") ?? "") else { continue }
            let language = string("track-list/\(index)/lang").map(SubtitleTrack.languageName)
            let title = string("track-list/\(index)/title")
            let codec = string("track-list/\(index)/codec")?.uppercased()
            let name = [language, title, codec].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            found.append(Track(id: id, kind: kind, title: name.isEmpty ? "Track \(id)" : name,
                               selected: flag("track-list/\(index)/selected") ?? false,
                               language: string("track-list/\(index)/lang")))
        }
        tracks = found
    }

    private func readChapters() {
        let count = Int(double("chapter-list/count") ?? 0)
        chapters = (0..<count).compactMap { index in
            guard let time = double("chapter-list/\(index)/time") else { return nil }
            return Chapter(title: string("chapter-list/\(index)/title") ?? "Chapter \(index + 1)", time: time)
        }
    }

    // MARK: libmpv plumbing

    private func set(_ name: String, _ value: String) {
        guard let mpv = handle else { return }
        _ = mpv_set_option_string(mpv, name, value)
    }

    private func setFlag(_ name: String, _ value: Bool) {
        guard let mpv = handle else { return }
        var flag: Int32 = value ? 1 : 0
        _ = mpv_set_property(mpv, name, MPV_FORMAT_FLAG, &flag)
    }

    private func double(_ name: String) -> Double? {
        guard let mpv = handle else { return nil }
        var value = 0.0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    private func flag(_ name: String) -> Bool? {
        guard let mpv = handle else { return nil }
        var value: Int32 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &value) >= 0 ? value != 0 : nil
    }

    private func string(_ name: String) -> String? {
        guard let mpv = handle, let raw = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(raw) }
        return String(cString: raw)
    }

    private func command(_ args: String...) {
        guard let mpv = handle else { return }
        command(on: mpv, args)
    }

    private func command(on mpv: OpaquePointer, _ args: String...) { command(on: mpv, args) }

    private func command(on mpv: OpaquePointer, _ args: [String]) {
        var pointers: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) }
        pointers.append(nil)
        defer { pointers.forEach { $0.map { free(UnsafeMutablePointer(mutating: $0)) } } }
        let result = mpv_command(mpv, &pointers)
        if result < 0 { Log.error("mpv \(args.first ?? "") failed: \(String(cString: mpv_error_string(result)))", "mpv") }
    }
}

/// MoltenVK sometimes asks for a 1×1 drawable while the view is being laid out; ignoring that
/// avoids a black frame (the same workaround as MPVKit's sample app).
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if newValue.width > 1 && newValue.height > 1 { super.drawableSize = newValue } }
    }
}
