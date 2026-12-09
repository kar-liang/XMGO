import Foundation

// MARK: - History progress sink (batch 5b: ProgressSink wiring)
//
// The real ProgressSink PlayerEngine was left with in batch 4: forwards
// playback events to XmlyHistory.sync so the official history / resume
// point follows this app. Throttling per the batch plan — report on
// track start, on pause, on finish, and during playback at most every
// 30 s or whenever the minute mark changes (the engine itself already
// coalesces progress callbacks to 15 s). All failures are swallowed:
// a sync problem must never disturb playback. Anonymous sessions are
// skipped (history is an account feature; sync would throw anyway).
//
// Batch 19: every report also marks the LibraryStore's history
// segment dirty — a sync means the official history just gained a
// record or a newer position, so the 我的-历史 list may be stale.
// LibraryView revalidates it silently on its next appearance.

final class HistoryProgressSink: ProgressSink, @unchecked Sendable {
    private let services: AppServices
    private let lock = NSLock()
    private var startedAtMs: [String: Int] = [:]
    private var lastReportAt: [String: Date] = [:]
    private var lastMinute: [String: Int] = [:]

    init(services: AppServices) {
        self.services = services
    }

    func playbackStarted(track: Track, position: TimeInterval) {
        let now = Date()
        lock.lock()
        startedAtMs[track.id] = Int(now.timeIntervalSince1970 * 1000)
        lastReportAt[track.id] = now
        lastMinute[track.id] = Int(position) / 60
        lock.unlock()
        report(track: track, position: position)
    }

    func playbackProgress(track: Track, position: TimeInterval, duration: TimeInterval) {
        let now = Date()
        let minute = Int(position) / 60
        lock.lock()
        let last = lastReportAt[track.id] ?? .distantPast
        let due = now.timeIntervalSince(last) >= 30 || lastMinute[track.id] != minute
        if due {
            lastReportAt[track.id] = now
            lastMinute[track.id] = minute
        }
        lock.unlock()
        if due { report(track: track, position: position) }
    }

    func playbackPaused(track: Track, position: TimeInterval) {
        lock.lock()
        lastReportAt[track.id] = Date()
        lock.unlock()
        report(track: track, position: position)
    }

    func playbackFinished(track: Track) {
        report(track: track, position: track.duration)
    }

    private func report(track: Track, position: TimeInterval) {
        let started: Int
        lock.lock()
        started = startedAtMs[track.id]
            ?? Int(Date().timeIntervalSince1970 * 1000) - Int(max(0, position) * 1000)
        lock.unlock()
        let ended = Int(Date().timeIntervalSince1970 * 1000)
        let services = self.services
        Task {
            let loggedIn = await MainActor.run { services.isLoggedIn }
            guard loggedIn else { return }
            await MainActor.run { services.library.markHistoryDirty() }
            let history = await MainActor.run { try? services.history() }
            guard let history else { return }
            try? await history.sync(
                track: track, position: position,
                startedAtMs: min(started, ended), endedAtMs: ended)
        }
    }
}
