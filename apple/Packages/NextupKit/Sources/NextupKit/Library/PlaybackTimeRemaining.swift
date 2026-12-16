import Foundation

public enum PlaybackTimeRemaining {
    public static func minutes(position: Double, duration: Double) -> Int? {
        guard position.isFinite, duration.isFinite, position >= 0, duration > position else { return nil }
        let minutes = ((duration - position) / 60).rounded(.up)
        guard let result = Int(exactly: minutes) else { return nil }
        return max(1, result)
    }

    public static func minutes(progress: Double, runtimeMinutes: Int?) -> Int? {
        guard progress.isFinite, (0..<1).contains(progress), let runtimeMinutes, runtimeMinutes > 0 else { return nil }
        let duration = Double(runtimeMinutes) * 60
        return minutes(position: progress * duration, duration: duration)
    }
}
