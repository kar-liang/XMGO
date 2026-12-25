import AVFoundation
import Foundation
import Observation
import UIKit

/// Playback engine ported from upstream `lib/services/player_service.dart`
/// (4308 lines) + the runtime half of `lib/services/playback_policy.dart`,
/// with the audio-session behaviour of `ios/Runner/IosAudio.swift`
/// (juzinailao/XMGO @ 3a28338, AGPL-3.0-or-later). Target was ~700 lines:
/// most of the Dart file is Flutter/audio_service bridge state machinery
/// that a native AVPlayer does not need.
///
/// What is ported (semantics, not the bridge):
/// - Queue playback over an in-memory PlaybackQueue (defined below; the
///   checklist assigns it to this file — batch 2's Models.swift did not
///   port upstream's PlaybackQueue class).
/// - Skip intro/outro via PlaybackPolicy: applied on track start and when
///   settings change mid-track, disabled for the rest of a track after
///   any manual seek, and suppressed when intro+outro >= duration.
/// - Local resume: a stored position at/past the (outro-adjusted) end
///   restarts the track at 0; resume < intro starts at the intro.
/// - End-of-track order: sleep-timer consumption first, then sequential
///   advance, else pause at the end ("已听到最新一集" at queue end).
///   Batch 11 removed every loop mode (single / list / shuffle) by user
///   decision — this is an audiobook player: fixed sequential playback,
///   auto-advance always on, stop at the queue end. Manual next still
///   honours an elapsed countdown sleep before advancing (upstream
///   next() behaviour).
/// - Audio session per IosAudio.swift: .playback/.spokenAudio, activated
///   when playback actually starts, deactivated on pause with
///   .notifyOthersOnDeactivation; interruption-began pauses and drops
///   session ownership, interruption-ended resumes only when the system
///   says shouldResume; route-change oldDeviceUnavailable pauses.
///
/// Deliberate deviations from upstream:
/// - Direct remote streaming: upstream's iOS side only ever plays local
///   files produced by its media pipeline (download/precache); this
///   rewrite streams the resolved URL directly (pipeline dropped by
///   design). Audio URLs come exclusively from XmlyClient.resolve().
/// - No cross-page album fetching at queue boundaries: upstream loads
///   the adjacent album catalogue page when next/previous runs off the
///   loaded queue (and loads the *whole* album for shuffle/list-loop).
///   Here the queue is exactly what the caller passed; boundary fetch
///   belongs to the album-page batch, which owns catalogue paging.
/// - No prefetch of the next track's URL (upstream _prefetchNext) and no
///   final-URI tightening via ResolvedAudio.rememberFinalUri (the batch-2
///   client already dropped the media probe those fed on).
/// - Queue/session restore is lighter: the last queue + cursor persist
///   and restore paused (item loads lazily on play), without upstream's
///   repair/journal machinery.
/// - Speed changes from the player used to write the *global*
///   setting; batch 18 made them per-album (see setSpeed) — the
///   global value remains as the default for untuned albums.

// MARK: - Progress sink (official sync deferred)

/// Receives playback progress events for official-history sync.
///
/// Upstream reports progress to the official service through
/// official_progress.dart (468 lines) and keeps a listening ledger for
/// quota accounting. The ledger is dropped with the quota system, and
/// the official sync port is deferred to a later batch — this protocol
/// is the seam it will plug into. THIS BATCH: only NullProgressSink is
/// wired; local resume (UserDefaults, below) is the source of truth and
/// is fully functional without any sink.
protocol ProgressSink: AnyObject {
    func playbackStarted(track: Track, position: TimeInterval)
    func playbackProgress(track: Track, position: TimeInterval, duration: TimeInterval)
    func playbackPaused(track: Track, position: TimeInterval)
    func playbackFinished(track: Track)
}

final class NullProgressSink: ProgressSink {
    func playbackStarted(track: Track, position: TimeInterval) {}
    func playbackProgress(track: Track, position: TimeInterval, duration: TimeInterval) {}
    func playbackPaused(track: Track, position: TimeInterval) {}
    func playbackFinished(track: Track) {}
}

// MARK: - PlaybackQueue (upstream xmly_models.dart, simplified)

/// In-memory playback queue. Upstream's version additionally carries
/// album paging state (albumPage/albumTotal/albumPageSize) and per-track
/// account identities for its cross-page tail loading and multi-account
/// admission; both are dropped here (see header deviations), leaving the
/// tracks + cursor + source identity the engine actually uses.
struct PlaybackQueue: Codable, Equatable {
    var tracks: [Track] = []
    var cursor: Int = -1
    var sourceAlbumId: String = ""
    /// "album" | "updates" | "custom" (upstream source values).
    var source: String = "custom"

    var current: Track? {
        tracks.indices.contains(cursor) ? tracks[cursor] : nil
    }
    var isEmpty: Bool { tracks.isEmpty }
}

// MARK: - PlaybackPolicy (runtime half of playback_policy.dart)

/// Per-track playback decisions: skip intro/outro, resume placement and
/// sleep-timer arming/polling. Faithful port of upstream `PlaybackPolicy`
/// with the sleep *action* collapsed to a Bool (the only action this
/// rewrite supports is pause; see SleepRequest). The cloud-resume rule
/// (resume > 95% of the adjusted end restarts) is not ported — local
/// resume only, matching the deferred official sync.
final class PlaybackPolicy {
    private(set) var settings: PlaybackSettings
    private var duration: Double = 0
    private var started = false
    private var manual = false
    private var finished = false

    private(set) var sleepRequest: SleepRequest?
    private(set) var sleepDeadline: Date?
    private(set) var sleepWaitingForEnd = false

    init(settings: PlaybackSettings) {
        self.settings = settings
    }

    var warning: String? {
        duration > 0
            && Double(settings.skipIntroSeconds + settings.skipOutroSeconds) >= duration
            ? "片头和片尾合计不小于本集时长，已关闭本集自动跳过"
            : nil
    }

    private var canSkip: Bool { !manual && duration > 0 && warning == nil }

    /// Batch 61: where observe() will finish this track — the
    /// physical end, or the outro threshold when skipping applies.
    /// The late-prefetch gate measures its remaining time to here
    /// so it agrees with the finish condition exactly (including
    /// the manual-seek suppression of outro skipping).
    var effectiveEnd: Double {
        duration - (canSkip ? Double(settings.skipOutroSeconds) : 0)
    }

    /// Begins a track; returns the position playback should start from.
    @discardableResult
    func start(duration rawDuration: Double, resumePosition: Double,
               settings newSettings: PlaybackSettings, manualReplay: Bool) -> Double {
        settings = newSettings
        duration = Self.knownDuration(rawDuration)
        started = true
        manual = manualReplay
        finished = false
        var resume = clamp(resumePosition)
        let end = duration - (canSkip ? Double(settings.skipOutroSeconds) : 0)
        if !manualReplay && end > 0 && resume >= end {
            resume = 0
        }
        return canSkip && resume < Double(settings.skipIntroSeconds)
            ? Double(settings.skipIntroSeconds)
            : resume
    }

    func updateSettings(_ newSettings: PlaybackSettings) {
        settings = newSettings
    }

    /// When settings change mid-track, an un-listened intro may advance —
    /// never past a position the listener deliberately chose.
    func introSeekPosition(_ position: Double) -> Double? {
        guard started, !finished, canSkip, position.isFinite, position >= 0,
              position < Double(settings.skipIntroSeconds) else { return nil }
        return Double(settings.skipIntroSeconds)
    }

    /// Returns true exactly once per track, when it completes — by the
    /// physical end event, by reaching the end, or by crossing the outro
    /// threshold (upstream observe()).
    func observe(position: Double, duration newDuration: Double? = nil,
                 completed: Bool = false) -> Bool {
        guard started else { return false }
        if let newDuration { duration = Self.knownDuration(newDuration) }
        if finished { return false }
        let atEnd = position.isFinite && duration > 0 && position >= duration
        let atOutro = canSkip && settings.skipOutroSeconds > 0
            && position.isFinite
            && position >= duration - Double(settings.skipOutroSeconds)
        guard completed || atEnd || atOutro else { return false }
        finished = true
        return true
    }

    @discardableResult
    func manualSeek(_ position: Double) -> Double {
        manual = true
        return clamp(position)
    }

    // MARK: Sleep (upstream armSleep / pollSleep / onChapterEnd)

    func armSleep(_ request: SleepRequest) {
        sleepRequest = request
        sleepWaitingForEnd = false
        sleepDeadline = request.mode == .afterDuration
            ? Date().addingTimeInterval(TimeInterval(request.minutes * 60))
            : nil
    }

    func cancelSleep() {
        sleepRequest = nil
        sleepDeadline = nil
        sleepWaitingForEnd = false
    }

    var sleepRemaining: TimeInterval? {
        guard let sleepDeadline else { return nil }
        return max(0, sleepDeadline.timeIntervalSinceNow)
    }

    private func consumeSleep() -> Bool {
        guard sleepRequest != nil else { return false }
        cancelSleep()
        return true
    }

    /// True when a countdown sleep should fire now.
    func pollSleep() -> Bool {
        guard let request = sleepRequest, request.mode == .afterDuration,
              let sleepDeadline, Date() >= sleepDeadline else { return false }
        if request.waitForEnd {
            sleepWaitingForEnd = true
            return false
        }
        return consumeSleep()
    }

    /// True when the sleep should fire because a track just ended.
    func onChapterEnd() -> Bool {
        guard let request = sleepRequest else { return false }
        if request.mode == .endOfTrack { return consumeSleep() }
        if sleepWaitingForEnd
            || (sleepDeadline.map { Date() >= $0 } ?? false) {
            return consumeSleep()
        }
        return false
    }

    private static func knownDuration(_ value: Double) -> Double {
        value.isFinite && value > 0 ? value : 0
    }

    private func clamp(_ position: Double) -> Double {
        if !position.isFinite || position < 0 { return 0 }
        return duration > 0 && position > duration ? duration : position
    }
}

// MARK: - PlayerEngine

enum PlayerState: Equatable {
    case idle, loading, playing, paused, ended, failed
}

@MainActor
@Observable
final class PlayerEngine {
    // Observable state (UI + MiniPlayer + NowPlaying read these).
    private(set) var queue = PlaybackQueue()
    private(set) var state: PlayerState = .idle
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var effectiveSpeed: Double = 1
    private(set) var statusMessage: String?
    private(set) var errorMessage: String?
    private(set) var sleepRequest: SleepRequest?
    private(set) var sleepWaitingForEnd = false
    private(set) var sleepRemaining: TimeInterval?
    /// Batch 7, pure addition (no behaviour change): the resolved
    /// stream's actual quality (e.g. "m4a_128") of the current track,
    /// for the player's quality badge. Nil until the current track's
    /// audio has been resolved; reset on every new load.
    private(set) var currentQuality: String?
    /// Batch 11: quality tiers the current track's play-info actually
    /// offers (raw names, best first). Fetched lazily when the quality
    /// panel opens — resolve itself only ever returns the chosen tier.
    private(set) var availableQualities: [String] = []

    var currentTrack: Track? { queue.current }
    var hasCurrentTrack: Bool { currentTrack != nil }

    // Dependencies.
    @ObservationIgnored private let clientProvider: () throws -> XmlyClient
    @ObservationIgnored private var client: XmlyClient?
    @ObservationIgnored let settings: PlaybackSettingsStore
    @ObservationIgnored private let sink: ProgressSink
    /// Optional album skip-recommendation source (interface only this
    /// batch; see PlaybackSettings.swift). Nil = no recommendations.
    @ObservationIgnored var skipRecommendationProvider: SkipRecommendationProviding?

    /// Queue cross-page completion (batch 5b addition): when playback
    /// reaches the end of the loaded queue, the engine asks this closure
    /// for the next page of tracks (owned by AlbumView's pager). Returning
    /// nil/empty means the catalogue is exhausted and the engine falls
    /// back to its normal end-of-queue behaviour. Cleared whenever a new
    /// queue is started via play(tracks:...) — the caller that owns the
    /// catalogue re-installs it right after starting playback.
    @ObservationIgnored var queueExtender: (@MainActor () async -> [Track]?)?
    @ObservationIgnored private var queueExtensionInFlight = false

    /// Batch 31: the preloaded next episode — the resolved audio and
    /// its prepared AVPlayerItem for the track right after the
    /// cursor, built while the current track plays. loadCurrent
    /// consumes it (skipping the resolve round-trip) when the advance
    /// lands on that track at the same quality; anything else
    /// discards it. Only ever the immediate next track.
    @ObservationIgnored private var prefetched: PrefetchedItem?

    /// Batch 61: track id whose prefetch resolve is currently in
    /// flight, if any. maybePrefetchNext is called from the 0.5s
    /// tick, so without this marker every tick near the end of a
    /// track would spawn a duplicate resolve until the first one
    /// lands in `prefetched`.
    @ObservationIgnored private var prefetchInFlightTrackId: String?

    private struct PrefetchedItem {
        let trackId: String
        let quality: String?
        let audio: ResolvedAudio
        let item: AVPlayerItem
        /// Batch 59: when the URL was resolved. Signed CDN
        /// URLs age out; a prefetch built 8 minutes before
        /// the advance timed out on device (2026-12-15
        /// 08:21, NSURLError -1001) instead of playing.
        let resolvedAt: Date
    }

    // Playback internals.
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private let policy: PlaybackPolicy
    @ObservationIgnored private let nowPlaying = NowPlayingController()
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var wantsPlayback = false
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var sessionActive = false
    @ObservationIgnored private var needsLoad = false
    @ObservationIgnored private var pendingStart: TimeInterval?
    /// Batch 41: track id consuming stale-URL re-resolve
    /// retries (see itemStatusChanged). Batch 70: up to
    /// three attempts per track with backoff — 2026-12-24
    /// evening cellular path to the media CDN kept timing
    /// out (-1001) for minutes while the API stayed fine,
    /// and the single retry was not enough. Reset whenever
    /// a new play or track switch begins, and on a
    /// successful readyToPlay, so each load gets a fresh
    /// budget.
    @ObservationIgnored private var staleRetryTrackId: String?
    @ObservationIgnored private var staleRetryCount = 0
    @ObservationIgnored private var staleRetryTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var sessionTokens: [NSObjectProtocol] = []

    // Local resume store: track number -> seconds (JSON in UserDefaults).
    @ObservationIgnored private var progressStore: [String: Double] = [:]
    @ObservationIgnored private var lastProgressSave = Date.distantPast
    @ObservationIgnored private var lastSinkReport = Date.distantPast
    @ObservationIgnored private let defaults: UserDefaults

    private static let progressKey = "xmgo.playback.progress.v1"
    private static let sessionKey = "xmgo.playback.session.v1"

    init(clientProvider: @escaping () throws -> XmlyClient,
         settings: PlaybackSettingsStore,
         sink: ProgressSink = NullProgressSink(),
         defaults: UserDefaults = .standard) {
        self.clientProvider = clientProvider
        self.settings = settings
        self.sink = sink
        self.defaults = defaults
        self.policy = PlaybackPolicy(settings: settings.global)
        self.effectiveSpeed = settings.global.speed
        if let data = defaults.data(forKey: Self.progressKey),
           let stored = try? JSONDecoder().decode([String: Double].self, from: data) {
            progressStore = stored
        }
        configurePlayer()
        configureRemoteCommands()
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        statusObservation?.invalidate()
        timeControlObservation?.invalidate()
        for token in itemTokens + sessionTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: Setup

    private func configurePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.tick() }
        }
        timeControlObservation = player.observe(
            \.timeControlStatus, options: [.new]
        ) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                MainActor.assumeIsolated { self.syncPlayState() }
            }
        }
        let center = NotificationCenter.default
        sessionTokens.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main
        ) { [weak self] notice in
            guard let self else { return }
            MainActor.assumeIsolated { self.handleInterruption(notice) }
        })
        sessionTokens.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main
        ) { [weak self] notice in
            guard let self else { return }
            MainActor.assumeIsolated { self.handleRouteChange(notice) }
        })
        // Batch 22 (item 4): the session is no longer dropped on
        // pause (the MPVolumeView-backed slider only writes while
        // the session is active), so it is yielded here instead —
        // when the app leaves the foreground while paused.
        // Playing is unaffected: deactivateSessionIfPaused is a
        // no-op while wantsPlayback is set, so background audio
        // keeps running. Locking the device backgrounds the app,
        // so a sleep-timer pause is yielded at lock too.
        sessionTokens.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.deactivateSessionIfPaused() }
        })
    }

    private func configureRemoteCommands() {
        nowPlaying.onPlay = { [weak self] in self?.play() }
        nowPlaying.onPause = { [weak self] in self?.pause() }
        nowPlaying.onTogglePlayPause = { [weak self] in self?.togglePlayPause() }
        nowPlaying.onNextTrack = { [weak self] in self?.next() }
        nowPlaying.onPreviousTrack = { [weak self] in self?.previous() }
        nowPlaying.onSeek = { [weak self] position in self?.seek(to: position) }
        nowPlaying.onRateChange = { [weak self] rate in self?.setSpeed(rate) }
        nowPlaying.configure()
    }

    // MARK: Queue entry points

    /// Starts a new queue (album / updates / custom list) at startIndex.
    func play(tracks: [Track], startIndex: Int = 0,
              sourceAlbumId: String = "", source: String? = nil) {
        guard !tracks.isEmpty else { return }
        queueExtender = nil
        resetStaleRetry()
        saveProgressForCurrent()
        let clampedIndex = min(max(startIndex, 0), tracks.count - 1)
        queue = PlaybackQueue(
            tracks: Array(tracks.prefix(xmlyMaxQueueTracks)),
            cursor: clampedIndex,
            sourceAlbumId: sourceAlbumId,
            source: source ?? (sourceAlbumId.isEmpty ? "custom" : "album"))
        persistSession()
        // Batch 33: playback log, node 1 — a user-initiated play
        // starts here (cold-start restore goes through
        // restoreLastSession instead, so it is not logged as a play).
        // currentTrack is bounds-checked (PlaybackQueue.current);
        // do not index queue.tracks directly here.
        if let first = currentTrack {
            AppLog.info(.playback, "开始播放 \(trackLabel(first))")
        }
        loadCurrent(autoplay: true, startPosition: nil, manualReplay: false)
    }

    /// Short label for the log: album + episode title + numeric id.
    /// The id is the plain catalogue number, never a URL.
    private func trackLabel(_ track: Track) -> String {
        let title = track.album.isEmpty
            ? "《\(track.title)》"
            : "《\(track.album)》-《\(track.title)》"
        return "\(title)(id=\(track.number))"
    }

    /// Plays a single track as a one-item custom queue.
    func play(track: Track) {
        play(tracks: [track], startIndex: 0)
    }

    func playQueueItem(_ index: Int) {
        guard queue.tracks.indices.contains(index) else { return }
        if index == queue.cursor {
            if needsLoad {
                loadCurrent(autoplay: true, startPosition: nil, manualReplay: false)
            } else {
                play()
            }
            return
        }
        selectIndex(index)
    }

    /// Inserts a track right after the current one (upstream playNext).
    func playNext(_ track: Track) {
        if queue.isEmpty {
            play(tracks: [track], startIndex: 0)
            return
        }
        if let existing = queue.tracks.firstIndex(where: { $0.id == track.id }) {
            if existing == queue.cursor { return }
            queue.tracks.remove(at: existing)
            if existing < queue.cursor { queue.cursor -= 1 }
        }
        queue.tracks.insert(track, at: queue.cursor + 1)
        persistSession()
        // Batch 31: the insert changes what "next" is — drop any
        // prefetched item for the old next track.
        discardPrefetch()
    }

    /// Appends a track to the queue (upstream addToQueue).
    func appendToQueue(_ track: Track) {
        if queue.isEmpty {
            queue = PlaybackQueue(tracks: [track], cursor: 0)
            persistSession()
            loadCurrent(autoplay: false, startPosition: nil, manualReplay: false)
            return
        }
        guard !queue.tracks.contains(where: { $0.id == track.id }) else { return }
        queue.tracks.append(track)
        persistSession()
        // Batch 31: appending at the end can create a next track
        // where there was none — start a prefetch for it.
        maybePrefetchNext()
    }

    func removeFromQueue(at index: Int) {
        guard queue.tracks.indices.contains(index) else { return }
        // Batch 31: indices shift, so the prefetched "next" may no
        // longer be next.
        discardPrefetch()
        let removingCurrent = index == queue.cursor
        if removingCurrent { saveProgressForCurrent() }
        queue.tracks.remove(at: index)
        if queue.tracks.isEmpty {
            stop()
            return
        }
        if index < queue.cursor {
            queue.cursor -= 1
        } else if removingCurrent {
            epoch += 1
            player.pause()
            player.replaceCurrentItem(with: nil)
            queue.cursor = min(index, queue.tracks.count - 1)
            loadCurrent(autoplay: wantsPlayback,
                        startPosition: nil, manualReplay: false)
        }
        persistSession()
    }

    /// Clears playback and the queue entirely.
    func stop() {
        epoch += 1
        wantsPlayback = false
        resetStaleRetry()
        discardPrefetch()
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = PlaybackQueue()
        state = .idle
        isPlaying = false
        isBuffering = false
        position = 0
        duration = 0
        statusMessage = nil
        errorMessage = nil
        cancelSleep()
        nowPlaying.clear()
        defaults.removeObject(forKey: Self.sessionKey)
    }

    // MARK: Transport

    func togglePlayPause() {
        if wantsPlayback { pause() } else { play() }
    }

    func play() {
        guard currentTrack != nil else { return }
        if needsLoad {
            loadCurrent(autoplay: true, startPosition: nil, manualReplay: false)
            return
        }
        wantsPlayback = true
        activateSessionAndPlay()
    }

    func pause() {
        wantsPlayback = false
        resetStaleRetry()
        player.pause()
        // Batch 22 (item 4): do NOT drop the audio session here.
        // The volume slider writes through a hidden MPVolumeView
        // UISlider, which only takes effect while the session is
        // active — deactivating on pause made the slider dead until
        // the next play, and KVO snapped it back to the unchanged
        // system volume. The session is yielded later instead: when
        // the player page disappears or the app backgrounds (see
        // deactivateSessionIfPaused).
        if state == .playing || state == .loading { state = .paused }
        isPlaying = false
        saveProgressForCurrent(force: true)
        if let track = currentTrack {
            sink.playbackPaused(track: track, position: position)
        }
        updateNowPlaying()
    }

    func next() {
        guard currentTrack != nil else { return }
        // Upstream: an elapsed countdown sleep pre-empts a manual next.
        if policy.pollSleep() {
            fireSleep()
            return
        }
        // Batch 11: fixed sequential advance (no loop modes remain).
        if !advanceSequential() {
            if queueExtender != nil {
                extendQueueAtBoundary(fromFinish: false)
                return
            }
            wantsPlayback = false
            player.pause()
            state = .paused
            statusMessage = "已听到最新一集"
            updateNowPlaying()
        }
    }

    func previous() {
        guard currentTrack != nil else { return }
        if queue.cursor > 0 {
            selectIndex(queue.cursor - 1)
        } else {
            replay()
        }
    }

    /// Restarts the current track from the true beginning (a deliberate
    /// replay never re-applies the intro skip).
    func replay() {
        guard currentTrack != nil else { return }
        loadCurrent(autoplay: true, startPosition: 0, manualReplay: true)
    }

    func retry() {
        guard currentTrack != nil else { return }
        loadCurrent(autoplay: true, startPosition: position, manualReplay: true)
    }

    func seek(to seconds: Double) {
        guard currentTrack != nil, seconds.isFinite else { return }
        let target = policy.manualSeek(seconds)
        position = target
        if needsLoad {
            // Restored session: remember where to start when it loads.
            if let number = currentTrack?.number {
                saveProgress(trackId: number, position: target, force: true)
            }
            return
        }
        if player.currentItem?.status == .readyToPlay {
            seekInternal(to: target, thenPlay: wantsPlayback)
        } else {
            pendingStart = target
        }
        updateNowPlaying()
    }

    // Batch 11: the 15-second skipForward / skipBackward transport
    // actions were removed with the feature itself (user decision);
    // seek(to:) remains for the progress bar and remote commands.

    // MARK: Speed

    /// The album the player's speed control applies to; nil when the
    /// current queue has no album context (single tracks, restored
    /// queues without a source album) — the panel then edits the
    /// global default instead.
    var speedAlbumId: String? {
        currentAlbumId.isEmpty ? nil : currentAlbumId
    }

    /// True when the current album carries its own stored speed (as
    /// opposed to inheriting the global default).
    var hasAlbumSpeed: Bool {
        guard let albumId = speedAlbumId else { return false }
        return settings.overrides(forAlbum: albumId)?.speed != nil
    }

    /// Batch 18: a speed change in the player is remembered for the
    /// current album only (the user's call: no single global speed).
    /// Applying the new value to the live player is unchanged. The
    /// effective-speed refresh below already resolves through
    /// `currentSettings`, so switching albums in `loadCurrent` picks
    /// up that album's own speed automatically.
    func setSpeed(_ value: Double) {
        settings.setSpeed(value, forAlbum: speedAlbumId)
        refreshEffectiveSpeed()
        if isPlaying {
            player.rate = Float(effectiveSpeed)
        }
        updateNowPlaying()
    }

    // MARK: Quality (batch 11)

    /// Fetches the tiers the current track actually offers (for the
    /// quality panel). Silent on failure: the panel then only offers
    /// the automatic choice plus the tier already playing.
    func refreshAvailableQualities() {
        guard let track = currentTrack else { return }
        let number = track.number
        Task { [weak self] in
            guard let self, let client = try? self.resolveClient(),
                  let qualities = try? await client.availableQualities(trackId: number),
                  self.currentTrack?.number == number else { return }
            self.availableQualities = qualities
        }
    }

    /// Persists a new quality preference (nil = automatic) and, when a
    /// track is loaded, re-resolves it at the current position so the
    /// switch is audible immediately. manualReplay keeps the policy
    /// from re-applying the intro skip or the resume-at-end restart:
    /// playback resumes at exactly the captured position.
    func setPreferredQuality(_ quality: String?) {
        settings.updateGlobal { $0.preferredQuality = quality }
        guard currentTrack != nil, !needsLoad else { return }
        loadCurrent(autoplay: wantsPlayback, startPosition: position,
                    manualReplay: true)
    }

    // MARK: Sleep timer

    func setSleep(_ request: SleepRequest) {
        let request = request.clamped()
        settings.setSleepPreset(request)
        policy.armSleep(request)
        sleepRequest = policy.sleepRequest
        sleepWaitingForEnd = false
        sleepRemaining = policy.sleepRemaining
        statusMessage = nil
    }

    func cancelSleep() {
        policy.cancelSleep()
        sleepRequest = nil
        sleepWaitingForEnd = false
        sleepRemaining = nil
    }

    private func fireSleep() {
        cancelSleep()
        wantsPlayback = false
        player.pause()
        // Batch 22 (item 4): same rule as pause() — the sleep
        // timer's pause does not drop the session either; it is
        // yielded when the player page disappears or the app
        // backgrounds, so volume stays adjustable after the
        // timer fires.
        state = .paused
        isPlaying = false
        statusMessage = "定时关闭，已暂停"
        saveProgressForCurrent(force: true)
        if let track = currentTrack {
            sink.playbackPaused(track: track, position: position)
        }
        updateNowPlaying()
    }

    // MARK: Session restore

    /// Restores the last persisted queue (paused; the audio item loads
    /// lazily on the first play command).
    func restoreLastSession() {
        guard queue.isEmpty,
              let data = defaults.data(forKey: Self.sessionKey),
              let restored = try? JSONDecoder().decode(PlaybackQueue.self, from: data),
              !restored.tracks.isEmpty,
              restored.tracks.indices.contains(restored.cursor)
        else { return }
        queue = restored
        if let track = currentTrack {
            duration = track.duration
            position = settings.global.disableLocalResume
                ? 0
                : (progressStore[track.number] ?? 0)
        }
        needsLoad = true
        state = .paused
        refreshEffectiveSpeed()
        updateNowPlaying()
    }

    // MARK: Loading

    private var currentAlbumId: String {
        if !queue.sourceAlbumId.isEmpty { return queue.sourceAlbumId }
        return currentTrack?.albumId ?? ""
    }

    private var currentSettings: PlaybackSettings {
        settings.effective(albumId: currentAlbumId.isEmpty ? nil : currentAlbumId)
    }

    private func resolveClient() throws -> XmlyClient {
        if let client { return client }
        let made = try clientProvider()
        client = made
        return made
    }

    private func loadCurrent(autoplay: Bool, startPosition: Double?, manualReplay: Bool) {
        guard let track = currentTrack else { return }
        epoch += 1
        let myEpoch = epoch
        wantsPlayback = autoplay
        needsLoad = false
        state = .loading
        isBuffering = true
        errorMessage = nil
        statusMessage = nil
        position = 0
        currentQuality = nil
        availableQualities = []
        duration = track.duration
        refreshEffectiveSpeed()
        fetchSkipRecommendationIfNeeded(for: track)
        updateNowPlaying()
        let client: XmlyClient
        do {
            client = try resolveClient()
        } catch {
            // Batch 33: client construction failing means the
            // resolve never started; the resolve wrapper below
            // only covers failures inside resolve() itself.
            AppLog.error(.resolve, "创建客户端失败 \(AppLog.errorDetail(error))")
            fail(error)
            return
        }
        // Batch 11: the persisted quality preference rides along on
        // every resolve (nil = automatic best tier).
        let preferredQuality = settings.global.preferredQuality
        // Batch 31: a prefetched item for exactly this track at this
        // quality skips the resolve round-trip entirely — the advance
        // then only swaps the item. Anything else (different track,
        // changed quality, switch off) is discarded, never reused,
        // and the resolve below runs as before. Batch 59: a
        // prefetch older than 3 minutes is also discarded — its
        // signed URL may have aged out (device timeout at 8 min).
        if settings.preloadNext,
           let pre = prefetched,
           pre.trackId == track.id, pre.quality == preferredQuality,
           Date().timeIntervalSince(pre.resolvedAt) < 180 {
            prefetched = nil
            apply(audio: pre.audio, startPosition: startPosition,
                  manualReplay: manualReplay, prebuiltItem: pre.item)
            return
        }
        prefetched = nil
        Task { [weak self] in
            do {
                let audio = try await client.resolve(
                    trackId: track.number, quality: preferredQuality)
                guard let self, self.epoch == myEpoch,
                      self.currentTrack?.id == track.id else { return }
                // Batch 33: playback log, node 2 — resolve succeeded
                // (the failure side is logged once inside
                // XmlyClient.resolve, so this catch stays quiet).
                AppLog.info(.resolve, "解析成功 \(track.number) 音质=\(audio.actualQuality)")
                self.apply(audio: audio, startPosition: startPosition,
                           manualReplay: manualReplay)
            } catch {
                guard let self, self.epoch == myEpoch else { return }
                self.fail(error)
            }
        }
    }

    private func apply(audio: ResolvedAudio, startPosition: Double?, manualReplay: Bool,
                       prebuiltItem: AVPlayerItem? = nil) {
        currentQuality = audio.actualQuality
        let item = prebuiltItem ?? makePlayerItem(audio: audio)
        attachItemObservers(item)
        player.replaceCurrentItem(with: item)
        let resume: Double
        if let startPosition {
            resume = startPosition
        } else if settings.global.disableLocalResume {
            resume = 0
        } else {
            resume = progressStore[audio.track.number] ?? 0
        }
        let start = policy.start(
            duration: audio.track.duration,
            resumePosition: resume,
            settings: currentSettings,
            manualReplay: manualReplay)
        pendingStart = start
        position = start
        duration = audio.track.duration
        // Batch 41: which path produced this item and what the
        // catalogue claims the duration is — the two facts a
        // "won't play" report needs before any error line.
        AppLog.info(.player, "载入 \(audio.track.number) 来源=\(prebuiltItem != nil ? "预取" : "新解析") 元数据时长=\(Int(audio.track.duration))s 起始位置=\(Int(start))s")
        sink.playbackStarted(track: audio.track, position: start)
        updateNowPlaying()
        // Batch 31: the current track is up — offer the prefetch
        // gate a chance (batch 61: it only starts resolving when
        // the effective end is near, or right away for a track
        // shorter than the gate).
        maybePrefetchNext()
    }

    /// Builds the player item for resolved audio (plain URL, or a
    /// header-carrying asset when the resolve needed headers).
    /// Shared by apply() and the prefetcher so both paths build the
    /// same item for the same audio.
    private func makePlayerItem(audio: ResolvedAudio) -> AVPlayerItem {
        if audio.headers.isEmpty {
            return AVPlayerItem(url: audio.uri)
        }
        let asset = AVURLAsset(
            url: audio.uri,
            options: ["AVURLAssetHTTPHeaderFieldsKey": audio.headers])
        return AVPlayerItem(asset: asset)
    }

    // MARK: Preload (batch 31)

    /// Drops the prefetched next episode, if any. Called on every
    /// path that can change what "next" means (stop, queue edits)
    /// and by loadCurrent when the stored item no longer matches.
    private func discardPrefetch() {
        prefetched = nil
    }

    /// Starts a background resolve + item build for the track right
    /// after the cursor. Only the immediate next track, only while
    /// the switch is on, only one in flight — and it never touches
    /// playback state. Failures are silent: the advance then just
    /// resolves normally. The epoch / cursor guards drop the result
    /// if the queue moved on while it was resolving, so a stale
    /// item can never be consumed.
    ///
    /// Batch 61: the resolve no longer starts when the current
    /// track starts. Batch 59 discards prefetches older than
    /// 3 minutes (signed URLs age out), and a chapter runs far
    /// longer than that, so an at-start prefetch was almost
    /// always thrown away and the advance paid a fresh resolve —
    /// correct, but with a gap between chapters. Now the prefetch
    /// waits until the effective end (outro-adjusted) is about
    /// 90 wall-clock seconds away, so the URL is still fresh at
    /// the advance and the switch stays instant. tick() calls
    /// this every 0.5s; the guards below make the early calls
    /// cheap no-ops. A prefetch left stale by a long pause near
    /// the end is refreshed the same way. When the sleep timer
    /// will stop playback at this track's end, no prefetch is
    /// started (tick retries if the timer is cancelled).
    private func maybePrefetchNext() {
        // Refresh a prefetch that a long pause left stale, so the
        // guards below can rebuild it while there is still time.
        if let pre = prefetched,
           Date().timeIntervalSince(pre.resolvedAt) > 150 {
            prefetched = nil
        }
        guard settings.preloadNext, wantsPlayback, prefetched == nil,
              prefetchInFlightTrackId == nil,
              !policy.sleepWaitingForEnd,
              policy.effectiveEnd > 0,
              queue.cursor + 1 < queue.tracks.count else { return }
        let wallRemaining = (policy.effectiveEnd - position)
            / max(effectiveSpeed, 0.1)
        guard wallRemaining <= 90 else { return }
        let next = queue.tracks[queue.cursor + 1]
        let myEpoch = epoch
        let quality = settings.global.preferredQuality
        prefetchInFlightTrackId = next.id
        Task { [weak self] in
            guard let self else { return }
            let client: XmlyClient
            do {
                client = try self.resolveClient()
            } catch {
                self.prefetchInFlightTrackId = nil
                return
            }
            let audio: ResolvedAudio
            do {
                audio = try await client.resolve(
                    trackId: next.number, quality: quality)
            } catch {
                // Silent: the advance resolves on demand as before.
                self.prefetchInFlightTrackId = nil
                return
            }
            self.prefetchInFlightTrackId = nil
            let item = self.makePlayerItem(audio: audio)
            // Warm the asset so the advance does not wait on the
            // first range fetch either; the result is not needed.
            item.asset.loadValuesAsynchronously(forKeys: ["playable"]) {}
            guard self.epoch == myEpoch,
                  self.queue.cursor + 1 < self.queue.tracks.count,
                  self.queue.tracks[self.queue.cursor + 1].id == next.id,
                  self.prefetched == nil else { return }
            self.prefetched = PrefetchedItem(
                trackId: next.id, quality: quality, audio: audio, item: item,
                resolvedAt: Date())
            // Batch 33: the prefetch resolve failure is already
            // logged once by XmlyClient.resolve; only the success
            // is logged here (one line per track at most).
            AppLog.info(.resolve, "预加载成功 下一集\(self.trackLabel(next)) 音质=\(quality ?? "自动")")
        }
    }

    private func attachItemObservers(_ item: AVPlayerItem) {
        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.initial, .new]) {
            [weak self, weak item] _, _ in
            DispatchQueue.main.async {
                guard let self, let item else { return }
                MainActor.assumeIsolated { self.itemStatusChanged(item) }
            }
        }
        for token in itemTokens { NotificationCenter.default.removeObserver(token) }
        itemTokens.removeAll()
        let center = NotificationCenter.default
        itemTokens.append(center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self, weak item] _ in
            guard let self, let item, self.player.currentItem === item else { return }
            MainActor.assumeIsolated { self.itemDidPlayToEnd() }
        })
        itemTokens.append(center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self, weak item] note in
            guard let self, let item, self.player.currentItem === item else { return }
            // Batch 33/41: the notification carries the error; log
            // the enriched player detail before the generic
            // user-facing message. A dead-URL interruption (e.g.
            // a seek's range request hitting a 404) gets the same
            // re-resolve retries as a load failure (batch 70). The
            // detail reads engine state, so it is built inside
            // the main-actor block with the rest.
            let noteError = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated {
                if let noteError {
                    AppLog.error(.player, "播放中断 \(AppLog.errorDetail(noteError)) \(self.playerFailureDetail(item))")
                } else {
                    AppLog.error(.player, "播放中断（无错误信息） \(self.playerFailureDetail(item))")
                }
                if !self.retryAfterStaleURL(item) {
                    self.failMessage("音频读取中断，请重试")
                }
            }
        })
        itemTokens.append(center.addObserver(
            forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main
        ) { [weak self, weak item] _ in
            guard let self, let item, self.player.currentItem === item else { return }
            // A stall never reaches the failed paths above, so
            // without this a "won't play" that is really endless
            // buffering would leave no trace in the log at all.
            AppLog.warn(.player, "播放卡住（缓冲中断）")
        })
    }

    /// Batch 41: one-line player failure detail for the log —
    /// the item error, its underlying-error chain, and the last
    /// AVPlayerItem error-log event (HTTP status, domain,
    /// comment, redacted URI). The error log is what separates
    /// "CDN answered 404" from "network dropped": item.error
    /// alone only says "Cannot Open".
    private func playerFailureDetail(_ item: AVPlayerItem) -> String {
        var parts: [String] = []
        if let error = item.error {
            parts.append(AppLog.errorDetail(error))
            var underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error
            var depth = 0
            while let next = underlying, depth < 2 {
                parts.append("underlying[\(AppLog.errorDetail(next))]")
                underlying = (next as NSError).userInfo[NSUnderlyingErrorKey] as? Error
                depth += 1
            }
        }
        if let event = item.errorLog()?.events.last {
            var eventText = "errorLog[status=\(event.errorStatusCode) domain=\(event.errorDomain)"
            if let comment = event.errorComment, !comment.isEmpty {
                eventText += " comment=\(AppLog.scrubURLs(in: comment))"
            }
            if let uri = event.uri, let url = URL(string: uri) {
                eventText += " uri=\(AppLog.redactURL(url))"
            }
            eventText += "]"
            parts.append(eventText)
        }
        if let track = currentTrack {
            parts.append("trackId=\(track.number)")
        }
        parts.append("position=\(Int(position))s")
        if let pendingStart {
            parts.append("pendingStart=\(Int(pendingStart))s")
        }
        return parts.joined(separator: " ")
    }

    /// Batch 41: does this failure look like the media URL
    /// itself is gone (CDN 404/410, or AVFoundation's
    /// cannot-open wrapping one)? Those are the failures a
    /// fresh resolve can cure; network drops and decode
    /// errors are not retried here. Batch 59: a load timeout
    /// (-1001) joins the set — on device a prefetched item
    /// whose signed URL had aged 8 minutes failed with
    /// exactly that, and a fresh resolve is the cure there
    /// too; a genuine network outage simply fails the retry
    /// as well and surfaces. Batch 68: AVFoundation's
    /// unknown error (-11800) wrapping a media-services
    /// reset (-12792) and a dropped connection (-1005)
    /// join too — 2026-12-16 a chapter-end advance load
    /// died with -11800/-12792 and playback stopped with
    /// no recovery; a fresh item after a media-services
    /// reset is exactly the cure.
    private func isRecoverableFailure(_ item: AVPlayerItem) -> Bool {
        if let status = item.errorLog()?.events.last?.errorStatusCode,
           status == 404 || status == 410 {
            return true
        }
        // Walk the error and its underlying chain: AVFoundation
        // usually wraps the NSURLError (-1100 file-not-found)
        // that a CDN 404 produces, and its own cannot-open
        // (-11828) is the other shape the same failure takes
        // when no error-log event was recorded. Retrying a
        // genuine format problem once is harmless — the fresh
        // resolve fails the same way and the error surfaces.
        var current = item.error as NSError?
        var depth = 0
        while let error = current, depth < 3 {
            if error.domain == NSURLErrorDomain
                && (error.code == NSURLErrorFileDoesNotExist
                    || error.code == NSURLErrorTimedOut
                    || error.code == NSURLErrorNetworkConnectionLost) {
                return true
            }
            if error.domain == AVFoundationErrorDomain
                && (error.code == -11828 || error.code == -11800) {
                return true
            }
            if error.domain == NSOSStatusErrorDomain
                && error.code == -12792 {
                return true
            }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    /// Batch 41: automatic recovery for a dead media URL —
    /// drop the cached URL and the prefetched item, resolve
    /// fresh, and reload at the same position. Batch 70:
    /// up to three attempts per track, immediate then 4s
    /// and 10s backoff, because a flaky network path (the
    /// 2026-12-24 cellular-to-CDN timeouts) outlasts one
    /// retry. Returns true when a retry was started or
    /// scheduled (the caller then stays silent instead of
    /// surfacing the failure).
    private func retryAfterStaleURL(_ item: AVPlayerItem) -> Bool {
        guard wantsPlayback, let track = currentTrack,
              isRecoverableFailure(item) else { return false }
        if staleRetryTrackId != track.id {
            staleRetryTrackId = track.id
            staleRetryCount = 0
        }
        guard staleRetryCount < 3 else { return false }
        staleRetryCount += 1
        let attempt = staleRetryCount
        let delay: TimeInterval = attempt == 1 ? 0 : (attempt == 2 ? 4 : 10)
        AppLog.warn(.player, "播放器加载失败，重新解析重试（第\(attempt)次）\(trackLabel(track))")
        discardPrefetch()
        if let client {
            client.invalidate(trackId: track.number)
        }
        let resumeAt = pendingStart ?? (position > 0 ? position : nil)
        staleRetryTask?.cancel()
        if delay == 0 {
            loadCurrent(autoplay: true, startPosition: resumeAt, manualReplay: false)
        } else {
            // Backoff before reloading; bail if the user
            // paused, skipped, or a newer load replaced the
            // failed item meanwhile.
            staleRetryTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, !Task.isCancelled,
                      self.wantsPlayback,
                      self.currentTrack?.id == track.id,
                      self.player.currentItem === item else { return }
                self.loadCurrent(autoplay: true, startPosition: resumeAt, manualReplay: false)
            }
        }
        return true
    }

    /// Batch 70: clear the retry budget and any scheduled
    /// backoff retry (new play, track switch, pause, stop,
    /// or a load that reached readyToPlay).
    private func resetStaleRetry() {
        staleRetryTrackId = nil
        staleRetryCount = 0
        staleRetryTask?.cancel()
        staleRetryTask = nil
    }

    private func itemStatusChanged(_ item: AVPlayerItem) {
        guard player.currentItem === item else { return }
        switch item.status {
        case .failed:
            // Batch 33/41: log the enriched player detail before
            // the user-facing message; failMessage itself stays
            // log-free so a failure is recorded exactly once. A
            // dead-URL failure first gets its one re-resolve
            // retry; only if that also fails does the user see
            // the error.
            AppLog.error(.player, "播放器加载失败 \(playerFailureDetail(item))")
            // Batch 68: a failure landing within the last
            // seconds of the item is the stream tail dying
            // instead of a clean didPlayToEnd — treat it as
            // finished and advance, rather than stopping
            // playback with an error at the chapter seam.
            let itemTime = item.currentTime().seconds
            let itemDuration = item.duration.seconds
            if wantsPlayback, itemDuration.isFinite, itemDuration > 0,
               itemTime > 10, itemDuration - itemTime <= 3 {
                AppLog.warn(.player, "集末加载失败，按播完处理 \(currentTrack.map(trackLabel) ?? "")")
                handleFinish()
                return
            }
            if retryAfterStaleURL(item) { return }
            if isRecoverableFailure(item) {
                // Batch 70: retries exhausted. A timeout is a
                // network path problem, not a dead address —
                // say so instead of blaming the URL.
                let timedOut = (item.error as NSError?)?.code == NSURLErrorTimedOut
                failMessage(timedOut ? "网络连接超时，请重试" : "音频地址失效，请重试")
            } else {
                failMessage(item.error?.localizedDescription ?? "载入音频失败")
            }
        case .readyToPlay:
            // Batch 70: a load that made it clears the retry
            // budget, so a later failure on this track gets
            // its own three attempts.
            resetStaleRetry()
            let itemDuration = item.duration.seconds
            if itemDuration.isFinite, itemDuration > 0 {
                duration = itemDuration
            }
            // Batch 41: item duration vs catalogue metadata —
            // the pair exposes duration-field mixups (a track
            // whose UI showed a 47-hour total, 2026-12-14).
            if let track = currentTrack {
                AppLog.info(.player, "就绪 \(track.number) 实际时长=\(Int(itemDuration))s 元数据时长=\(Int(track.duration))s")
            }
            if let pendingStart {
                self.pendingStart = nil
                seekInternal(to: pendingStart, thenPlay: wantsPlayback)
            } else if wantsPlayback {
                activateSessionAndPlay()
            }
        default:
            break
        }
    }

    private func itemDidPlayToEnd() {
        if policy.observe(position: duration, duration: duration, completed: true) {
            handleFinish()
        }
    }

    // MARK: Finish / advance

    private func handleFinish() {
        guard let track = currentTrack else { return }
        saveProgress(trackId: track.number, position: duration, force: true)
        sink.playbackFinished(track: track)
        if policy.onChapterEnd() {
            fireSleep()
            return
        }
        // Batch 11: fixed sequential behaviour — always advance to the
        // next episode (pulling the next catalogue page at the loaded
        // boundary), and stop at the very end of the queue.
        if advanceSequential() {
            return
        }
        if queueExtender != nil {
            extendQueueAtBoundary(fromFinish: true)
            return
        }
        concludeAtQueueEnd()
    }

    /// Shared end-of-queue landing (also used when a queue extension
    /// fetch comes back empty).
    private func concludeAtQueueEnd() {
        // Batch 33: the queue finished normally.
        AppLog.info(.playback, "队列播完")
        wantsPlayback = false
        player.pause()
        state = .ended
        isPlaying = false
        if queue.cursor >= queue.tracks.count - 1 {
            statusMessage = "已听到最新一集"
        }
        updateNowPlaying()
    }

    /// Appends tracks to the live queue, dropping ones already present
    /// (the album page's own scrolling may have fetched the same page).
    func appendToQueue(_ newTracks: [Track]) {
        let known = Set(queue.tracks.map(\.id))
        let fresh = newTracks.filter { !known.contains($0.id) }
        guard !fresh.isEmpty else { return }
        let room = xmlyMaxQueueTracks - queue.tracks.count
        guard room > 0 else { return }
        queue.tracks.append(contentsOf: fresh.prefix(room))
        persistSession()
        // Batch 31: a page appended at the end can create a next
        // track where there was none — start a prefetch for it.
        maybePrefetchNext()
    }

    /// Asks queueExtender for the next catalogue page at a boundary.
    /// On success playback advances into the appended tracks; on
    /// exhaustion it lands exactly like the pre-5b engine did.
    private func extendQueueAtBoundary(fromFinish: Bool) {
        guard let queueExtender, !queueExtensionInFlight else { return }
        queueExtensionInFlight = true
        if fromFinish { isBuffering = true }
        Task { [weak self] in
            let more = await queueExtender()
            guard let self else { return }
            self.queueExtensionInFlight = false
            self.isBuffering = false
            let before = self.queue.tracks.count
            if let more, !more.isEmpty {
                self.appendToQueue(more)
            }
            if self.queue.tracks.count > before {
                _ = self.advanceSequential()
            } else if fromFinish {
                self.concludeAtQueueEnd()
            } else {
                self.wantsPlayback = false
                self.player.pause()
                self.state = .paused
                self.statusMessage = "已听到最新一集"
                self.updateNowPlaying()
            }
        }
    }

    @discardableResult
    private func advanceSequential() -> Bool {
        guard queue.cursor + 1 < queue.tracks.count else { return false }
        selectIndex(queue.cursor + 1)
        return true
    }

    private func selectIndex(_ index: Int) {
        guard queue.tracks.indices.contains(index) else { return }
        saveProgressForCurrent(force: true)
        resetStaleRetry()
        queue.cursor = index
        persistSession()
        // Batch 33: one line per track switch (manual next/previous,
        // queue tap, or auto-advance — all funnel through here).
        AppLog.info(.playback, "切集 \(trackLabel(queue.tracks[index]))")
        loadCurrent(autoplay: true, startPosition: nil, manualReplay: false)
    }

    // MARK: Tick

    private func tick() {
        sleepRemaining = policy.sleepRemaining
        sleepWaitingForEnd = policy.sleepWaitingForEnd
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        let now = player.currentTime().seconds
        if now.isFinite, now >= 0 { position = now }
        let itemDuration = item.duration.seconds
        if itemDuration.isFinite, itemDuration > 0 { duration = itemDuration }
        // Settings may be edited from another screen mid-track.
        refreshEffectiveSpeed()
        if isPlaying, abs(Double(player.rate) - effectiveSpeed) > 0.001 {
            player.rate = Float(effectiveSpeed)
        }
        policy.updateSettings(currentSettings)
        if let intro = policy.introSeekPosition(position) {
            seekInternal(to: intro, thenPlay: wantsPlayback)
            return
        }
        if wantsPlayback {
            if policy.observe(position: position, duration: duration) {
                handleFinish()
                return
            }
            if policy.pollSleep() {
                fireSleep()
                return
            }
        }
        // Batch 61: offer the late-prefetch gate its 0.5s chance;
        // it no-ops until the effective end is ~90s away.
        if wantsPlayback { maybePrefetchNext() }
        if isPlaying {
            saveProgressForCurrent()
            if Date().timeIntervalSince(lastSinkReport) >= 15, let track = currentTrack {
                lastSinkReport = Date()
                sink.playbackProgress(track: track, position: position, duration: duration)
            }
        }
        updateNowPlaying()
    }

    // MARK: Audio session (IosAudio.swift behaviour)

    private func activateSessionAndPlay() {
        guard !interrupted, player.currentItem?.status == .readyToPlay,
              pendingStart == nil else { return }
        do {
            if !sessionActive {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio)
                try session.setActive(true)
                sessionActive = true
            }
        } catch {
            // Batch 33: the audio-session failure never reaches the
            // resolve path, so it gets its own log line here.
            AppLog.error(.player, "无法启用音频输出 \(AppLog.errorDetail(error))")
            failMessage("无法启用音频输出")
            return
        }
        player.playImmediately(atRate: Float(effectiveSpeed))
    }

    /// Batch 26 (item 5): activate the audio session for a volume
    /// drag, without starting playback. On a cold start the player
    /// page opens paused and the session has never been activated;
    /// in that state the MPVolumeView-backed volume write silently
    /// does nothing (outputVolume never moves, KVO never fires),
    /// so the thumb snaps back even with the item 4 settle logic —
    /// the 1s grace window ends up trusting a system value that
    /// was never written. The slider calls this on first touch, so
    /// the session is live before the first write — and only then,
    /// so merely opening the player page never interrupts other
    /// apps' audio. Failures are silent: the write below simply
    /// won't take effect, and the settle logic keeps the thumb put.
    /// Does not touch playback state; the deferred yield in
    /// deactivateSessionIfPaused() still applies on disappear /
    /// backgrounding.
    func activateSessionForVolume() {
        guard !interrupted, !sessionActive else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            sessionActive = true
        } catch {
            // Silent: a volume drag must never surface an error.
        }
    }

    /// Batch 22 (item 4): yield the audio session, but only when
    /// playback is paused. The session is deliberately kept active
    /// across pause() so the MPVolumeView-backed volume slider
    /// (which only writes while the session is active) keeps
    /// working; this is the deferred yield point — called when the
    /// player page disappears and when the app backgrounds.
    /// No-op while playing (wantsPlayback set) or when the session
    /// is already inactive.
    func deactivateSessionIfPaused() {
        guard !wantsPlayback else { return }
        deactivateSession()
    }

    private func deactivateSession() {
        guard sessionActive else { return }
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation)
        sessionActive = false
    }

    private func handleInterruption(_ notice: Notification) {
        guard let raw = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            interrupted = true
            sessionActive = false
            player.pause()
            syncPlayState()
        case .ended:
            interrupted = false
            let options = AVAudioSession.InterruptionOptions(
                rawValue: notice.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            if options.contains(.shouldResume), wantsPlayback {
                activateSessionAndPlay()
            } else if !options.contains(.shouldResume) {
                wantsPlayback = false
            }
            syncPlayState()
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ notice: Notification) {
        guard let raw = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
        else { return }
        // Headphones unplugged / Bluetooth device gone: pause, like upstream.
        wantsPlayback = false
        player.pause()
        deactivateSession()
        syncPlayState()
    }

    // MARK: Helpers

    private func seekInternal(to seconds: Double, thenPlay: Bool) {
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                MainActor.assumeIsolated {
                    if thenPlay, self.wantsPlayback {
                        self.activateSessionAndPlay()
                    }
                }
            }
        }
    }

    private func syncPlayState() {
        switch player.timeControlStatus {
        case .playing:
            isPlaying = true
            isBuffering = false
            if state == .loading || state == .paused { state = .playing }
        case .waitingToPlayAtSpecifiedRate:
            isBuffering = true
            isPlaying = false
        case .paused:
            isPlaying = false
            // Batch 27: a transient .paused status between
            // replaceCurrentItem and ready-to-play must not clear
            // isBuffering while a load is still in flight — it
            // flashed the play glyph back between the resolve
            // spinner and the waiting spinner on first tap
            // (▶ → spinner → ▶ → spinner → ❚❚). A real pause
            // goes through pause(), which sets wantsPlayback =
            // false (and state = .paused) first, so this guard
            // only covers the transient.
            if state != .loading || !wantsPlayback { isBuffering = false }
            if state == .playing || state == .loading { state = .paused }
        @unknown default:
            break
        }
        updateNowPlaying()
    }

    private func fail(_ error: Error) {
        if let exception = error as? XmlyException {
            failMessage(exception.message)
        } else {
            failMessage(error.localizedDescription)
        }
    }

    private func failMessage(_ message: String) {
        epoch += 1
        wantsPlayback = false
        player.pause()
        state = .failed
        isPlaying = false
        isBuffering = false
        errorMessage = message
        updateNowPlaying()
    }

    private func refreshEffectiveSpeed() {
        effectiveSpeed = currentSettings.speed
    }

    private func fetchSkipRecommendationIfNeeded(for track: Track) {
        let albumId = currentAlbumId
        guard !albumId.isEmpty,
              settings.recommendation(forAlbum: albumId) == nil,
              settings.overrides(forAlbum: albumId) == nil,
              let provider = skipRecommendationProvider
        else { return }
        Task { [weak self] in
            guard let recommendation = await provider.recommendation(albumId: albumId)
            else { return }
            guard let self else { return }
            self.settings.storeRecommendation(recommendation, albumId: albumId)
            self.policy.updateSettings(self.currentSettings)
            self.refreshEffectiveSpeed()
        }
    }

    private func updateNowPlaying() {
        let canNext = queue.tracks.count > 1
            || queue.cursor + 1 < queue.tracks.count
        let canPrevious = queue.cursor > 0 || queue.tracks.count > 1
        nowPlaying.update(
            track: currentTrack,
            isPlaying: isPlaying,
            rate: effectiveSpeed,
            position: position,
            duration: duration,
            canNext: canNext,
            canPrevious: canPrevious)
    }

    // MARK: Local progress persistence

    private func saveProgressForCurrent(force: Bool = false) {
        guard let track = currentTrack else { return }
        saveProgress(trackId: track.number, position: position, force: force)
    }

    private func saveProgress(trackId: String, position: TimeInterval, force: Bool = false) {
        guard !trackId.isEmpty, position.isFinite, position >= 0 else { return }
        if !force, Date().timeIntervalSince(lastProgressSave) < 5 { return }
        lastProgressSave = Date()
        progressStore[trackId] = position
        if progressStore.count > 2000 {
            // Crude cap: drop the lexicographically first half.
            for key in progressStore.keys.sorted().prefix(1000) {
                progressStore.removeValue(forKey: key)
            }
        }
        if let data = try? JSONEncoder().encode(progressStore) {
            defaults.set(data, forKey: Self.progressKey)
        }
    }

    private func persistSession() {
        guard !queue.tracks.isEmpty,
              let data = try? JSONEncoder().encode(queue) else { return }
        defaults.set(data, forKey: Self.sessionKey)
    }
}
