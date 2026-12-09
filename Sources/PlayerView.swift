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
/// volume row, and a bottom icon row (manuscript / comments / AirPlay /
/// queue). Page 2 swaps the cover for the track's manuscript
/// (XmlyManuscript). The mini player is unchanged since batch 4.
/// Design is re-implemented here; no third-party player code is used.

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

// MARK: - Mini player

/// The real mini player replacing the batch-1 placeholder: cover, title,
/// play/pause and a thin progress bar inside the floating glass capsule.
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
            .overlay(alignment: .bottom) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: geometry.size.width * progressFraction, height: 2.5)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 3)
                }
                .allowsHitTesting(false)
            }
            // No own glass capsule: this view is hosted in
            // .tabViewBottomAccessory, whose container already provides
            // the Liquid Glass background above the tab bar. A second
            // capsule here is what overlapped the tab bar in v1.0-3
            // (when the mini player was a safeAreaInset overlay).
            .contentShape(Rectangle())
            .onTapGesture { onOpen() }
        }
    }

    private var progressFraction: Double {
        guard engine.duration > 0 else { return 0 }
        return min(1, max(0, engine.position / engine.duration))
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

// MARK: - System volume + AirPlay wrappers (batch 7)

private struct SystemVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.showsRouteButton = false
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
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
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @State private var panel: Panel?
    @State private var page: Page = .cover
    @State private var showComments = false
    @State private var scrubbing = false
    @State private var scrubPosition: Double = 0
    @State private var extractor = CoverColorExtractor()
    // Batch 5b engagement state (favourite / like for the current track).
    @State private var isFavorite = false
    @State private var isLiked = false
    @State private var likeCount: Int?
    @State private var favoriteCount: Int?
    // Batch 7 manuscript state for the current track.
    @State private var manuscript: ManuscriptDocument?
    @State private var manuscriptLoaded = false
    @State private var manuscriptLoading = false
    @State private var manuscriptError: String?

    private enum Panel: String, Identifiable {
        case speed, sleep, queue, skip
        var id: String { rawValue }
    }

    private enum Page {
        case cover, manuscript
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientBackground(
                    color: extractor.color,
                    seed: engine.currentTrack?.id ?? "none")
                if let track = engine.currentTrack {
                    if page == .cover {
                        coverPage(track: track)
                            .transition(.opacity)
                    } else {
                        manuscriptPage(track: track)
                            .transition(.opacity)
                    }
                } else {
                    emptyState
                }
            }
            .animation(.easeInOut(duration: 0.35), value: page)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .foregroundStyle(.white)
                    }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .sheet(item: $panel) { panel in
                switch panel {
                case .speed: SpeedPanel()
                case .sleep: SleepPanel()
                case .queue: QueuePanel()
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
            }
            .onChange(of: engine.currentTrack?.id) { _, _ in
                scrubbing = false
                extractor.update(track: engine.currentTrack)
            }
            .task(id: engine.currentTrack?.id) {
                await loadEngagement()
            }
            .task(id: engine.currentTrack?.id) {
                await loadManuscript()
            }
        }
    }

    // MARK: Page 1 — cover

    private func coverPage(track: Track) -> some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width - 56, 330)
            VStack(spacing: 0) {
                dragHandle
                Spacer(minLength: 12)
                bigCover(track: track, side: side)
                Spacer(minLength: 22)
                titleRow(track: track)
                progressSection
                    .padding(.top, 20)
                transportSection
                    .padding(.top, 12)
                volumeRow
                    .padding(.top, 16)
                statusArea
                Spacer(minLength: 10)
                bottomBar
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 12)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    private var dragHandle: some View {
        Capsule()
            .fill(Color.white.opacity(0.35))
            .frame(width: 38, height: 5)
            .padding(.top, 8)
            .frame(maxWidth: .infinity)
    }

    private func bigCover(track: Track, side: CGFloat) -> some View {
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
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 28, x: 0, y: 14)
        // Apple Music behaviour: full size while playing, shrunk when
        // paused, spring between the two.
        .scaleEffect(engine.isPlaying ? 1 : 0.86)
        .animation(.spring(response: 0.55, dampingFraction: 0.8),
                   value: engine.isPlaying)
    }

    private func titleRow(track: Track) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(track.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text(subtitle(for: track))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Menu {
                if services.isLoggedIn {
                    Button {
                        Task { await toggleFavorite(track) }
                    } label: {
                        Label(favoriteMenuTitle,
                              systemImage: isFavorite ? "heart.fill" : "heart")
                    }
                    Button {
                        Task { await toggleLiked(track) }
                    } label: {
                        Label(likeMenuTitle,
                              systemImage: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    }
                }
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
                Picker("循环模式", selection: loopModeBinding) {
                    ForEach(LoopMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
        }
    }

    private var favoriteMenuTitle: String {
        favoriteCount.map { "\(formatXmlyCount($0)) 收藏" } ?? "收藏"
    }

    private var likeMenuTitle: String {
        likeCount.map { "\(formatXmlyCount($0)) 点赞" } ?? "点赞"
    }

    private var sleepMenuTitle: String {
        engine.sleepRequest == nil ? "定时关闭" : "定时关闭（进行中）"
    }

    // MARK: Page 2 — manuscript

    private func manuscriptPage(track: Track) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            dragHandle
            HStack(spacing: 12) {
                CoverImage(url: track.coverUrl, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle(for: track))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 16)
            manuscriptBody
                .padding(.top, 18)
            progressSection
                .padding(.top, 14)
            transportSection
                .padding(.top, 12)
            bottomBar
                .padding(.top, 14)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var manuscriptBody: some View {
        if let manuscript {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(manuscript.blocks.enumerated()),
                            id: \.offset) { _, block in
                        switch block {
                        case .paragraph(let text):
                            Text(text)
                                .font(.system(size: 17))
                                .lineSpacing(9)
                                .foregroundStyle(.white.opacity(0.94))
                        case .image(let url):
                            manuscriptImage(url: url)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let manuscriptError {
            manuscriptMessage(
                systemImage: "exclamationmark.triangle",
                text: manuscriptError, retry: true)
        } else if manuscriptLoaded {
            manuscriptMessage(
                systemImage: "doc.text", text: "本集暂无文稿", retry: false)
        } else {
            VStack(spacing: 12) {
                Spacer()
                ProgressView()
                    .tint(.white)
                Text("正在加载文稿…")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func manuscriptMessage(systemImage: String, text: String,
                                   retry: Bool) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: systemImage)
                .font(.system(size: 30))
                .foregroundStyle(.white.opacity(0.55))
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
            if retry {
                Button("重试") {
                    Task { await loadManuscript() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func manuscriptImage(url: URL) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFit()
            case .failure:
                EmptyView()
            default:
                HStack {
                    Spacer()
                    ProgressView().tint(.white)
                    Spacer()
                }
                .padding(.vertical, 12)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func loadManuscript() async {
        guard let track = engine.currentTrack else {
            manuscript = nil
            manuscriptLoaded = true
            return
        }
        manuscriptLoading = true
        manuscriptError = nil
        do {
            let service = try services.manuscript()
            let document = try await service.manuscript(trackId: track.number)
            guard engine.currentTrack?.id == track.id else { return }
            manuscript = document
            manuscriptLoaded = true
        } catch {
            guard engine.currentTrack?.id == track.id else { return }
            manuscriptError = (error as? XmlyException)?.message ?? "文稿加载失败"
        }
        manuscriptLoading = false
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
            Text("从首页、发现或书架选一集开始听。")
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

    @ViewBuilder
    private var centerBadge: some View {
        if engine.sleepRequest != nil, let remaining = engine.sleepRemaining {
            Label("定时 \(formatPlaybackTime(remaining))", systemImage: "timer")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .glassEffect(.regular, in: Capsule())
        } else if let quality = engine.currentQuality {
            Text(qualityLabel(quality))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .glassEffect(.regular, in: Capsule())
        }
    }

    private func qualityLabel(_ quality: String) -> String {
        if quality.contains("_128") { return "高品质" }
        if quality.contains("_64") { return "标准品质" }
        if quality.contains("_32") || quality.contains("_24") { return "流畅品质" }
        return quality.uppercased()
    }

    private var transportSection: some View {
        HStack(spacing: 0) {
            Button {
                engine.skipBackward()
            } label: {
                Image(systemName: skipSymbol(backward: true))
                    .font(.system(size: 27))
            }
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
            Button {
                engine.skipForward()
            } label: {
                Image(systemName: skipSymbol(backward: false))
                    .font(.system(size: 27))
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    private func skipSymbol(backward: Bool) -> String {
        let seconds = backward
            ? settingsStore.global.seekBackwardSeconds
            : settingsStore.global.seekForwardSeconds
        let named = [5, 10, 15, 30, 45, 60, 75, 90]
        let direction = backward ? "gobackward" : "goforward"
        return named.contains(seconds) ? "\(direction).\(seconds)" : direction
    }

    private var volumeRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
                .font(.caption)
            SystemVolumeView()
                .frame(height: 30)
            Image(systemName: "speaker.wave.3.fill")
                .font(.caption)
        }
        .foregroundStyle(.white.opacity(0.75))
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

    private var bottomBar: some View {
        HStack(spacing: 0) {
            bottomButton(
                systemImage: "text.alignleft", label: "文稿",
                active: page == .manuscript) {
                    page = page == .manuscript ? .cover : .manuscript
                }
            Spacer()
            bottomButton(
                systemImage: "text.bubble", label: "评论", active: false) {
                    showComments = true
                }
            Spacer()
            AirPlayRoutePicker()
                .frame(width: 44, height: 44)
            Spacer()
            bottomButton(
                systemImage: "list.bullet", label: "队列", active: false) {
                    panel = .queue
                }
        }
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private func bottomButton(systemImage: String, label: String,
                              active: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if active {
                // MeloX / Apple Music: the active page icon sits in a
                // filled white disc.
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white))
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: Engagement (batch 5b: favourite / like)

    private func loadEngagement() async {
        guard services.isLoggedIn, let track = engine.currentTrack,
              let experience = try? services.experience() else { return }
        isFavorite = (try? await experience.isFavorite(trackId: track.number)) ?? false
        if let counts = try? await experience.trackCounts(trackId: track.number) {
            likeCount = counts.likes
            favoriteCount = counts.favorites
        }
    }

    private func toggleFavorite(_ track: Track) async {
        guard let experience = try? services.experience() else { return }
        let target = !isFavorite
        isFavorite = target
        do {
            try await experience.setFavorite(track: track, favorite: target)
            favoriteCount = max(0, (favoriteCount ?? 0) + (target ? 1 : -1))
            services.invalidateLibrary()
        } catch {
            isFavorite = !target
        }
    }

    private func toggleLiked(_ track: Track) async {
        guard let experience = try? services.experience() else { return }
        let target = !isLiked
        isLiked = target
        do {
            try await experience.setLiked(track: track, liked: target)
            likeCount = max(0, (likeCount ?? 0) + (target ? 1 : -1))
        } catch {
            isLiked = !target
        }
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

    private var loopModeBinding: Binding<LoopMode> {
        Binding(
            get: { settingsStore.global.loopMode },
            set: { mode in
                settingsStore.updateGlobal { $0.loopMode = mode }
            })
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
                Section("常用倍速") {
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

// MARK: - Queue panel (upstream player_queue_panel subset)

private struct QueuePanel: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(engine.queue.tracks.enumerated()), id: \.element.id) {
                    index, track in
                    Button {
                        engine.playQueueItem(index)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            if index == engine.queue.cursor {
                                Image(systemName: "waveform")
                                    .foregroundStyle(Color.accentColor)
                            } else {
                                Text("\(index + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .foregroundStyle(.primary)
                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(formatPlaybackTime(track.duration))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("删除", role: .destructive) {
                            engine.removeFromQueue(at: index)
                        }
                    }
                }
            }
            .navigationTitle("播放队列（\(engine.queue.tracks.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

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
