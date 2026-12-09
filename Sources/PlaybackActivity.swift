import ActivityKit
import Foundation

/// App-side Live Activity manager (batch 10). PlayerEngine calls
/// `sync(...)` only on discrete events — a new track finished loading,
/// play, pause (including the sleep-timer pause) — and `end()` when
/// playback stops for good (explicit stop, queue exhausted). Position
/// ticks never reach this controller: the widget animates progress
/// itself from the state's `updatedAt` snapshot, so updates stay rare.
///
/// Failure policy: everything here is best-effort. If Live Activities
/// are disabled for the app (or the entitlement is missing after
/// LcSign re-signing), every call silently no-ops and normal playback
/// plus the MPNowPlayingInfoCenter integration are unaffected.
@MainActor
final class PlaybackActivityController {
    static let shared = PlaybackActivityController()

    private var activity: Activity<PlaybackActivityAttributes>?
    private var currentTrackId: String?
    /// Set on the first sync after launch: activities left over from a
    /// previous process are stale (a restored session starts paused
    /// and has not played anything yet), so they are ended once.
    private var didReconcileStale = false
    /// Monotonic token so a slow request/update from an older event
    /// cannot resurrect state after a newer event superseded it.
    private var generation = 0

    private init() {}

    // MARK: Engine hooks

    /// Reflect the given playback snapshot in the Live Activity,
    /// starting a new activity when the track changed.
    func sync(track: Track?, isPlaying: Bool, position: TimeInterval,
              duration: TimeInterval, qualityRaw: String?) {
        guard let track else {
            end()
            return
        }
        reconcileStaleIfNeeded()
        let state = PlaybackActivityAttributes.ContentState(
            trackTitle: track.title,
            anchorName: track.artist,
            isPlaying: isPlaying,
            position: position.isFinite ? max(0, position) : 0,
            duration: duration.isFinite ? max(0, duration) : 0,
            updatedAt: Date(),
            qualityLabel: Self.qualityLabel(for: qualityRaw))
        let content = ActivityContent(state: state, staleDate: staleDate(for: state))

        if let activity, currentTrackId == track.id {
            generation += 1
            let gen = generation
            Task { [weak self] in
                guard self?.generation == gen else { return }
                await activity.update(content)
            }
            return
        }

        // Track changed (or first play): retire any previous activity
        // and start a fresh one — the attributes (album / cover) are
        // per-track constants.
        generation += 1
        let gen = generation
        let previous = activity
        activity = nil
        currentTrackId = track.id
        let attributes = PlaybackActivityAttributes(
            albumTitle: track.album,
            coverUrl: track.coverUrl?.absoluteString)
        Task { [weak self] in
            if let previous {
                await previous.end(nil, dismissalPolicy: .immediate)
            }
            guard self?.generation == gen else { return }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            do {
                let started = try Activity.request(
                    attributes: attributes, content: content, pushType: nil)
                guard self?.generation == gen else {
                    await started.end(nil, dismissalPolicy: .immediate)
                    return
                }
                self?.activity = started
            } catch {
                // Live Activities unavailable (disabled / entitlement):
                // stay silent by design.
            }
        }
    }

    /// End the activity. The card lingers 30 s after the final state so
    /// a just-finished queue does not vanish abruptly; an explicit new
    /// play replaces it immediately via sync().
    func end() {
        generation += 1
        guard let activity else {
            currentTrackId = nil
            return
        }
        self.activity = nil
        currentTrackId = nil
        // Ends only the captured (old) activity instance, so a newer
        // activity started by a later sync() is never affected.
        Task {
            await activity.end(
                nil, dismissalPolicy: .after(Date().addingTimeInterval(30)))
        }
    }

    // MARK: Helpers

    private func reconcileStaleIfNeeded() {
        guard !didReconcileStale else { return }
        didReconcileStale = true
        let stale = Activity<PlaybackActivityAttributes>.activities
        guard !stale.isEmpty else { return }
        Task {
            for staleActivity in stale {
                await staleActivity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// While playing with a known duration, mark the activity stale at
    /// the expected end of the track — if playback somehow continues
    /// past it without an update, the system dims the card instead of
    /// showing a progress bar running past 100%.
    private func staleDate(
        for state: PlaybackActivityAttributes.ContentState
    ) -> Date? {
        guard state.isPlaying, state.duration > 0 else { return nil }
        let remaining = max(0, state.duration - state.position)
        return state.updatedAt.addingTimeInterval(remaining + 60)
    }

    /// Same mapping as the player page's quality badge (batch 7).
    private static func qualityLabel(for raw: String?) -> String? {
        guard let raw else { return nil }
        if raw.hasSuffix("_128") { return "高品质" }
        if raw.hasSuffix("_64") { return "标准品质" }
        if raw.hasSuffix("_32") || raw.hasSuffix("_24") { return "流畅品质" }
        return nil
    }
}
