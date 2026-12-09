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
///   a pull-down drag on the cover / header dismisses.
/// - The manuscript page is gone (feature dropped), as are the
///   15-second skip buttons, the loop-mode picker and the like button.
///   Transport is exactly previous / play-pause / next.
/// - Bottom row is comments / AirPlay / queue as bare white glyphs.
/// - The quality badge is a real switcher (batch 13: a native Menu
///   on the badge itself, listing the tiers the track actually
///   offers); the sleep timer no longer shows a countdown capsule
///   in the badge slot.
/// - The queue is no longer a sheet: it morphs in place — the cover
///   shrinks (matchedGeometryEffect) into a compact header and the
///   queue list fades in below it, transport staying put.
///
/// Batch 15 (0.4.2): the spacing system is rebuilt around a single
/// inter-block gap (see Layout below) with the leftover space split
/// evenly above and below the block column.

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

    var body: some View {
        if let track = engine.currentTrack {
            HStack(spacing: 12) {
                CoverImage(url: track.coverUrl, size: 40)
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
                    if engine.isBuffering {
                        ProgressView()
                    } else {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                    }
                }
                .buttonStyle(.plain)
                Button {
                    engine.next()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.body)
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

/// Async cover thumbnail with a neutral placeholder (used by both the
/// mini player and the full player).
struct CoverImage: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "waveform")
                        .foregroundStyle(.secondary)
                }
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
        guard let (data, _) = try? await URLSession.shared.data(from: url),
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
        .animation(.easeInOut(duration: 0.6), value: seed)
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

    /// Hardware buttons / Control Centre moved the volume: follow,
    /// unless the user is mid-drag on this very slider.
    private func syncFromSystem() {
        guard !isDragging else { return }
        let value = AVAudioSession.sharedInstance().outputVolume
        if abs(slider.value - value) > 0.001 { slider.value = value }
    }

    @objc private func sliderValueChanged() {
        setSystemVolume(slider.value)
    }

    @objc private func sliderDragBegan() { isDragging = true }

    @objc private func sliderDragEnded() {
        isDragging = false
        syncFromSystem()
    }

    private func setSystemVolume(_ value: Float) {
        guard let systemSlider = routeView.subviews
            .compactMap({ $0 as? UISlider }).first else { return }
        systemSlider.value = value
        systemSlider.sendActions(for: .valueChanged)
    }
}

private struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> SystemVolumeSliderView {
        SystemVolumeSliderView(frame: .zero)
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

struct PlayerView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(PlaybackSettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var panel: Panel?
    @State private var showComments = false
    /// Batch 11: queue shown by morphing this page in place (no sheet).
    @State private var showQueue = false
    @State private var scrubbing = false
    @State private var scrubPosition: Double = 0
    @State private var extractor = CoverColorExtractor()
    /// Pull-down-to-dismiss drag offset (batch 11 full-screen page).
    @State private var pullOffset: CGFloat = 0
    @Namespace private var coverNamespace

    private enum Panel: String, Identifiable {
        case speed, sleep, skip
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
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
            .sheet(item: $panel) { panel in
                switch panel {
                case .speed: SpeedPanel()
                case .sleep: SleepPanel()
                case .skip: SkipPanel()
                }
            }
            .navigationDestination(isPresented: $showComments) {
                if let track = engine.currentTrack {
                    TrackCommentsView(track: track)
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
        }
    }

    /// Pull-down-to-dismiss (batch 11): the page is a fullScreenCover,
    /// which has no interactive dismissal of its own, so a mostly
    /// vertical downward drag on the cover / queue header pulls the
    /// whole content down; past the threshold it dismisses, otherwise
    /// it springs back. The gesture is only attached to the header
    /// regions, never to the progress bar or the queue list, so
    /// scrubbing and scrolling are untouched.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard !scrubbing else { return }
                let dy = value.translation.height
                let dx = value.translation.width
                if dy > 0, dy > abs(dx) * 1.4 {
                    pullOffset = dy
                }
            }
            .onEnded { _ in
                if pullOffset > 110 {
                    dismiss()
                } else {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        pullOffset = 0
                    }
                }
            }
    }

    // MARK: Main page (cover state ⇄ queue state, batch 11 morph)

    /// Batch 15 spacing system (replaces the batch 13/14 table):
    /// the page is a column of six blocks — cover, title,
    /// progress (slider + time row), transport, volume row,
    /// bottom icon row — and EVERY gap between two blocks is the
    /// same constant, `blockGap`. There are no other inter-block
    /// constants left. Whatever vertical space the blocks don't
    /// use is split evenly by two plain `Spacer()`s, one directly
    /// under the grabber and one directly under the bottom icon
    /// row, so the whitespace above the cover equals the
    /// whitespace below the bottom row (the grabber strip itself
    /// is fixed and not counted). Batch 13/14 put the single
    /// flexible gap first between cover and title, then above the
    /// cover; both left the lower blocks crowded at uneven steps
    /// while the top ballooned — equal spacers plus one uniform
    /// step is the fix. Block-internal micro-gaps (progress slider
    /// → time row 6pt, title → subtitle 4pt, the status line's own
    /// top padding, …) are inside the blocks and are NOT part of
    /// this scale. In the queue state the list is the flexible
    /// element (no spacers), but the same blockGap separates
    /// grabber → header, header → list title, list → progress and
    /// every block below it.
    private enum Layout {
        /// The page's one and only inter-block gap.
        static let blockGap: CGFloat = 26
    }

    private func playerPage(track: Track) -> some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width - 56, 330)
            VStack(spacing: 0) {
                dragHandle
                if showQueue {
                    queueHeader(track: track)
                    queueList
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    // Batch 15: two plain Spacers of equal weight —
                    // this one under the grabber and its twin under
                    // the bottom row (below) — split the leftover
                    // height evenly, so the top and bottom
                    // whitespace match. Every block gap in between
                    // is the fixed Layout.blockGap step.
                    Spacer()
                    bigCover(track: track, side: side)
                    titleRow(track: track)
                        .padding(.top, Layout.blockGap)
                        .transition(.opacity)
                }
                progressSection
                    .padding(.top, Layout.blockGap)
                transportSection
                    .padding(.top, Layout.blockGap)
                volumeRow
                    .padding(.top, Layout.blockGap)
                statusArea
                bottomBar
                    .padding(.top, Layout.blockGap)
                if !showQueue {
                    Spacer()
                }
            }
            .padding(.horizontal, 28)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .offset(y: pullOffset)
            .animation(.spring(response: 0.45, dampingFraction: 0.85),
                       value: showQueue)
        }
    }

    private var dragHandle: some View {
        Capsule()
            .fill(Color.white.opacity(0.35))
            .frame(width: 38, height: 5)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(dismissDrag)
    }

    /// The cover artwork shared by both morph states; the
    /// matchedGeometryEffect is what glides it between the large
    /// centred frame and the compact queue-header frame.
    private func coverArtwork(track: Track, side: CGFloat) -> some View {
        AsyncImage(url: track.coverUrl) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "waveform")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.14, style: .continuous))
        .matchedGeometryEffect(id: "playerCover", in: coverNamespace)
    }

    private func bigCover(track: Track, side: CGFloat) -> some View {
        coverArtwork(track: track, side: side)
            .shadow(color: .black.opacity(0.45), radius: 28, x: 0, y: 14)
            // Apple Music behaviour: full size while playing, shrunk
            // when paused, spring between the two.
            .scaleEffect(engine.isPlaying ? 1 : 0.86)
            .animation(.spring(response: 0.55, dampingFraction: 0.8),
                       value: engine.isPlaying)
            .gesture(dismissDrag)
    }

    private func titleBlock(track: Track, compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(track.title)
                .font(compact ? .headline : .title3.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(compact ? 1 : 2)
            Text(subtitle(for: track))
                .font(compact ? .caption : .subheadline)
                .foregroundStyle(.white.opacity(0.62))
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
        HStack(alignment: .center, spacing: 12) {
            titleBlock(track: track)
            Spacer(minLength: 8)
            overflowMenu
        }
    }

    private var sleepMenuTitle: String {
        engine.sleepRequest == nil ? "定时关闭" : "定时关闭（进行中）"
    }

    // MARK: Queue state (batch 11: in-place morph, no sheet)

    private func queueHeader(track: Track) -> some View {
        HStack(alignment: .center, spacing: 12) {
            coverArtwork(track: track, side: 60)
            titleBlock(track: track, compact: true)
            Spacer(minLength: 8)
            overflowMenu
        }
        .padding(.top, Layout.blockGap)
        .contentShape(Rectangle())
        .gesture(dismissDrag)
    }

    private var queueList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    HStack {
                        Text("播放队列（\(engine.queue.tracks.count)）")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer()
                    }
                    .padding(.top, Layout.blockGap)
                    .padding(.bottom, 4)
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
                guard showQueue else { return }
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy.scrollTo(cursor, anchor: .center)
                }
            }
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
        .padding(.horizontal, 28)
    }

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

    private var progressSection: some View {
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
            }
            Spacer()
            Button {
                engine.togglePlayPause()
            } label: {
                if engine.isBuffering {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.4)
                        .frame(width: 62, height: 62)
                } else {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 58))
                }
            }
            Spacer()
            Button {
                engine.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 36))
            }
            Spacer()
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    private var volumeRow: some View {
        // One strict midline for the whole row (MeloX parity): every
        // child shares the same fixed 30pt height with center
        // alignment. Batch 12 achieved that for the glyphs but the
        // MPVolumeView slider still centred on its own internal
        // layout and sat off the line; batch 14 replaces it with a
        // custom UISlider (SystemVolumeSlider) whose track is
        // centred in its frame by construction, so glyphs and track
        // now share the midline exactly. Glyph sizes and the muted
        // white match MeloX (small speaker left, big speaker right).
        // No AirPlay button here: it lives in the bottom icon row
        // (batch 11).
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 14))
                .frame(width: 22, height: 30)
            SystemVolumeSlider()
                .frame(height: 30)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 18))
                .frame(width: 26, height: 30)
        }
        .frame(height: 30)
        .foregroundStyle(.white.opacity(0.55))
        .padding(.horizontal, 6)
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
            .padding(.top, 14)
        } else if let status = engine.statusMessage {
            Text(status)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
                .padding(.top, 14)
        }
    }

    /// Batch 11 bottom row: exactly three bare white glyphs in MeloX
    /// order — comments (left) / AirPlay (centre) / queue (right) —
    /// same size and weight, no glass discs. The single exception is
    /// the queue button's active state (queue morph open), which uses
    /// the MeloX filled white disc.
    private var bottomBar: some View {
        HStack(spacing: 0) {
            bareIconButton(systemImage: "text.bubble", label: "评论") {
                showComments = true
            }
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

    private var queueButton: some View {
        Button {
            showQueue.toggle()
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
