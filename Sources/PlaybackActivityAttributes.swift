import ActivityKit
import Foundation

/// Live Activity attributes for the playback activity (Dynamic Island +
/// lock-screen banner), batch 10. This file is compiled into BOTH the
/// app target and the XMGOActivityWidget extension target (see
/// project.yml) — it must stay free of app-only dependencies.
///
/// Progress model: the state snapshots position/duration at
/// `updatedAt`; the widget renders a self-animating timer-range
/// progress bar while `isPlaying` is true and a static bar when
/// paused, so the app only pushes an update on track changes and
/// play/pause transitions — never on position ticks.
struct PlaybackActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var trackTitle: String
        var anchorName: String
        var isPlaying: Bool
        /// Playback position in seconds as of `updatedAt`.
        var position: TimeInterval
        /// Total duration in seconds; 0 = unknown.
        var duration: TimeInterval
        var updatedAt: Date
        /// Display label for the resolved stream quality (e.g.
        /// "高品质"), mirroring the player page's badge mapping;
        /// nil until the current track's audio has been resolved.
        var qualityLabel: String?
    }

    /// Album the current track belongs to (static for the life of one
    /// activity; a new activity is started when the track changes).
    var albumTitle: String
    /// Cover URL as a plain string (kept Codable-simple); the widget
    /// loads it with AsyncImage and falls back to a placeholder.
    var coverUrl: String?
}
