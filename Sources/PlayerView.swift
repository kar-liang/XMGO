import SwiftUI

/// Full-screen player + mini player (batch 4). Ported subset of upstream
/// `lib/pages/player_panel.dart` (3200 lines): cover, title, draggable
/// progress, transport, and the speed / sleep-timer / queue / skip panels
/// (upstream player_queue_panel.dart 566, playback_speed_control.dart
/// 307). NOT ported: the custom volume controls (iOS system volume is
/// used instead), download actions and manuscript/comments entries
/// (later batches). Styling follows the app's iOS 26 Liquid Glass shell:
/// native glass on the transport cluster and the mini player capsule.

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

// MARK: - Full player

struct PlayerView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(PlaybackSettingsStore.self) private var settingsStore
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @State private var panel: Panel?
    @State private var scrubbing = false
    @State private var scrubPosition: Double = 0
    // Batch 5b engagement state (favourite / like for the current track).
    @State private var isFavorite = false
    @State private var isLiked = false
    @State private var likeCount: Int?
    @State private var favoriteCount: Int?

    private enum Panel: String, Identifiable {
        case speed, sleep, queue, skip
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let track = engine.currentTrack {
                    CoverImage(url: track.coverUrl, size: 232)
                        .shadow(radius: 12, y: 6)
                        .padding(.top, 8)
                    VStack(spacing: 4) {
                        Text(track.title)
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text(subtitle(for: track))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    progressSection
                    transportSection
                    secondarySection
                    if services.isLoggedIn {
                        engagementSection(track: track)
                    }
                    // Phase 2: comments are readable anonymously, so the
                    // entry is always shown; the comments page itself
                    // gates writing behind login.
                    NavigationLink {
                        TrackCommentsView(track: track)
                    } label: {
                        secondaryLabel(title: "评论", systemImage: "text.bubble")
                    }
                    .buttonStyle(.plain)
                    if let error = engine.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        Button("重试") { engine.retry() }
                            .font(.footnote.weight(.medium))
                    } else if let status = engine.statusMessage {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ContentUnavailableView(
                        "未在播放",
                        systemImage: "waveform",
                        description: Text("从首页、发现或书架选一集开始听。"))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                }
            }
            .sheet(item: $panel) { panel in
                switch panel {
                case .speed: SpeedPanel()
                case .sleep: SleepPanel()
                case .queue: QueuePanel()
                case .skip: SkipPanel()
                }
            }
            .task(id: engine.currentTrack?.id) {
                await loadEngagement()
            }
        }
    }

    // MARK: Engagement (batch 5b: favourite / like)

    private func engagementSection(track: Track) -> some View {
        HStack(spacing: 12) {
            Button {
                Task { await toggleFavorite(track) }
            } label: {
                secondaryLabel(
                    title: favoriteCount.map { "\(formatXmlyCount($0)) 收藏" } ?? "收藏",
                    systemImage: isFavorite ? "heart.fill" : "heart")
                .foregroundStyle(isFavorite ? .red : .primary)
            }
            Button {
                Task { await toggleLiked(track) }
            } label: {
                secondaryLabel(
                    title: likeCount.map { "\(formatXmlyCount($0)) 点赞" } ?? "点赞",
                    systemImage: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                .foregroundStyle(isLiked ? Color.accentColor : .primary)
            }
        }
    }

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

    private var displayedPosition: Double {
        scrubbing ? scrubPosition : engine.position
    }

    private var progressSection: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { displayedPosition },
                    set: { scrubPosition = $0 }),
                in: 0...max(engine.duration, 1),
                onEditingChanged: { editing in
                    if editing {
                        scrubbing = true
                        scrubPosition = engine.position
                    } else {
                        engine.seek(to: scrubPosition)
                        scrubbing = false
                    }
                })
            HStack {
                Text(formatPlaybackTime(displayedPosition))
                Spacer()
                if engine.sleepRequest != nil, let remaining = engine.sleepRemaining {
                    Label("定时 \(formatPlaybackTime(remaining))",
                          systemImage: "timer")
                }
                Spacer()
                Text(formatPlaybackTime(engine.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var transportSection: some View {
        HStack(spacing: 28) {
            Button {
                engine.skipBackward()
            } label: {
                Image(systemName: skipSymbol(backward: true))
                    .font(.title2)
            }
            Button {
                engine.previous()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.title2)
            }
            Button {
                engine.togglePlayPause()
            } label: {
                if engine.isBuffering {
                    ProgressView()
                        .frame(width: 34, height: 34)
                } else {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 34))
                }
            }
            .padding(14)
            .glassEffect(.regular.interactive(), in: Circle())
            Button {
                engine.next()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.title2)
            }
            Button {
                engine.skipForward()
            } label: {
                Image(systemName: skipSymbol(backward: false))
                    .font(.title2)
            }
        }
        .buttonStyle(.plain)
    }

    private func skipSymbol(backward: Bool) -> String {
        let seconds = backward
            ? settingsStore.global.seekBackwardSeconds
            : settingsStore.global.seekForwardSeconds
        let named = [5, 10, 15, 30, 45, 60, 75, 90]
        let direction = backward ? "gobackward" : "goforward"
        return named.contains(seconds) ? "\(direction).\(seconds)" : direction
    }

    private var secondarySection: some View {
        HStack(spacing: 12) {
            Menu {
                Picker("播放方式", selection: loopModeBinding) {
                    ForEach(LoopMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            } label: {
                secondaryLabel(
                    title: settingsStore.global.loopMode.label,
                    systemImage: settingsStore.global.loopMode.systemImage)
            }
            Button {
                panel = .speed
            } label: {
                secondaryLabel(
                    title: speedLabel,
                    systemImage: "gauge.with.dots.needle.33percent")
            }
            Button {
                panel = .sleep
            } label: {
                secondaryLabel(
                    title: engine.sleepRequest == nil ? "定时" : "定时中",
                    systemImage: "timer")
            }
            Button {
                panel = .skip
            } label: {
                secondaryLabel(title: "跳过片头片尾", systemImage: "forward.frame.fill")
            }
            Button {
                panel = .queue
            } label: {
                secondaryLabel(title: "队列", systemImage: "list.bullet")
            }
        }
        .buttonStyle(.plain)
    }

    private func secondaryLabel(title: String, systemImage: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.body)
            Text(title)
                .font(.caption2)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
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
