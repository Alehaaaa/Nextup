import Foundation

/// Calculations for temporarily raising rendered subtitles above player controls.
public enum PlayerChromeLayout {
    /// The timeline's top in the player's coordinate space translates to mpv's percent
    /// position. Invalid/unmeasured geometry means no override. Round down so the
    /// engine isn't asked to redraw for tiny fractional geometry changes.
    public static func subtitlePositionLimit(timelineTop: Double, playerHeight: Double, gap: Double = 8) -> Double? {
        guard timelineTop.isFinite, playerHeight.isFinite, gap.isFinite,
              playerHeight > 0, timelineTop > 0, timelineTop <= playerHeight, gap >= 0 else { return nil }
        return max(0, min(100, floor((timelineTop - gap) / playerHeight * 100)))
    }

    /// Keep a user's explicitly raised subtitle position and restore exactly their
    /// persisted placement as soon as the controls disappear.
    public static func subtitlePosition(preferred: Double, limit: Double?) -> Double {
        guard let limit, limit.isFinite else { return preferred }
        return min(preferred, max(0, min(100, limit)))
    }
}
