/// State shared by iOS's interruption/route callbacks and explicit transport controls.
/// No automatic restart after losing an audio route, a user's pause, or while background video is suspended.
public struct PlaybackSystemMediaPolicy: Sendable {
    public private(set) var isInterrupted = false
    private var resumeWhenAllowed = false
    private var routeLost = false
    public var mustStayPaused: Bool { isInterrupted || routeLost }

    public init() {}

    public mutating func interruptionBegan(wasPlaying: Bool) {
        guard !isInterrupted else { return }
        isInterrupted = true
        resumeWhenAllowed = wasPlaying && !routeLost
    }

    public mutating func interruptionEnded(shouldResume: Bool, canResume: Bool) -> Bool {
        guard isInterrupted else { return false }
        isInterrupted = false
        let resume = resumeWhenAllowed && shouldResume && canResume && !routeLost
        resumeWhenAllowed = false
        return resume
    }

    public mutating func routeDisconnected() {
        routeLost = true
        resumeWhenAllowed = false
    }

    public mutating func userPaused() {
        resumeWhenAllowed = false
    }

    public mutating func userPlayed() {
        routeLost = false
        resumeWhenAllowed = false
    }
}
