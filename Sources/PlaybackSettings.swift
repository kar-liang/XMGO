import Foundation
import Observation

/// Playback settings model ported from upstream
/// `lib/services/playback_policy.dart` (561 lines; juzinailao/XMGO @
/// 3a28338, AGPL-3.0-or-later) — the *settings* half of that file. The
/// runtime policy (per-track skip/resume decisions, sleep arming) lives in
/// PlayerEngine.swift as `PlaybackPolicy`, like upstream.
///
/// Deliberate deviations, all consequences of the dropped systems:
/// - `volume` / `masterVolume` / `masterMuted` are NOT ported: playback
///   volume is the iOS system volume in this rewrite.
/// - `listenAndDownload` is NOT ported (download system dropped).
/// - `disableCloudResume` is NOT ported (official-progress sync is
///   deferred; see ProgressSink in PlayerEngine.swift). Local resume can
///   still be disabled via `disableLocalResume`.
/// - Upstream throws FormatException on out-of-range values; the store
///   below clamps instead, which is friendlier for UI steppers/sliders.
///   The valid ranges themselves are upstream's.

// MARK: - Loop mode (upstream loopMode string values)

enum LoopMode: String, Codable, CaseIterable {
    case off
    case single
    case all
    case shuffle

    var label: String {
        switch self {
        case .off: return "顺序播放"
        case .single: return "单曲循环"
        case .all: return "列表循环"
        case .shuffle: return "随机播放"
        }
    }

    var systemImage: String {
        switch self {
        case .off: return "arrow.right"
        case .single: return "repeat.1"
        case .all: return "repeat"
        case .shuffle: return "shuffle"
        }
    }
}

// MARK: - PlaybackSettings (upstream PlaybackSettings.resolve)

struct PlaybackSettings: Codable, Equatable {
    var speed: Double = 1
    var skipIntroSeconds: Int = 0
    var skipOutroSeconds: Int = 0
    var seekBackwardSeconds: Int = 15
    var seekForwardSeconds: Int = 15
    var autoNext: Bool = true
    var disableLocalResume: Bool = false
    var loopMode: LoopMode = .off

    // Upstream valid ranges (PlaybackSettings.resolve).
    static let speedRange: ClosedRange<Double> = 0.5...3
    static let skipRange: ClosedRange<Int> = 0...3600
    static let seekRange: ClosedRange<Int> = 1...300

    /// Upstream validates and throws; this port clamps (see header).
    func clamped() -> PlaybackSettings {
        var copy = self
        copy.speed = speed.isFinite
            ? min(max(speed, Self.speedRange.lowerBound), Self.speedRange.upperBound)
            : 1
        copy.skipIntroSeconds = min(max(skipIntroSeconds, 0), Self.skipRange.upperBound)
        copy.skipOutroSeconds = min(max(skipOutroSeconds, 0), Self.skipRange.upperBound)
        copy.seekBackwardSeconds = min(max(seekBackwardSeconds, Self.seekRange.lowerBound),
                                       Self.seekRange.upperBound)
        copy.seekForwardSeconds = min(max(seekForwardSeconds, Self.seekRange.lowerBound),
                                      Self.seekRange.upperBound)
        return copy
    }
}

// MARK: - Per-album overrides (upstream album-level settings map)

/// Upstream keeps a per-album settings map that overrides the global
/// values key by key (PlaybackSettings.resolve(global, album)). Only the
/// keys a listener plausibly tunes per album are kept here.
struct AlbumPlaybackOverrides: Codable, Equatable {
    var skipIntroSeconds: Int? = nil
    var skipOutroSeconds: Int? = nil
    var speed: Double? = nil

    var isEmpty: Bool {
        skipIntroSeconds == nil && skipOutroSeconds == nil && speed == nil
    }
}

// MARK: - Album skip recommendation (interface only this batch)

/// Upstream `AlbumSkipRecommendation` (xmly_experience.dart): the
/// server-suggested intro/outro skip for an album, derived from
/// `recommendHeadSkip` / `recommendHeadTail` (milliseconds in the payload,
/// rounded to seconds, 0...3600).
struct AlbumSkipRecommendation: Equatable {
    let skipIntroSeconds: Int
    let skipOutroSeconds: Int
}

/// Source of album skip recommendations. The real implementation needs
/// XmlyExperience.albumSkipRecommendation, which is NOT ported yet (it
/// belongs to the home/library service batch); PlayerEngine asks this
/// provider when an album starts and applies whatever it returns as the
/// album-level recommended skip (below user overrides, above globals).
protocol SkipRecommendationProviding {
    func recommendation(albumId: String) async -> AlbumSkipRecommendation?
}

/// Default provider until the experience service lands: no recommendations.
struct NoSkipRecommendationProvider: SkipRecommendationProviding {
    func recommendation(albumId: String) async -> AlbumSkipRecommendation? { nil }
}

// MARK: - Sleep request (upstream SleepRequest)

enum SleepMode: String, Codable, CaseIterable {
    case afterDuration
    case endOfTrack

    var label: String {
        switch self {
        case .afterDuration: return "倒计时"
        case .endOfTrack: return "播完本集"
        }
    }
}

/// Upstream `SleepRequest`. The action is fixed to pause: upstream also
/// had an `exit` action (terminate the app), which iOS does not allow an
/// app to do to itself, so it is not ported. Only the *preset* is
/// persisted; an armed deadline is process-local, exactly like upstream.
struct SleepRequest: Codable, Equatable {
    var mode: SleepMode = .afterDuration
    /// 1...1440 (upstream validation range), clamped by the store.
    var minutes: Int = 30
    /// afterDuration only: when the deadline passes, wait for the current
    /// track to end instead of pausing immediately.
    var waitForEnd: Bool = false

    static let minutesRange: ClosedRange<Int> = 1...1440

    func clamped() -> SleepRequest {
        var copy = self
        copy.minutes = min(max(minutes, Self.minutesRange.lowerBound),
                           Self.minutesRange.upperBound)
        return copy
    }
}

// MARK: - Shuffle (upstream PlaybackShuffle)

/// Shuffle without immediate repeats, with a history so previous/next
/// walk back and forth through what actually played. Faithful port of
/// upstream `PlaybackShuffle.pick`, except it returns nil instead of
/// throwing when the current track is not in the item list.
final class PlaybackShuffle {
    private var items: [String] = []
    private var remaining: [String] = []
    private var history: [String] = []
    private var cursor = 0

    func reset() {
        items = []
        remaining = []
        history = []
        cursor = 0
    }

    func pick(items newItems: [String], current: String, previous: Bool = false) -> String? {
        guard !newItems.isEmpty, newItems.contains(current) else { return nil }
        if newItems != items || history.isEmpty || history[cursor] != current {
            items = newItems
            history = [current]
            cursor = 0
            remaining = newItems.filter { $0 != current }.shuffled()
        }
        if previous {
            if cursor > 0 { cursor -= 1 }
            return history[cursor]
        }
        if cursor + 1 < history.count {
            cursor += 1
            return history[cursor]
        }
        if remaining.isEmpty {
            remaining = items.filter { $0 != current }.shuffled()
        }
        let next = remaining.isEmpty ? current : remaining.removeLast()
        history.append(next)
        cursor += 1
        if history.count > 5000 {
            history.removeFirst()
            cursor -= 1
        }
        return next
    }
}

// MARK: - Store

/// Observable, UserDefaults-backed settings store. Global settings and
/// per-album overrides persist as JSON; skip recommendations are
/// session-only (they are re-fetched per album, like upstream).
@MainActor
@Observable
final class PlaybackSettingsStore {
    private(set) var global: PlaybackSettings
    private(set) var albumOverrides: [String: AlbumPlaybackOverrides]
    /// The persisted sleep preset (upstream stores the preset only).
    /// Written through setSleepPreset (a didSet observer does not mix
    /// reliably with the @Observable macro's generated accessors).
    private(set) var sleepPreset: SleepRequest

    func setSleepPreset(_ request: SleepRequest) {
        sleepPreset = request.clamped()
        persistSleepPreset()
    }

    @ObservationIgnored private var recommendations: [String: AlbumSkipRecommendation] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    private static let globalKey = "xmgo.playback.settings.v1"
    private static let albumKey = "xmgo.playback.albumOverrides.v1"
    private static let sleepKey = "xmgo.playback.sleepPreset.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: Self.globalKey),
           let value = try? decoder.decode(PlaybackSettings.self, from: data) {
            global = value.clamped()
        } else {
            global = PlaybackSettings()
        }
        if let data = defaults.data(forKey: Self.albumKey),
           let value = try? decoder.decode([String: AlbumPlaybackOverrides].self, from: data) {
            albumOverrides = value
        } else {
            albumOverrides = [:]
        }
        if let data = defaults.data(forKey: Self.sleepKey),
           let value = try? decoder.decode(SleepRequest.self, from: data) {
            sleepPreset = value.clamped()
        } else {
            sleepPreset = SleepRequest()
        }
    }

    // MARK: Global

    func updateGlobal(_ mutate: (inout PlaybackSettings) -> Void) {
        var value = global
        mutate(&value)
        global = value.clamped()
        persistGlobal()
    }

    // MARK: Album overrides

    func overrides(forAlbum albumId: String) -> AlbumPlaybackOverrides? {
        albumOverrides[albumId]
    }

    func updateAlbumOverride(albumId: String,
                             _ mutate: (inout AlbumPlaybackOverrides) -> Void) {
        guard !albumId.isEmpty else { return }
        var value = albumOverrides[albumId] ?? AlbumPlaybackOverrides()
        mutate(&value)
        if let intro = value.skipIntroSeconds {
            value.skipIntroSeconds = min(max(intro, 0), PlaybackSettings.skipRange.upperBound)
        }
        if let outro = value.skipOutroSeconds {
            value.skipOutroSeconds = min(max(outro, 0), PlaybackSettings.skipRange.upperBound)
        }
        if let speed = value.speed {
            value.speed = speed.isFinite
                ? min(max(speed, PlaybackSettings.speedRange.lowerBound),
                      PlaybackSettings.speedRange.upperBound)
                : nil
        }
        if value.isEmpty {
            albumOverrides.removeValue(forKey: albumId)
        } else {
            albumOverrides[albumId] = value
        }
        persistAlbumOverrides()
    }

    func clearAlbumOverride(albumId: String) {
        guard albumOverrides.removeValue(forKey: albumId) != nil else { return }
        persistAlbumOverrides()
    }

    // MARK: Recommendations (session-only)

    func recommendation(forAlbum albumId: String) -> AlbumSkipRecommendation? {
        recommendations[albumId]
    }

    func storeRecommendation(_ recommendation: AlbumSkipRecommendation, albumId: String) {
        recommendations[albumId] = recommendation
    }

    // MARK: Effective settings

    /// Upstream PlaybackSettings.resolve(global, album): album values win
    /// key by key. For the skip pair, a stored server recommendation acts
    /// as the album value when the user has not set an explicit override
    /// (mirrors upstream's settings page materialising the recommendation
    /// into the album map).
    func effective(albumId: String?) -> PlaybackSettings {
        var result = global
        guard let albumId, !albumId.isEmpty else { return result }
        let overrides = albumOverrides[albumId]
        let recommended = recommendations[albumId]
        if let value = overrides?.skipIntroSeconds ?? recommended?.skipIntroSeconds {
            result.skipIntroSeconds = value
        }
        if let value = overrides?.skipOutroSeconds ?? recommended?.skipOutroSeconds {
            result.skipOutroSeconds = value
        }
        if let value = overrides?.speed {
            result.speed = value
        }
        return result
    }

    // MARK: Persistence

    private func persistGlobal() {
        if let data = try? JSONEncoder().encode(global) {
            defaults.set(data, forKey: Self.globalKey)
        }
    }

    private func persistAlbumOverrides() {
        if let data = try? JSONEncoder().encode(albumOverrides) {
            defaults.set(data, forKey: Self.albumKey)
        }
    }

    private func persistSleepPreset() {
        if let data = try? JSONEncoder().encode(sleepPreset.clamped()) {
            defaults.set(data, forKey: Self.sleepKey)
        }
    }
}
