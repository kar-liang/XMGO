import Foundation
import MediaPlayer
import UIKit

/// Lock-screen / headphone media integration, the native equivalent of
/// upstream `lib/services/system_media_service.dart` (558 lines, built on
/// the audio_service package). On iOS this is just MPNowPlayingInfoCenter
/// + MPRemoteCommandCenter; the metadata fallbacks upstream implements
/// (track fields first, then observed/album-cache values) collapse to the
/// Track model's own fields, which Track.fromApi already fills from the
/// album when the payload omits them.
///
/// Remote-command handlers are delivered by MPRemoteCommandCenter on the
/// main queue, so the engine callbacks are invoked through
/// MainActor.assumeIsolated (documented delivery queue; if that ever
/// changed, the fallback would be a crash in debug builds only — the
/// callbacks themselves are cheap state mutations).
final class NowPlayingController {
    // Engine callbacks, wired once by PlayerEngine.
    var onPlay: (@MainActor () -> Void)?
    var onPause: (@MainActor () -> Void)?
    var onTogglePlayPause: (@MainActor () -> Void)?
    var onNextTrack: (@MainActor () -> Void)?
    var onPreviousTrack: (@MainActor () -> Void)?
    var onSeek: (@MainActor (TimeInterval) -> Void)?
    var onRateChange: (@MainActor (Double) -> Void)?

    private let infoCenter = MPNowPlayingInfoCenter.default()
    private let commandCenter = MPRemoteCommandCenter.shared()
    private var configured = false
    private var artworkTrackId: String?
    private var artworkTask: Task<Void, Never>?

    // MARK: Command registration

    func configure() {
        guard !configured else { return }
        configured = true

        commandCenter.playCommand.addTarget { [weak self] _ in
            self?.dispatch { $0.onPlay?() }
            return .success
        }
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            self?.dispatch { $0.onPause?() }
            return .success
        }
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.dispatch { $0.onTogglePlayPause?() }
            return .success
        }
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            self?.dispatch { $0.onNextTrack?() }
            return .success
        }
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            self?.dispatch { $0.onPreviousTrack?() }
            return .success
        }
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            self?.dispatch { $0.onSeek?(position) }
            return .success
        }
        // Batch 11: the skip-forward / skip-backward interval commands
        // are deliberately NOT registered — the 15-second skip feature
        // was removed by user decision, so the lock screen offers only
        // play / pause / previous / next / seek / rate.
        commandCenter.skipForwardCommand.isEnabled = false
        commandCenter.skipBackwardCommand.isEnabled = false
        commandCenter.changePlaybackRateCommand.supportedPlaybackRates =
            [0.5, 0.75, 1, 1.25, 1.5, 2, 3] as [NSNumber]
        commandCenter.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else {
                return .commandFailed
            }
            let rate = Double(event.playbackRate)
            self?.dispatch { $0.onRateChange?(rate) }
            return .success
        }
    }

    /// Remote events arrive on the main queue; run the callback as a
    /// MainActor-isolated call on the controller (which forwards to the
    /// engine's own MainActor callbacks).
    private func dispatch(_ body: @MainActor (NowPlayingController) -> Void) {
        MainActor.assumeIsolated { body(self) }
    }

    // MARK: Info updates

    /// Pushes the full now-playing state. Called by PlayerEngine on track
    /// changes, play/pause transitions and (throttled) position ticks.
    ///
    /// Batch 14: this now also drives MPNowPlayingInfoCenter.playbackState
    /// (and stamps the info dictionary as audio media). Batches 1–13 only
    /// ever wrote nowPlayingInfo and never touched playbackState, so as
    /// far as the system was concerned this app was never "the now
    /// playing app" — the Dynamic Island's tap-through routing keys off
    /// playbackState, which is the prime suspect for the island tapping
    /// through to nothing while MeloX (same system surface, state set)
    /// routes into the app. The engine already funnels every play /
    /// pause / track-change through this method and stop through
    /// clear(), so syncing here covers all transitions with no engine
    /// changes.
    func update(track: Track?, isPlaying: Bool, rate: Double,
                position: TimeInterval, duration: TimeInterval,
                canNext: Bool, canPrevious: Bool) {
        commandCenter.nextTrackCommand.isEnabled = canNext
        commandCenter.previousTrackCommand.isEnabled = canPrevious
        commandCenter.changePlaybackRateCommand.isEnabled = track != nil

        guard let track else {
            clear()
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, position),
            MPNowPlayingInfoPropertyIsLiveStream: false,
            MPNowPlayingInfoPropertyMediaType:
                MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        // Keep any artwork already fetched for this track; fetch otherwise.
        if artworkTrackId == track.id,
           let existing = infoCenter.nowPlayingInfo?[MPMediaItemPropertyArtwork] {
            info[MPMediaItemPropertyArtwork] = existing
        }
        infoCenter.nowPlayingInfo = info
        // Batch 14: keep the system playback state in lockstep with
        // the info dictionary (see the note on update above).
        infoCenter.playbackState = isPlaying ? .playing : .paused
        if artworkTrackId != track.id {
            loadArtwork(for: track)
        }
    }

    func clear() {
        artworkTask?.cancel()
        artworkTrackId = nil
        infoCenter.nowPlayingInfo = nil
        // Batch 14: a stopped player must say so — with no track the
        // system should no longer route the island / lock screen here.
        infoCenter.playbackState = .stopped
        commandCenter.nextTrackCommand.isEnabled = false
        commandCenter.previousTrackCommand.isEnabled = false
        commandCenter.changePlaybackRateCommand.isEnabled = false
    }

    // MARK: Artwork

    private func loadArtwork(for track: Track) {
        artworkTask?.cancel()
        artworkTrackId = track.id
        guard let url = track.coverUrl else { return }
        let trackId = track.id
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data) else { return }
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            await MainActor.run { [weak self] in
                guard let self, self.artworkTrackId == trackId,
                      var info = self.infoCenter.nowPlayingInfo else { return }
                info[MPMediaItemPropertyArtwork] = artwork
                self.infoCenter.nowPlayingInfo = info
            }
        }
    }
}
