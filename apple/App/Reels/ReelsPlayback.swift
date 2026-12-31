import AVKit
import SwiftUI
import Observation

/// One native AVPlayer throughout the feed. Adjacent pages are artwork only.
@MainActor
@Observable
final class ReelsPlayback {
    let player = AVPlayer()
    private(set) var currentID: String?
    private(set) var ready = false
    private(set) var waiting = false
    private(set) var userPaused = false
    private(set) var boosted = false
    private(set) var duration: Double = 0
    private(set) var elapsed: Double = 0
    private(set) var failed = false

    @ObservationIgnored private var currentAsset: AVAsset?
    @ObservationIgnored private var startupTimeout: Task<Void, Never>?
    @ObservationIgnored private var audioActivated = false
    @ObservationIgnored private var pauseRequestedID: String?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failureObserver: NSObjectProtocol?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var playerObservation: NSKeyValueObservation?
    @ObservationIgnored private var failureHandler: (() -> Void)?
    @ObservationIgnored private var seekRevision = 0
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var scrubbing = false

    init() {
        player.actionAtItemEnd = .none
        player.automaticallyWaitsToMinimizeStalling = true
    }

    /// Keep a page's pause intent when its metadata/artwork changes. Only selecting a
    /// genuinely different clip begins automatic playback.
    func activate(id: String, asset: AVAsset, muted: Bool, onFailure: @escaping () -> Void) {
        if currentID == id, currentAsset === asset {
            player.isMuted = muted
            return
        }
        let preservePause = (currentID == id && userPaused) || pauseRequestedID == id
        if pauseRequestedID != id { pauseRequestedID = nil }
        clearObservers()
        let generation = self.generation
        player.pause()
        currentID = id
        currentAsset = asset
        ready = false
        waiting = true
        failed = false
        userPaused = preservePause
        boosted = false
        duration = 0
        elapsed = 0
        scrubbing = false
        failureHandler = onFailure
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 3
        player.replaceCurrentItem(with: item)
        player.isMuted = muted
        activateAudio()

        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentID == id, self.generation == generation, self.player.currentItem === observed else { return }
                if observed.status == .failed {
                    self.fail(id: id)
                } else if observed.status == .readyToPlay {
                    self.refreshClock()
                }
            }
        }
        playerObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentID == id, self.generation == generation else { return }
                self.waiting = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate && !self.userPaused
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
                                                      queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentID == id, self.generation == generation, !self.scrubbing else { return }
                self.refreshClock()
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                               object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentID == id, self.generation == generation, !self.userPaused, !self.scrubbing else { return }
                self.player.seek(to: .zero)
                self.elapsed = 0
                self.player.rate = self.boosted ? 2 : 1
            }
        }
        failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
                                                                   object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                self.fail(id: id)
            }
        }
        if !preservePause {
            player.play()
            watchStartup(id: id)
        }
    }

    func frameReady(_ visible: Bool, id: String, asset: AVAsset) {
        guard currentID == id, currentAsset === asset else { return }
        ready = visible
        if visible { startupTimeout?.cancel(); startupTimeout = nil }
    }

    private func watchStartup(id: String) {
        startupTimeout?.cancel()
        let generation = self.generation
        startupTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(18))
            guard !Task.isCancelled, let self, self.currentID == id, self.generation == generation,
                  !self.ready, !self.userPaused else { return }
            self.fail(id: id)
        }
    }

    private func activateAudio(force: Bool = false) {
        #if os(iOS)
        guard force || !audioActivated else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
            audioActivated = true
        } catch { audioActivated = false }
        #endif
    }

    func setMuted(_ muted: Bool) { player.isMuted = muted }

    func toggle(id: String) {
        guard currentID == id, !failed else { return }
        if userPaused || player.timeControlStatus == .paused {
            userPaused = false
            pauseRequestedID = nil
            activateAudio(force: true)
            if duration > 0, elapsed >= duration - 0.2 { player.seek(to: .zero); elapsed = 0 }
            player.play()
            if !ready { watchStartup(id: id) }
        } else {
            pause()
        }
    }

    /// No unsolicited resume after external interruption or headphone removal.
    func pause(requestedID: String? = nil) {
        pauseRequestedID = requestedID ?? currentID
        guard currentID != nil else { return }
        userPaused = true
        boosted = false
        waiting = false
        startupTimeout?.cancel()
        startupTimeout = nil
        player.pause()
    }

    func boost(_ enabled: Bool, id: String) {
        guard currentID == id else { return }
        boosted = enabled && !userPaused && !failed
        if !userPaused { player.rate = boosted ? 2 : 1 }
    }

    func scrub(to seconds: Double, id: String) {
        guard currentID == id, duration > 0 else { return }
        elapsed = min(max(seconds, 0), duration)
    }

    func editScrub(_ editing: Bool, id: String) {
        guard currentID == id, duration > 0 else { return }
        if editing {
            scrubbing = true
            seekRevision += 1
            boosted = false
            player.pause()
        } else {
            seekRevision += 1
            let revision = seekRevision
            let time = CMTime(seconds: elapsed, preferredTimescale: 600)
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                Task { @MainActor [weak self] in
                    guard let self, self.currentID == id, self.seekRevision == revision else { return }
                    self.scrubbing = false
                    if finished, !self.userPaused { self.player.play() }
                }
            }
        }
    }

    /// An outgoing page must not pause a different item which just became active.
    func deactivate(id: String) {
        guard currentID == id else { return }
        clear()
    }

    func endSession() {
        clear()
        // The global audio session may already belong to the full-screen movie player.
        // Do not deactivate it underneath that player; reacquire on the next Clips visit.
        audioActivated = false
    }

    func clear() {
        player.pause()
        clearObservers()
        player.replaceCurrentItem(with: nil)
        currentID = nil
        currentAsset = nil
        ready = false
        waiting = false
        userPaused = false
        boosted = false
        failed = false
        duration = 0
        elapsed = 0
        scrubbing = false
        failureHandler = nil
    }

    private func refreshClock() {
        let now = player.currentTime().seconds
        if now.isFinite, now >= 0 { elapsed = now }
        if let total = player.currentItem?.duration.seconds, total.isFinite, total > 0 { duration = total }
    }

    private func fail(id: String) {
        guard currentID == id, !failed else { return }
        failed = true
        ready = false
        waiting = false
        player.pause()
        failureHandler?()
    }

    private func clearObservers() {
        generation = UUID()
        startupTimeout?.cancel()
        startupTimeout = nil
        seekRevision += 1
        statusObservation = nil
        playerObservation = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        endObserver = nil
        failureObserver = nil
    }
}
