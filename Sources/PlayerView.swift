import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI

/// Full-screen player + mini player. Batch 4 ported the subset of
/// upstream `lib/pages/player_panel.dart` (cover, title, draggable
/// progress, transport, speed / sleep-timer / queue / skip panels).
/// Batch 7 restyles the full-screen page in the Apple Music (iOS 26)
/// player language — the same design language MeloX uses: an ambient
/// background washed from the cover's average colour, a large cover
/// that breathes with play/pause, a thin progress bar with remaining
/// time and a quality badge, large white transport glyphs, a system
/// volume row, and a bottom icon row. The mini player is unchanged
/// since batch 4. Design is re-implemented here; no third-party
/// player code is used.
///
/// Batch 11 (user-confirmed detail pass):
/// - Presented full-screen (RootTabView uses fullScreenCover), the
///   ambient wash reaches every edge; there is no close button —
///   dismissal is the system zoom transition (batch 22 item 5):
///   a downward drag shrinks the page into a rounded card over
///   the home page, and tapping the grabber dismisses the same way.
/// - The manuscript page is gone (feature dropped), as are the
///   15-second skip buttons, the loop-mode picker and the like button.
///   Transport is exactly previous / play-pause / next.
/// - Bottom row is comments / AirPlay / queue as bare white glyphs.
/// - The quality badge is a real switcher (batch 13: a native Menu
///   on the badge itself, listing the tiers the track actually
///   offers); the sleep timer no longer shows a countdown capsule
///   in the badge slot.
/// - The queue is no longer a sheet: it morphs in place — the cover
///   flies into a compact header thumbnail and the queue list fades
///   in below it, transport staying put. (Batch 11 did this with
///   matchedGeometryEffect, batch 21 replaced it with a page-switch
///   approximation, batch 23 restored the morph per frame-tracked
///   MeloX data — but 0.5.2 frame-tracking showed the cover fading
///   out with a 0.13–0.17s gap of no cover, so batch 24 rebuilt it
///   on MeloX's overlay structure: one cover rendered once, flown
///   between measured frames, never faded. See queueMorphAnimation.)
///
/// Batch 15 (0.4.2): the spacing system is rebuilt around a single
/// inter-block gap (see Layout below) with the leftover space split
/// evenly above and below the block column.

/// Batch 21: layout rebuilt to MeloX's source values —
/// (the batch-21 manual pull-to-dismiss offset wrapper is gone
/// since batch 22 item 5: dismissal is the system zoom transition);
/// fixed 279pt control block, flexible cover zone, 32pt margins,
/// play/pause cover breathing 0.74↔1.0 with the start-play pop;
/// the queue becomes a page switch (cover fades/scales out, list
/// in, title row shared) instead of the batch-11 matched-geometry
/// morph; AirPlay moves to the volume row; comments are a sheet.
/// (Batch 25 moved AirPlay back to the middle of the bottom row,
/// its original position; the volume row is just the slider now.)
/// (Batch 23 superseded the queue part with a matched-geometry
/// morph; batch 24 supersedes the mechanism again with MeloX's
/// overlay single-image structure — see queueMorphAnimation.)

func formatPlaybackTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded())
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, secs)
    }
    return String(format: "%d:%02d", minutes, secs)
}

/// Display name for a raw quality tier ("m4a_128" → 高品质）, shared by
/// the player's badge and the quality panel (batch 11).
func xmlyQualityLabel(_ quality: String) -> String {
    if quality.contains("_128") { return "高品质" }
    if quality.contains("_64") { return "标准品质" }
    if quality.contains("_32") || quality.contains("_24") { return "流畅品质" }
    return quality.uppercased()
}

/// Badge label plus the tier's bitrate ("m4a_128" → 高品质 · 128k),
/// used in the quality menu where several tiers can share a label.
func xmlyQualityDetail(_ quality: String) -> String {
    let label = xmlyQualityLabel(quality)
    guard let suffix = quality.split(separator: "_").last,
          Int(suffix) != nil else { return label }
    return "\(label) · \(suffix)k"
}

// MARK: - Mini player

/// The real mini player replacing the batch-1 placeholder: cover, title
/// and play/pause inside the floating glass capsule. (Batch 17: the
/// thin progress line along the bottom edge was removed by user
/// request.)
struct MiniPlayerView: View {
    @Environment(PlayerEngine.self) private var engine
    var onOpen: () -> Void
    /// Batch 22 (item 5): zoom-transition source for the full
    /// player — the cover art here is the rect the player page
    /// zooms from on present and back into on dismiss (same wiring
    /// as MeloX's MiniPlayerView / ContentView pair).
    let artworkTransitionID: String
    let artworkTransitionNamespace: Namespace.ID

    var body: some View {
        if let track = engine.currentTrack {
            HStack(spacing: 12) {
                CoverImage(url: track.coverUrl, size: 40)
                    .matchedTransitionSource(
                        id: artworkTransitionID,
                        in: artworkTransitionNamespace)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(track.artist.isEmpty ? track.album : track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let message = engine.errorMessage {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel(message)
                }
                Button {
                    engine.togglePlayPause()
                } label: {
                    // Batch 27: symbol swap, no buffering ring
                    // (removed 2026-12-10 at Yuan's request).
                    // Batch 69: 44pt hit target around the
                    // 20pt glyph.
                    PlayPauseMorphLabel(
                        isPlaying: engine.isPlaying,
                        glyphSize: 20
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button {
                    engine.next()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.body)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            // No own glass capsule: this view is hosted in
            // .tabViewBottomAccessory, whose container already provides
            // the Liquid Glass background above the tab bar. A second
            // capsule here is what overlapped the tab bar in v1.0-3
            // (when the mini player was a safeAreaInset overlay).
            .contentShape(Rectangle())
            .onTapGesture { onOpen() }
        }
    }
}

/// Cached cover thumbnail with a neutral placeholder (used by both the
/// mini player and the full player).
struct CoverImage: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        CachedImage(url: url, maxPixel: max(256, Int(size * 3))) {
            ZStack {
                Color.secondary.opacity(0.15)
                Image(systemName: "waveform")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18))
    }
}

// MARK: - Ambient background (batch 7)

/// Average-colour extraction for the ambient background: the cover is
/// drawn into a 1×1 RGBA bitmap context with high-quality interpolation
/// (which averages it), slightly darkened for white-text legibility.
/// Cached per track id; any failure keeps the neutral fallback.
@MainActor
@Observable
final class CoverColorExtractor {
    private(set) var color: Color = CoverColorExtractor.fallback

    @ObservationIgnored private var currentKey: String?
    @ObservationIgnored private static var cache: [String: Color] = [:]

    static let fallback = Color(red: 0.15, green: 0.15, blue: 0.17)

    func update(track: Track?) {
        guard let track, let url = track.coverUrl else {
            currentKey = nil
            color = Self.fallback
            return
        }
        let key = track.id
        if key == currentKey { return }
        currentKey = key
        if let cached = Self.cache[key] {
            color = cached
            return
        }
        Task { [weak self] in
            let extracted = await Self.extract(from: url)
            guard let self, self.currentKey == key else { return }
            if let extracted {
                Self.cache[key] = extracted
                self.color = extracted
            }
        }
    }

    private nonisolated static func extract(from url: URL) async -> Color? {
        guard let data = await DiskImageCache.data(for: url),
              let image = UIImage(data: data),
              let cgImage = image.cgImage else { return nil }
        var pixel: [UInt8] = [0, 0, 0, 255]
        let drawn = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        return Color(red: Double(pixel[0]) / 255 * 0.8,
                     green: Double(pixel[1]) / 255 * 0.8,
                     blue: Double(pixel[2]) / 255 * 0.8)
    }
}

/// The full-screen ambient wash: black base + a gradient from the
/// cover colour down to near-black, crossfaded per track.
private struct AmbientBackground: View {
    let color: Color
    let seed: String

    var body: some View {
        ZStack {
            Color.black
            LinearGradient(
                colors: [color, color.opacity(0.5), Color.black.opacity(0.94)],
                startPoint: .top, endPoint: .bottom)
                .id(seed)
                .transition(.opacity)
        }
        // Batch 22: crossfade duration aligned to MeloX — its
        // artwork-driven palette crossfade is easeInOut 0.8
        // (NowPlayingBackground), up from our ad-hoc 0.6.
        .animation(.easeInOut(duration: 0.8), value: seed)
        .ignoresSafeArea()
    }
}

// MARK: - System volume (batch 14: custom slider) + AirPlay wrapper

/// Artwork for the custom volume slider: a 5pt rounded track (solid
/// white for the elapsed side, white at 30% for the remainder) and a
/// 44×26 white capsule thumb — the MeloX / Apple Music volume look.
/// Generated once as images because UISlider only takes its track /
/// thumb styling from images.
private enum VolumeSliderArtwork {
    static let thumb: UIImage = {
        let size = CGSize(width: 44, height: 26)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor.white.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size),
                         cornerRadius: size.height / 2).fill()
        }
    }()

    static let minimumTrack: UIImage = trackImage(color: .white)
    static let maximumTrack: UIImage =
        trackImage(color: UIColor.white.withAlphaComponent(0.3))

    private static func trackImage(color: UIColor) -> UIImage {
        let size = CGSize(width: 12, height: 5)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size),
                         cornerRadius: size.height / 2).fill()
        }
        return image.resizableImage(
            withCapInsets: UIEdgeInsets(top: 0, left: 3, bottom: 0, right: 3),
            resizingMode: .stretch)
    }
}

/// A UISlider bound to the system output volume, replacing the
/// MPVolumeView slider (batch 7–13). Two batches of alignment fixes
/// could not put MPVolumeView's internal slider on the same midline
/// as the SwiftUI speaker glyphs — its internal layout is not
/// adjustable — so the slider is ours now and the glyphs and the
/// track centre by construction. Reads come from
/// AVAudioSession.outputVolume, kept current by KVO (hardware volume
/// buttons included); writes go through the standard hidden
/// MPVolumeView trick — its internal UISlider is bound to the system
/// volume, so setting it sets the output volume. The MPVolumeView
/// itself sits in the hierarchy at 1×1, effectively invisible.
private final class SystemVolumeSliderView: UIView {
    private let slider = UISlider()
    private let routeView = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private var volumeObservation: NSKeyValueObservation?
    private var isDragging = false
    /// Batch 26 (item 5): the engine, so the first touch on the
    /// slider can activate the audio session before the first
    /// write (see activateSessionForVolume). Weak: the engine
    /// outlives this view and never references it back.
    weak var engine: PlayerEngine?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        routeView.alpha = 0.01
        routeView.showsRouteButton = false
        addSubview(routeView)

        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.setThumbImage(VolumeSliderArtwork.thumb, for: .normal)
        slider.setMinimumTrackImage(VolumeSliderArtwork.minimumTrack, for: .normal)
        slider.setMaximumTrackImage(VolumeSliderArtwork.maximumTrack, for: .normal)
        slider.addTarget(self, action: #selector(sliderValueChanged),
                         for: .valueChanged)
        slider.addTarget(self, action: #selector(sliderDragBegan),
                         for: .touchDown)
        slider.addTarget(self, action: #selector(sliderDragEnded),
                         for: [.touchUpInside, .touchUpOutside, .touchCancel])
        addSubview(slider)

        slider.value = AVAudioSession.sharedInstance().outputVolume
        volumeObservation = AVAudioSession.sharedInstance().observe(
            \.outputVolume, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.syncFromSystem() }
            }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { volumeObservation?.invalidate() }

    override func layoutSubviews() {
        super.layoutSubviews()
        slider.frame = bounds
        // Full-size (but 1% alpha, behind our slider) so its internal
        // UISlider lays out exactly like a normal MPVolumeView's and
        // the write path behaves identically.
        routeView.frame = bounds
    }

    /// Last value the user wrote by dragging. After a drag ends,
    /// AVAudioSession.outputVolume can still report the pre-drag
    /// value for a while (the MPVolumeView write propagates
    /// asynchronously), and an immediate syncFromSystem() would snap
    /// the thumb back to the old value — the batch 26 item 4 bug:
    /// 30fps frame analysis shows the thumb follows the finger
    /// smoothly, then jumps back within one frame of release and
    /// never recovers, because the KVO callbacks fired during the
    /// drag were all discarded by the isDragging guard and no later
    /// callback corrects the stale snap-back.
    private var lastWrittenVolume: Float?
    /// Until when post-drag system reads are distrusted.
    private var settleUntil: Date?

    /// Hardware buttons / Control Centre moved the volume: follow,
    /// unless the user is mid-drag on this very slider, or the
    /// system value has not yet caught up with the user's last drag.
    private func syncFromSystem() {
        guard !isDragging else { return }
        let value = AVAudioSession.sharedInstance().outputVolume
        if let last = lastWrittenVolume {
            if abs(value - last) > 0.02 {
                // System hasn't converged to the dragged value yet.
                // Inside the post-drag grace window the read is
                // stale: ignore it. After the window, trust the
                // system (the write may have failed).
                if let until = settleUntil, Date() < until { return }
                lastWrittenVolume = nil
                settleUntil = nil
            } else {
                // Converged: the drag is confirmed; clear the guard.
                lastWrittenVolume = nil
                settleUntil = nil
            }
        }
        if abs(slider.value - value) > 0.001 { slider.value = value }
    }

    @objc private func sliderValueChanged() {
        // Batch 26 (item 5): belt-and-braces — the session is
        // normally already live from sliderDragBegan, but a value
        // change without a preceding touchDown (e.g. an
        // accessibility/trackpad path) must not write into a
        // never-activated session either. No-op once active.
        engine?.activateSessionForVolume()
        lastWrittenVolume = slider.value
        setSystemVolume(slider.value)
    }

    @objc private func sliderDragBegan() {
        // Batch 26 (item 5): first touch on the slider — activate
        // the audio session BEFORE the first write. On a cold
        // start the session has never been active, and the
        // MPVolumeView write silently does nothing in that state.
        engine?.activateSessionForVolume()
        isDragging = true
    }

    @objc private func sliderDragEnded() {
        isDragging = false
        // Do NOT sync from system here: outputVolume may still be
        // the pre-drag value, and that stale read is what snapped
        // the thumb back. The slider already shows the last written
        // value; settle by re-reading once the grace window ends.
        settleUntil = Date().addingTimeInterval(1.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.syncFromSystem()
        }
    }

    private func setSystemVolume(_ value: Float) {
        guard let systemSlider = routeView.subviews
            .compactMap({ $0 as? UISlider }).first else { return }
        systemSlider.value = value
        systemSlider.sendActions(for: .valueChanged)
    }
}

private struct SystemVolumeSlider: UIViewRepresentable {
    /// Batch 26 (item 5): the engine, handed to the view so the
    /// first touch on the slider can activate the audio session.
    let engine: PlayerEngine

    func makeUIView(context: Context) -> SystemVolumeSliderView {
        let view = SystemVolumeSliderView(frame: .zero)
        view.engine = engine
        return view
    }

    func updateUIView(_ uiView: SystemVolumeSliderView, context: Context) {}
}

private struct AirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .white
        view.backgroundColor = .clear
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Full player

/// Batch 27: one play/pause control for the mini player, the
/// player page and the home now-playing row (HomeView also uses
/// it, so this type is internal, not private).
///
/// Batch 27 first shipped a true morph here — a custom Shape
/// interpolating the play triangle into the pause bars. On
/// device (0.5.6-89) it rendered as a single diagonal slash
/// in the playing state at all three call sites: pixel
/// measurement of the screenshot shows exactly the stroked
/// lower edge of the play triangle (slope -0.566, 29.5°,
/// length 154px at the 58pt glyph, ~2.3pt stroke) with no
/// fill and no other edge, while the path math itself checks
/// out at every progress (both quads non-degenerate, two
/// proper bars at progress 1). The failure is in the
/// animated-Shape rendering layer — prime suspect is the
/// degenerate right-quad subpath (all four points identical
/// at progress 0) corrupting the CGPath — and it cannot be
/// verified locally (no Swift compiler, no device), so the
/// morph is reverted to the proven 0.5.5 approach: the plain
/// play.fill ↔ pause.fill symbol replace
/// (.replace.downUp.wholeSymbol, speed 1.6, snappy 0.2), the
/// same pair MeloX's mini player and transport use. Kept from
/// batch 27: the glyph stays put while buffering instead of
/// the old branch swap that crossfaded the triangle and the
/// spinner on top of each other (and, with the transient
/// .paused in between, flashed ▶ → spinner → ▶ → spinner).
/// The buffering ring itself was removed 2026-12-10 at
/// Yuan's request — no spinner at all while loading.
struct PlayPauseMorphLabel: View {
    var isPlaying: Bool
    var glyphSize: CGFloat

    var body: some View {
        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: glyphSize))
            // 0.5.5 (MeloX): play/pause glyph swap uses the
            // symbol replace transition with a snappy 0.2,
            // not a hard cut.
            .contentTransition(.symbolEffect(
                .replace.downUp.wholeSymbol,
                options: .speed(1.6)))
            .animation(.snappy(duration: 0.2, extraBounce: 0),
                       value: isPlaying)
            .frame(width: glyphSize, height: glyphSize)
    }
}

struct PlayerView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(PlaybackSettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss
    /// Batch 22 (item 5): zoom-transition identity, shared with
    /// the mini player's artwork source (RootTabView owns the
    /// namespace). The zoom transition is what gives the cover its
    /// system interactive dismiss — the page shrinks into a rounded
    /// card over the home page, MeloX-style — so there is no manual
    /// drag handling left in this file.
    let artworkTransitionID: String
    let artworkTransitionNamespace: Namespace.ID

    @State private var panel: Panel?
    @State private var showComments = false
    /// Batch 46: AI manuscript. Batch 65: no longer a sheet —
    /// the manuscript is a resident layer in the cover zone
    /// (same logic as the queue): the flying cover morphs to
    /// a small header thumbnail and the lyrics-style lines
    /// fill the zone, controls untouched (Yuan, 2026-12-15).
    @State private var showManuscript = false
    /// Queue shown by switching the cover zone in place (batch 11:
    /// sheet-less; batch 23: matched-geometry morph into the
    /// queue header thumbnail, replacing the batch-21 page
    /// switch). Batch 23's matchedGeometryEffect pair did NOT
    /// produce a continuous morph on device (0.5.2 frame-tracked:
    /// the cover faded out, the screen had no cover for
    /// 0.13–0.17s, then the thumbnail faded in) — the source was
    /// destroyed by the branch swap and the destination was
    /// delayed and faded by its insertion transition. Batch 24
    /// rebuilds it on MeloX's overlay structure: the two layout
    /// slots are invisible placeholders that only MEASURE their
    /// frames (bigFullFrame / thumbFrame, stable across play
    /// state), and ONE cover is rendered in the zone and flown
    /// between the measured frames — never removed, never faded,
    /// only its frame interpolates.
    @State private var showQueue = false
    @State private var bigFullFrame = CGRect.zero
    @State private var thumbFrame = CGRect.zero
    /// Batch 65: the manuscript header's thumbnail slot,
    /// measured like the queue's thumbFrame.
    @State private var manuscriptThumbFrame = CGRect.zero
    @State private var scrubbing = false
    @State private var scrubPosition: Double = 0
    @State private var extractor = CoverColorExtractor()
    /// Cover scale for the MeloX play/pause breathing (batch 21):
    /// 0.74 paused, 1.0 playing. It insets the flying cover's
    /// frame (batch 24); the start-play pop moved to bounceScale
    /// (a scaleEffect, like MeloX's bounceScale) so the morph
    /// frame and the pop never fight over one value.
    @State private var coverScale: CGFloat = 0.74
    /// Start-play pop (MeloX bounceScale): 1.055 mid-pop, driven
    /// by a .task(id: shouldBounce) so its transactions stay
    /// separate from the frame animations.
    @State private var bounceScale: CGFloat = 1

    private enum Panel: String, Identifiable {
        case speed, sleep, skip
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            pageContent
                .sheet(item: $panel) { panel in
                    switch panel {
                    case .speed: SpeedPanel()
                    case .sleep: SleepPanel()
                    case .skip: SkipPanel()
                    }
                }
                // Batch 21 (item 6): comments are presented as a
                // sheet now, not a navigation push. TrackCommentsView
                // navigates internally (NavigationLink to the
                // replies page), so the sheet wraps it in its own
                // NavigationStack to keep reply browsing working.
                .sheet(isPresented: $showComments) {
                    if let track = engine.currentTrack {
                        NavigationStack {
                            TrackCommentsView(track: track)
                        }
                    }
                }
                .onAppear {
                    extractor.update(track: engine.currentTrack)
                    engine.refreshAvailableQualities()
                }
                .onChange(of: engine.currentTrack?.id) { _, _ in
                    scrubbing = false
                    extractor.update(track: engine.currentTrack)
                    engine.refreshAvailableQualities()
                }
                // Batch 22 (item 4): the player page going away is
                // one of the two deferred yield points for the
                // audio session — if playback is already paused,
                // give audio focus back now (playing is a no-op:
                // the mini player keeps playing after dismiss).
                // Sheet presentations do not trigger this: the
                // page stays in the hierarchy under a sheet.
                .onDisappear {
                    engine.deactivateSessionIfPaused()
                }
        }
    }

    /// The whole page — ambient background + content. Batch 22
    /// (item 2): the tick-frequency reads (engine.position) live in
    /// ProgressSectionView, so PlayerView.body is rebuilt only on
    /// structural or infrequent changes (track, play/pause, queue,
    /// quality, status), never on a progress tick. Batch 22
    /// (item 5): no manual offset wrapper any more — dismissal is
    /// the system zoom transition (see RootTabView), so this view
    /// is never translated by hand.
    private var pageContent: some View {
        ZStack {
            AmbientBackground(
                color: extractor.color,
                seed: engine.currentTrack?.id ?? "none")
            if let track = engine.currentTrack {
                playerPage(track: track)
            } else {
                emptyState
            }
        }
    }

    // MARK: Main page (cover state ⇄ queue state)

    /// Batch 21 layout, taken from MeloX's player source values
    /// (see README batch 21 item 2): NOT an even stack. The bottom
    /// control block is a fixed `coreHeight` (279); the cover zone
    /// takes everything above it, with the title row pinned to the
    /// zone's bottom and the leftover height absorbed by flexible
    /// spacers around the cover (min 8 above, min 22 below) — that
    /// elasticity is what produces MeloX's large cover→title gap.
    /// Page side margins are 32. The cover side follows MeloX's
    /// formula min(contentWidth + 16, height − coreHeight − 92),
    /// additionally clamped to the zone height so the title row
    /// always fits, with a floor for very small screens.
    private enum Layout {
        static let horizontalPadding: CGFloat = 32
        /// Grabber strip: 60×5 capsule, 8 top padding, 34 total.
        static let grabberHeight: CGFloat = 34
        /// Top inset (batch 22 item 1): MeloX's content starts
        /// ~10pt lower than a NavigationStack's content top —
        /// its grabber capsule centre sits at 81.3pt, ours at
        /// 71.5pt without this inset. The zone shrinks by the
        /// same amount, so the bottom-anchored control block
        /// does not move.
        static let topInset: CGFloat = 10
        /// Fixed height of the whole control block:
        /// progress 52 + 19 + transport 82 + 31 + volume 42
        /// + 3 + bottom row 50 = 279.
        static let coreHeight: CGFloat = 279
        static let bottomPadding: CGFloat = 3
        static let progressHeight: CGFloat = 52
        static let progressToTransport: CGFloat = 19
        static let transportHeight: CGFloat = 82
        static let transportToVolume: CGFloat = 31
        static let volumeHeight: CGFloat = 42
        static let volumeToBottom: CGFloat = 3
        static let bottomRowHeight: CGFloat = 50
    }

    /// Queue morph (batch 23/24): MeloX does NOT cross-fade the
    /// cover out. Frame-tracked (30fps, playing 392pt / paused
    /// 293pt): the cover is ONE element flying diagonally from the
    /// centre into the queue header's thumbnail (~72pt) in ~0.3s,
    /// fast start + soft landing, never fading (blue intensity
    /// flat through the flight); the list fades in trailing the
    /// flight and settles ~0.35s after the tap. MeloX's spec
    /// (MotionSpec.appleMusic26 page): selection .smooth(0.30),
    /// queue opacity cubicBezier(0.42, 0, 0.58, 1) 0.30 with a
    /// 0.10s entrance delay, spatial spring interpolatingSpring
    /// (mass 1, stiffness 350, damping 40).
    ///
    /// Batch 23 implemented this as a matchedGeometryEffect pair
    /// (big cover source / header thumbnail destination). It did
    /// NOT hold on device: the source was destroyed by the
    /// if/else branch swap and the destination was delayed and
    /// faded by its insertion transition, so the cover faded out,
    /// the screen had no cover for 0.13–0.17s, then the thumbnail
    /// faded in — and the list came in ~0.17s late instead of
    /// 0.10s. Batch 24 follows MeloX's actual structure instead:
    /// the artwork page and the song header both render their
    /// artwork slot as an empty placeholder (showsArtwork false)
    /// that only measures its frame, the queue page is resident
    /// (opacity-driven, no insertion transition), and ONE artwork
    /// (NowPlayingPortraitArtwork) is rendered in an overlay and
    /// flown between the measured frames — the frame change is
    /// animated by the selection .smooth(0.30), the cover never
    /// carries opacity. Only the numbers are borrowed; the
    /// implementation is ours.
    private static let coverZoneSpace = "xmgoCoverZone"
    private static let queueMorphAnimation =
        Animation.smooth(duration: 0.30)
    private static let queueListEntrance =
        Animation.timingCurve(0.42, 0, 0.58, 1, duration: 0.30)
            .delay(0.10)
    private static let queueListExit =
        Animation.timingCurve(0.42, 0, 0.58, 1, duration: 0.30)

    /// MeloX-style measurement guard: only record a frame that is
    /// real and moved by more than 0.5pt, so the measurement
    /// feedback never loops.
    private static func frameChanged(_ old: CGRect, _ new: CGRect) -> Bool {
        guard new.width.isFinite, new.height.isFinite,
              new.minX.isFinite, new.minY.isFinite,
              new.width > 0, new.height > 0 else { return false }
        let tolerance: CGFloat = 0.5
        return abs(old.minX - new.minX) > tolerance
            || abs(old.minY - new.minY) > tolerance
            || abs(old.width - new.width) > tolerance
            || abs(old.height - new.height) > tolerance
    }

    private func playerPage(track: Track) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let contentWidth = width - Layout.horizontalPadding * 2
            // Batch 22 (item 1): the zone is the height left after
            // the grabber, the true 279 + 3 control block and the
            // MeloX top inset — nothing else. The column now fills
            // the container exactly, so there is no slack left for
            // the frame to centre away (the old .frame default
            // pushed the whole column ~26pt down).
            let zoneHeight = max(0, height - Layout.topInset
                                 - Layout.grabberHeight
                                 - Layout.coreHeight - Layout.bottomPadding)
            let side = coverSide(contentWidth: contentWidth,
                                 height: height, zoneHeight: zoneHeight)
            VStack(spacing: 0) {
                dragHandle
                coverZone(track: track, height: zoneHeight, side: side,
                          width: contentWidth)
                controlBlock
            }
            .padding(.horizontal, Layout.horizontalPadding)
            .padding(.top, Layout.topInset)
            .frame(width: width, height: height, alignment: .top)
        }
    }

    private func coverSide(contentWidth: CGFloat, height: CGFloat,
                           zoneHeight: CGFloat) -> CGFloat {
        let byWidth = contentWidth + 16
        let byHeight = height - Layout.coreHeight - 92
        let byZone = zoneHeight - 92
        return max(120, min(byWidth, byHeight, byZone))
    }

    /// Batch 22 (item 5): the grabber is a tap target now, like
    /// MeloX's dismissalHandle — the drag itself belongs to the
    /// system zoom transition, which shrinks the page into a card
    /// over the home page. No manual gesture here any more.
    private var dragHandle: some View {
        Capsule()
            .fill(Color.white.opacity(0.35))
            .frame(width: 60, height: 5)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, minHeight: Layout.grabberHeight,
                   alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { dismiss() }
            .accessibilityLabel("收起播放器")
            .accessibilityAction { dismiss() }
    }

    /// The zone between the grabber and the control block. Normal
    /// state: the cover, centred by two flexible spacers, with the
    /// title row pinned to the zone's bottom. Queue state: the
    /// cover flies into the thumbnail in the pinned queue header
    /// and the list fades in trailing it; the title row stays —
    /// it is the shared element that connects the two states
    /// (batch 21 item 7).
    ///
    /// Batch 24 (0.5.3): MeloX's overlay structure. The artwork
    /// slot and the queue layer are BOTH resident — the artwork
    /// slot is an invisible placeholder that only measures the
    /// stable full-size big frame, the queue layer fades on
    /// opacity (no insertion transition — the old transition is
    /// what delayed and faded the destination thumbnail), and ONE
    /// cover (flyingCover) is rendered on top and flown between
    /// the measured frames. Nothing is ever removed, so there is
    /// no removal fade and no gap with no cover.
    private func coverZone(track: Track, height: CGFloat, side: CGFloat,
                           width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack {
                // Artwork slot: resident, invisible — it only
                // measures the stable full-size frame (side × side,
                // unscaled so it never moves with play state).
                VStack(spacing: 0) {
                    Spacer(minLength: 8)
                    Color.clear
                        .frame(width: side, height: side)
                        .onGeometryChange(for: CGRect.self, of: { proxy in
                            proxy.frame(in: .named(Self.coverZoneSpace))
                        }) { frame in
                            if Self.frameChanged(bigFullFrame, frame) {
                                bigFullFrame = frame
                            }
                        }
                    Spacer(minLength: 22)
                }
                // Queue layer: resident, opacity-driven. The
                // directional curves live on the list itself
                // (entrance: cubicBezier 0.30 + 0.10s delay; exit:
                // same curve, no delay) — a plain showQueue toggle
                // drives both, so the cover morph's .smooth(0.30)
                // never has to share a transaction with them.
                queueList
                    .opacity(showQueue ? 1 : 0)
                    .animation(showQueue ? Self.queueListEntrance
                                         : Self.queueListExit,
                               value: showQueue)
                    .allowsHitTesting(showQueue)
                    .accessibilityHidden(!showQueue)
                // Manuscript layer (batch 65): resident and
                // opacity-driven exactly like the queue layer;
                // the flying cover lands on its header slot.
                manuscriptLayer(track: track)
                    .opacity(showManuscript ? 1 : 0)
                    .animation(showManuscript ? Self.queueListEntrance
                                              : Self.queueListExit,
                               value: showManuscript)
                    .allowsHitTesting(showManuscript)
                    .accessibilityHidden(!showManuscript)
                // The one flying cover (see flyingCover).
                flyingCover(track: track, zoneWidth: width,
                            zoneHeight: height, side: side)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coordinateSpace(name: Self.coverZoneSpace)
            // Batch 65: in manuscript mode the title lives in
            // the manuscript header (beside the small cover),
            // so the shared title row fades out — its height
            // stays, keeping the zone arithmetic unchanged.
            titleRow(track: track)
                .opacity(showManuscript ? 0 : 1)
                .animation(.easeInOut(duration: 0.25), value: showManuscript)
                .allowsHitTesting(!showManuscript)
                .accessibilityHidden(showManuscript)
        }
        .frame(height: height)
    }

    /// The fixed-height control block (279 + 3 bottom padding).
    /// Batch 22 (item 1): the 19/31/3 gaps used to be
    /// `.padding(.top, …)` swallowed INSIDE the sections' fixed
    /// `.frame(height:)` — padding is laid out before the frame
    /// fixes the height, so the gaps never added up: the block
    /// was really 52+82+42+50+3 = 229, not 279, and the column
    /// came up 53pt short. The gaps are now real spacers between
    /// the sections (MeloX's structure), so the block is truly
    /// 279 + 3 and the zone arithmetic above holds. The status
    /// line is NOT part of the fixed stack — it floats as an
    /// overlay above the block, so an error appearing never
    /// shifts the layout.
    private var controlBlock: some View {
        VStack(spacing: 0) {
            ProgressSectionView(scrubbing: $scrubbing,
                                scrubPosition: $scrubPosition)
                .frame(height: Layout.progressHeight)
            Color.clear.frame(height: Layout.progressToTransport)
            transportSection
                .frame(height: Layout.transportHeight)
            Color.clear.frame(height: Layout.transportToVolume)
            volumeRow
                .frame(height: Layout.volumeHeight)
            Color.clear.frame(height: Layout.volumeToBottom)
            bottomBar
                .frame(height: Layout.bottomRowHeight)
        }
        .padding(.bottom, Layout.bottomPadding)
        .overlay(alignment: .top) {
            // Guarded: the capsule background must not render when
            // there is no status to show.
            if engine.errorMessage != nil || engine.statusMessage != nil {
                statusArea
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .offset(y: -42)
            }
        }
    }

    /// The cover artwork image itself (CachedImage + 12pt rounded
    /// clip, MeloX corner radius). Batch 24: it is rendered ONCE
    /// by flyingCover — the `side` it gets is the current flight
    /// frame's width (392pt playing / 293pt paused at rest, 72pt
    /// on the queue header), so the image always fills the frame
    /// it sits in. The breathing/pop live outside this view
    /// (frame inset / scaleEffect on the flying cover).
    private func coverArtwork(track: Track, side: CGFloat) -> some View {
        CachedImage(url: track.coverUrl, maxPixel: 1200) {
            ZStack {
                Color.white.opacity(0.12)
                Image(systemName: "waveform")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// The one flying cover (batch 24, MeloX overlay structure).
    /// It is never removed and never fades: opening/closing the
    /// queue only changes which measured frame it sits in, and the
    /// frame interpolates with the 0.30 smooth. The frame already
    /// includes the play/pause breathing inset (coverScale); the
    /// start-play pop is a scaleEffect, so the two never fight.
    /// The shadow follows play state and is 0 while the queue is
    /// open (MeloX: no shadow off the artwork page). Hit testing
    /// is off (MeloX) so the queue rows under it stay tappable
    /// during the flight.
    private func flyingCover(track: Track, zoneWidth: CGFloat,
                             zoneHeight: CGFloat, side: CGFloat) -> some View {
        let frame = currentCoverFrame(zoneWidth: zoneWidth,
                                      zoneHeight: zoneHeight, side: side)
        // Batch 65: queue and manuscript are both "pane"
        // modes — the cover sits small in a header slot with
        // no shadow and no bounce in either.
        let paneOpen = showQueue || showManuscript
        return coverArtwork(track: track, side: frame.width)
            .scaleEffect(paneOpen ? 1 : bounceScale)
            // MeloX (batch 21): the shadow follows play state —
            // deep while playing (0.34 / r26 / y15), soft while
            // paused (0.18 / r14 / y8) — crossfaded by the same
            // .smooth that drives the breathing scale below.
            // Batch 24: it also fades to nothing while the queue
            // is open, so the morph carries no shadow.
            .shadow(color: .black.opacity(
                        paneOpen ? 0 : (engine.isPlaying ? 0.34 : 0.18)),
                    radius: paneOpen ? 0 : (engine.isPlaying ? 26 : 14),
                    x: 0, y: paneOpen ? 0 : (engine.isPlaying ? 15 : 8))
            .position(x: frame.midX, y: frame.midY)
            // Batch 67: key the morph on each pane flag, not
            // paneOpen — switching queue↔manuscript keeps
            // paneOpen true, so a paneOpen-keyed animation
            // never runs and the cover snaps 72↔56pt.
            .animation(Self.queueMorphAnimation, value: showQueue)
            .animation(Self.queueMorphAnimation, value: showManuscript)
            .animation(.smooth(duration: 0.48), value: engine.isPlaying)
            .allowsHitTesting(false)
            .onAppear { coverScale = engine.isPlaying ? 1 : 0.74 }
            .onChange(of: engine.isPlaying) { _, isPlaying in
                // Breathing only (frame inset, smooth 0.48 via the
                // .animation above); the pop lives in bounceScale.
                coverScale = isPlaying ? 1 : 0.74
            }
            .task(id: shouldBounce) { await animateBounce() }
    }

    /// Which frame the flying cover sits in. The big frame is the
    /// measured full-size slot inset by the breathing scale
    /// (MeloX's displayedArtworkPageFrame); the queue frame is
    /// the measured header thumbnail. Both have analytic
    /// fallbacks for the frames before the first measurement.
    private func currentCoverFrame(zoneWidth: CGFloat, zoneHeight: CGFloat,
                                   side: CGFloat) -> CGRect {
        if showManuscript {
            return manuscriptThumbFrame.width > 0 ? manuscriptThumbFrame
                : CGRect(x: 0, y: 12, width: 56, height: 56)
        }
        if showQueue {
            return thumbFrame.width > 0 ? thumbFrame
                : CGRect(x: 0, y: 12, width: 56, height: 56)
        }
        let full = bigFullFrame.width > 0
            ? bigFullFrame
            : CGRect(x: (zoneWidth - side) / 2, y: (zoneHeight - side) / 2,
                     width: side, height: side)
        let inset = full.width * (1 - coverScale) / 2
        return full.insetBy(dx: inset, dy: inset)
    }

    /// MeloX bounce gate: the pop only runs on the artwork page
    /// while playing (never on the queue thumbnail).
    private var shouldBounce: Bool {
        !showQueue && !showManuscript && engine.isPlaying
    }

    /// Start-play pop, MeloX's animateBounce: 1.055 with a fast
    /// easeOut, then a spring back to 1.0. Runs in a .task so its
    /// transactions never collide with the frame animations.
    private func animateBounce() async {
        bounceScale = 1
        guard shouldBounce else { return }
        await Task.yield()
        withAnimation(.easeOut(duration: 0.17)) {
            bounceScale = 1.055
        }
        do {
            try await Task.sleep(for: .milliseconds(170))
        } catch {
            return
        }
        withAnimation(.spring(duration: 0.42, bounce: 0.24)) {
            bounceScale = 1
        }
    }

    /// Title block (MeloX values, batch 21): title .title3
    /// semibold, subtitle .title3 at 64% white, 2pt line spacing.
    private func titleBlock(track: Track) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Text(subtitle(for: track))
                .font(.title3)
                .foregroundStyle(.white.opacity(0.64))
                .lineLimit(1)
        }
    }

    /// The glass "···" menu (kept as a glass disc per the batch-11
    /// spec). After the batch-11 cuts it holds exactly three entries:
    /// speed / sleep timer / skip intro-outro.
    private var overflowMenu: some View {
        Menu {
            Button {
                panel = .speed
            } label: {
                Label("倍速 \(speedLabel)",
                      systemImage: "gauge.with.dots.needle.33percent")
            }
            Button {
                panel = .sleep
            } label: {
                Label(sleepMenuTitle, systemImage: "timer")
            }
            Button {
                panel = .skip
            } label: {
                Label("跳过片头片尾", systemImage: "forward.frame.fill")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .glassEffect(.regular.interactive(), in: Circle())
        }
    }

    private func titleRow(track: Track) -> some View {
        HStack(alignment: .center, spacing: 14) {
            titleBlock(track: track)
            Spacer(minLength: 8)
            overflowMenu
        }
    }

    private var sleepMenuTitle: String {
        engine.sleepRequest == nil ? "定时关闭" : "定时关闭（进行中）"
    }

    // MARK: Queue state (batch 23: matched-geometry morph)

    /// Pinned queue header: the thumbnail slot is an invisible
    /// placeholder that only measures its frame (batch 24) — the
    /// flying cover lands on it. It renders NO image and carries
    /// NO matchedGeometryEffect: the old destination view was
    /// inserted with an opacity transition (delay 0.10), which is
    /// what made the thumbnail fade in separately after the gap.
    /// The header stays pinned above the scrolling list so the
    /// landing frame is always in the same place, including when
    /// the user has scrolled the queue and closes it again.
    /// Queue header title: just the album name of the current
    /// track (2026-12-10, Yuan's request — the old "播放队列"
    /// label said nothing about what is playing; the episode
    /// count was dropped at his request the same day).
    /// Track.album comes from album_title/albumTitle or the parent
    /// album's title at decode time, so it is there for directory
    /// queues; if it is ever empty, fall back to "播放队列".
    private var queueTitle: String {
        if let album = engine.currentTrack?.album, !album.isEmpty {
            return album
        }
        return "播放队列"
    }

    private var queueHeader: some View {
        HStack(spacing: 12) {
            // Batch 67 (Yuan, 2026-12-15): 56pt, same as the
            // manuscript header slot — switching panes then
            // never resizes the flying cover.
            Color.clear
                .frame(width: 56, height: 56)
                .onGeometryChange(for: CGRect.self, of: { proxy in
                    proxy.frame(in: .named(Self.coverZoneSpace))
                }) { frame in
                    if Self.frameChanged(thumbFrame, frame) {
                        thumbFrame = frame
                    }
                }
            Text(queueTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
            Spacer()
        }
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    /// The queue list fills the cover zone above the shared title
    /// row. Behaviour is unchanged since batch 11: tap a row to
    /// jump (the queue stays open), the current track is
    /// highlighted and kept scrolled into view.
    private var queueList: some View {
        VStack(spacing: 0) {
            queueHeader
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(engine.queue.tracks.enumerated()),
                                id: \.element.id) { index, track in
                            queueRow(index: index, track: track)
                                .id(index)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onAppear {
                    proxy.scrollTo(engine.queue.cursor, anchor: .center)
                }
                .onChange(of: engine.queue.cursor) { _, cursor in
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(cursor, anchor: .center)
                    }
                }
                .onChange(of: showQueue) { _, isOpen in
                    // The list is resident now (batch 24), so
                    // onAppear only fires once — re-centre on the
                    // current track each time the queue opens.
                    if isOpen {
                        proxy.scrollTo(engine.queue.cursor, anchor: .center)
                    }
                }
            }
        }
    }

    /// Manuscript layer (batch 65): header (small cover slot
    /// + title/album, Apple-Music style) over the manuscript
    /// pane. The slot only measures — the flying cover lands
    /// on it, exactly like the queue header.
    private func manuscriptLayer(track: Track) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Color.clear
                    .frame(width: 56, height: 56)
                    .onGeometryChange(for: CGRect.self, of: { proxy in
                        proxy.frame(in: .named(Self.coverZoneSpace))
                    }) { frame in
                        if Self.frameChanged(manuscriptThumbFrame, frame) {
                            manuscriptThumbFrame = frame
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle(for: track))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 12)
            .padding(.bottom, 4)
            ManuscriptPane(track: track, active: showManuscript)
        }
    }

    /// One queue row: cover + title + anchor, waveform on the current
    /// track, duration on the rest. Tap jumps playback (the queue
    /// stays open). Batch-11 correction: no swipe actions and no drag
    /// handles — the engine's removal API simply is not surfaced here.
    private func queueRow(index: Int, track: Track) -> some View {
        let isCurrent = index == engine.queue.cursor
        return Button {
            engine.playQueueItem(index)
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: track.coverUrl, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.accentColor : .white)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "waveform")
                        .foregroundStyle(Color.accentColor)
                        .symbolEffect(.variableColor.iterative,
                                      options: .repeating,
                                      isActive: engine.isPlaying)
                } else {
                    Text(formatPlaybackTime(track.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Shared sections

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 44))
                .foregroundStyle(.white.opacity(0.6))
            Text("未在播放")
                .font(.headline)
                .foregroundStyle(.white)
            Text("从首页或「我的」选一集开始听。")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.6))
        }
        .padding(.horizontal, 32)
    }

    // MARK: Progress section (isolated view — batch 22 item 2)
    //
    // This used to be a computed property on PlayerView, evaluated
    // inline inside PlayerView.body — which meant every 0.5s
    // engine progress tick (PlayerEngine's periodic time observer)
    // re-evaluated the WHOLE page tree and rebuilt the
    // PullOffsetContainer above it, so the batch-21 "drag frames
    // only invalidate a thin wrapper" isolation did not hold in
    // practice: tick rebuilds and drag frames interleaved on the
    // main thread and the layer position updated in bursts. As a
    // genuine struct view, the tick subscription lives HERE now:
    // PlayerView.body no longer reads engine.position at all, so
    // a tick re-renders only this small subtree, and a drag frame
    // invalidates only PullOffsetContainer (whose content is a
    // stable value). The scrub state still lives in PlayerView
    // and arrives as bindings — scrubbing is a user gesture, not
    // a tick, so it does not reintroduce the churn.
    private struct ProgressSectionView: View {
        @Environment(PlayerEngine.self) private var engine
        @Environment(PlaybackSettingsStore.self) private var settingsStore
        @Binding var scrubbing: Bool
        @Binding var scrubPosition: Double

        private var displayedPosition: Double {
            scrubbing ? scrubPosition : engine.position
        }

        private var progressFraction: Double {
            guard engine.duration > 0 else { return 0 }
            return min(1, max(0, displayedPosition / engine.duration))
        }

        private var remainingTime: Double {
            max(0, engine.duration - displayedPosition)
        }

        var body: some View {
            VStack(spacing: 6) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.28))
                            .frame(height: scrubbing ? 7 : 5)
                        Capsule()
                            .fill(Color.white)
                            .frame(width: geometry.size.width * progressFraction,
                                   height: scrubbing ? 7 : 5)
                        if scrubbing {
                            Circle()
                                .fill(Color.white)
                                .frame(width: 13, height: 13)
                                .offset(x: geometry.size.width * progressFraction - 6.5)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                scrubbing = true
                                let ratio = min(1, max(0, value.location.x / geometry.size.width))
                                scrubPosition = ratio * max(engine.duration, 1)
                            }
                            .onEnded { _ in
                                engine.seek(to: scrubPosition)
                                scrubbing = false
                            })
                }
                .frame(height: 22)
                HStack(alignment: .center) {
                    Text(formatPlaybackTime(displayedPosition))
                    Spacer()
                    centerBadge
                    Spacer()
                    Text("-" + formatPlaybackTime(remainingTime))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
            }
        }

        /// The centre slot under the progress bar holds only the quality
        /// badge (batch 11: the sleep-timer countdown capsule that used to
        /// alternate here was removed by user decision — timer state lives
        /// in the "···" menu). Batch 13: the badge itself is a native
        /// SwiftUI Menu — the same pop-up menu style as the title row's
        /// "···" menu — instead of the batch-11 custom QualityPanel sheet.
        /// Items are 自动 plus the tiers the current track actually
        /// offers; the inline Picker gives the current preference the
        /// system checkmark, and picking a row runs the batch-11 switch
        /// path (persist preference + re-resolve at the current position,
        /// see PlayerEngine.setPreferredQuality). The badge appears once
        /// the current track's stream has been resolved.
        @ViewBuilder
        private var centerBadge: some View {
            if let quality = engine.currentQuality {
                Menu {
                    Picker("音质", selection: qualitySelection) {
                        Text("自动（最佳可用）")
                            .tag(Optional<String>.none)
                        ForEach(qualityMenuTiers, id: \.self) { tier in
                            Text(xmlyQualityDetail(tier))
                                .tag(Optional<String>.some(tier))
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform")
                            .font(.caption2.weight(.semibold))
                        Text(xmlyQualityLabel(quality))
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .glassEffect(.regular, in: Capsule())
                }
                .accessibilityLabel("音质：\(xmlyQualityLabel(quality))，点击切换")
            }
        }

        /// Menu selection for the quality badge: reads the persisted
        /// preference, writes through the engine so a change re-resolves
        /// the playing track immediately (batch 11 semantics).
        private var qualitySelection: Binding<String?> {
            Binding(
                get: { settingsStore.global.preferredQuality },
                set: { engine.setPreferredQuality($0) })
        }

        /// The tiers the quality menu lists. Batch 14: the client's list
        /// is now same-source with playback (see XmlyClient), and as a
        /// floor the tier actually playing is always present — if the
        /// fetch raced or failed, the menu still offers 自动 plus the
        /// current tier instead of collapsing to 自动 alone.
        private var qualityMenuTiers: [String] {
            var tiers = engine.availableQualities
            if let current = engine.currentQuality, !tiers.contains(current) {
                tiers.append(current)
                tiers.sort { qualityTierRank($0) < qualityTierRank($1) }
            }
            return tiers
        }

        /// Canonical best-first order, mirroring XmlyClient.qualities.
        private func qualityTierRank(_ quality: String) -> Int {
            ["m4a_128", "m4a_64", "mp3_64", "mp3_32", "m4a_24"]
                .firstIndex(of: quality) ?? Int.max
        }
    }

    /// Batch 11: exactly three transport keys, MeloX layout — the
    /// 15-second skip buttons at both ends are gone with the feature.
    private var transportSection: some View {
        HStack(spacing: 0) {
            Spacer()
            Button {
                engine.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 36))
                    // Batch 69: 44pt hit target; the spacers
                    // absorb the extra width, glyph unchanged.
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            Spacer()
            Button {
                engine.togglePlayPause()
            } label: {
                // Batch 27: symbol swap, no buffering ring
                // (removed 2026-12-10 at Yuan's request).
                PlayPauseMorphLabel(
                    isPlaying: engine.isPlaying,
                    glyphSize: 58
                )
            }
            Spacer()
            Button {
                engine.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 36))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            Spacer()
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    private var volumeRow: some View {
        // One strict midline for the whole row: the glyphs and the
        // custom slider (batch 14, SystemVolumeSlider) share the
        // same fixed 30pt height with center alignment, so their
        // centres coincide by construction. Batch 25: the AirPlay
        // picker moved back to the middle of the bottom row (its
        // original position); the slider takes the full width
        // between the two speaker glyphs. The row itself is framed
        // to 42 by the control block.
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 14))
                .frame(width: 22, height: 30)
            SystemVolumeSlider(engine: engine)
                .frame(height: 30)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 18))
                .frame(width: 26, height: 30)
        }
        .foregroundStyle(.white.opacity(0.55))
    }

    @ViewBuilder
    private var statusArea: some View {
        if let error = engine.errorMessage {
            HStack(spacing: 10) {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Button("重试") { engine.retry() }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
            }
        } else if let status = engine.statusMessage {
            Text(status)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    /// Bottom row (batch 25, manuscript added in batch 46):
    /// comments, manuscript, AirPlay, queue — evenly spaced
    /// bare glyphs. The single exception to the bare-glyph look
    /// is the queue button's active state (queue open), which
    /// uses the MeloX filled white disc.
    private var bottomBar: some View {
        HStack(spacing: 0) {
            bareIconButton(systemImage: "text.bubble", label: "评论") {
                showComments = true
            }
            Spacer()
            manuscriptButton
            Spacer()
            AirPlayRoutePicker()
                .frame(width: 44, height: 44)
            Spacer()
            queueButton
        }
        .padding(.horizontal, 10)
    }

    private func bareIconButton(systemImage: String, label: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Batch 65: the manuscript toggle — filled white disc
    /// while the manuscript layer is open (same active look
    /// as the queue button). Opening either pane closes the
    /// other.
    private var manuscriptButton: some View {
        Button {
            showManuscript.toggle()
            if showManuscript { showQueue = false }
        } label: {
            if showManuscript {
                Image(systemName: "text.quote")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white))
            } else {
                Image(systemName: "text.quote")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("文稿")
    }

    private var queueButton: some View {
        Button {
            showQueue.toggle()
            if showQueue { showManuscript = false }
        } label: {
            if showQueue {
                Image(systemName: "list.bullet")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white))
            } else {
                Image(systemName: "list.bullet")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("队列")
    }

    private func subtitle(for track: Track) -> String {
        [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var speedLabel: String {
        let speed = engine.effectiveSpeed
        return speed == speed.rounded()
            ? "\(Int(speed))×"
            : String(format: "%g×", speed)
    }
}

// MARK: - Speed panel (upstream playback_speed_control subset)

private struct SpeedPanel: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    private let presets: [Double] = [0.75, 1, 1.25, 1.5, 2]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        ForEach(presets, id: \.self) { preset in
                            Button {
                                engine.setSpeed(preset)
                            } label: {
                                Text(label(for: preset))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(abs(engine.effectiveSpeed - preset) < 0.001
                                  ? .accentColor : .gray)
                        }
                    }
                } header: {
                    Text("常用倍速")
                } footer: {
                    // Batch 18: speed is per-album now — say so, and say
                    // when the value on screen is still the inherited
                    // default rather than this album's own.
                    if engine.speedAlbumId != nil {
                        Text(engine.hasAlbumSpeed
                             ? "倍速按专辑单独保存，只对本专辑生效。"
                             : "本专辑还没有单独的倍速，正在用默认倍速；在这里改动后只对本专辑生效。")
                    } else {
                        Text("当前没有专辑上下文，改动的是默认倍速。")
                    }
                }
                Section("自定义（0.5–3×）") {
                    Slider(
                        value: Binding(
                            get: { engine.effectiveSpeed },
                            set: { engine.setSpeed($0) }),
                        in: PlaybackSettings.speedRange, step: 0.05)
                    Text("当前 \(label(for: engine.effectiveSpeed))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("播放倍速")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func label(for speed: Double) -> String {
        speed == speed.rounded()
            ? "\(Int(speed))×"
            : String(format: "%g×", speed)
    }
}

// MARK: - Sleep panel (upstream SleepRequest UI subset)

private struct SleepPanel: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(PlaybackSettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var waitForEnd = false

    private let minuteOptions = [10, 15, 20, 30, 45, 60]

    var body: some View {
        NavigationStack {
            Form {
                if let request = engine.sleepRequest {
                    Section {
                        Label(currentDescription(request), systemImage: "timer")
                        Button("取消定时", role: .destructive) {
                            engine.cancelSleep()
                            dismiss()
                        }
                    }
                }
                Section("倒计时") {
                    Toggle("到期后播完本集再停", isOn: $waitForEnd)
                    ForEach(minuteOptions, id: \.self) { minutes in
                        Button("\(minutes) 分钟") {
                            engine.setSleep(SleepRequest(
                                mode: .afterDuration, minutes: minutes,
                                waitForEnd: waitForEnd))
                            dismiss()
                        }
                    }
                }
                Section {
                    Button("播完本集") {
                        engine.setSleep(SleepRequest(mode: .endOfTrack))
                        dismiss()
                    }
                }
            }
            .navigationTitle("定时关闭")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                waitForEnd = engine.sleepRequest?.waitForEnd
                    ?? settingsStore.sleepPreset.waitForEnd
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func currentDescription(_ request: SleepRequest) -> String {
        switch request.mode {
        case .endOfTrack:
            return "本集播完后暂停"
        case .afterDuration:
            if engine.sleepWaitingForEnd {
                return "定时已到，本集播完后暂停"
            }
            if let remaining = engine.sleepRemaining {
                return "还剩 \(formatPlaybackTime(remaining)) 后暂停"
            }
            return "倒计时 \(request.minutes) 分钟"
        }
    }
}

// Batch 13: the batch-11 QualityPanel sheet was deleted — the
// quality badge in the progress row is a native Menu now (see
// centerBadge in PlayerView above).

// MARK: - Skip intro/outro panel

private struct SkipPanel: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(PlaybackSettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if !albumId.isEmpty {
                    Section("本专辑（覆盖全局）") {
                        stepperRow(
                            title: "片头",
                            value: albumIntroBinding,
                            range: PlaybackSettings.skipRange)
                        stepperRow(
                            title: "片尾",
                            value: albumOutroBinding,
                            range: PlaybackSettings.skipRange)
                        if settingsStore.overrides(forAlbum: albumId) != nil {
                            Button("清除本专辑设置") {
                                settingsStore.clearAlbumOverride(albumId: albumId)
                            }
                        }
                        if let recommendation = settingsStore.recommendation(forAlbum: albumId) {
                            Button("应用推荐值（片头 \(recommendation.skipIntroSeconds) 秒 · 片尾 \(recommendation.skipOutroSeconds) 秒）") {
                                settingsStore.updateAlbumOverride(albumId: albumId) {
                                    $0.skipIntroSeconds = recommendation.skipIntroSeconds
                                    $0.skipOutroSeconds = recommendation.skipOutroSeconds
                                }
                            }
                        }
                    }
                }
                Section("全局") {
                    stepperRow(
                        title: "片头",
                        value: globalBinding(\.skipIntroSeconds),
                        range: PlaybackSettings.skipRange)
                    stepperRow(
                        title: "片尾",
                        value: globalBinding(\.skipOutroSeconds),
                        range: PlaybackSettings.skipRange)
                }
                if let warning {
                    Section {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                Section {
                    Text("手动拖动进度后，本集的自动跳过会停用（与原版一致）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("跳过片头片尾")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var albumId: String {
        if !engine.queue.sourceAlbumId.isEmpty { return engine.queue.sourceAlbumId }
        return engine.currentTrack?.albumId ?? ""
    }

    private var warning: String? {
        let effective = settingsStore.effective(albumId: albumId.isEmpty ? nil : albumId)
        guard engine.duration > 0,
              Double(effective.skipIntroSeconds + effective.skipOutroSeconds) >= engine.duration
        else { return nil }
        return "片头和片尾合计不小于本集时长，已关闭本集自动跳过"
    }

    private func stepperRow(title: String, value: Binding<Int>,
                            range: ClosedRange<Int>) -> some View {
        Stepper(value: value, in: range, step: 5) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value.wrappedValue) 秒")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var albumIntroBinding: Binding<Int> {
        Binding(
            get: {
                settingsStore.overrides(forAlbum: albumId)?.skipIntroSeconds
                    ?? settingsStore.effective(albumId: albumId).skipIntroSeconds
            },
            set: { value in
                settingsStore.updateAlbumOverride(albumId: albumId) {
                    $0.skipIntroSeconds = value
                }
            })
    }

    private var albumOutroBinding: Binding<Int> {
        Binding(
            get: {
                settingsStore.overrides(forAlbum: albumId)?.skipOutroSeconds
                    ?? settingsStore.effective(albumId: albumId).skipOutroSeconds
            },
            set: { value in
                settingsStore.updateAlbumOverride(albumId: albumId) {
                    $0.skipOutroSeconds = value
                }
            })
    }

    private func globalBinding(_ keyPath: WritableKeyPath<PlaybackSettings, Int>) -> Binding<Int> {
        Binding(
            get: { settingsStore.global[keyPath: keyPath] },
            set: { value in
                settingsStore.updateGlobal { $0[keyPath: keyPath] = value }
            })
    }
}
