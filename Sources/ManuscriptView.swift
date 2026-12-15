import SwiftUI

// MARK: - AI manuscript sheet (batch 46)
//
// Shows the official AI manuscript for the playing track
// (ManuscriptService: baseInfo playAIDocUrl → CDN txt →
// tolerant parse). Timed content highlights the line at the
// playback position and seeks on tap; untimed content falls
// back to plain paragraphs. When playback auto-advances to
// the next track the sheet follows and reloads.

struct ManuscriptView: View {
    let track: Track

    @Environment(AppServices.self) private var services
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    private enum Phase {
        case loading
        case none
        case failed(String)
        case loaded(ManuscriptContent)
    }

    @State private var phase: Phase = .loading
    @State private var currentTrack: Track
    @State private var reloadToken = 0

    init(track: Track) {
        self.track = track
        _currentTrack = State(initialValue: track)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("文稿")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
        }
        .xmgoAppearance()
        .task(id: reloadToken) {
            await load()
        }
        .onChange(of: engine.currentTrack?.id) { _, _ in
            // Playback moved on: follow it so the highlight
            // never points at the previous track's lines.
            if let next = engine.currentTrack, next.number != currentTrack.number {
                currentTrack = next
                reloadToken += 1
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载文稿…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .none:
            ContentUnavailableView(
                "这集暂无 AI 文稿",
                systemImage: "doc.text",
                description: Text("官方还没有为这一集生成 AI 文稿。"))
        case .failed(let message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") { reloadToken += 1 }
                    .buttonStyle(.glassProminent)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let manuscript):
            if manuscript.timed {
                TimedManuscriptList(lines: manuscript.lines,
                                    trackNumber: currentTrack.number)
            } else {
                untimedList(manuscript)
            }
        }
    }

    private func untimedList(_ manuscript: ManuscriptContent) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("未识别到时间轴，显示原文")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(manuscript.lines.enumerated()), id: \.offset) { _, line in
                    Text(line.text)
                        .font(.body)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(20)
        }
    }

    private func load() async {
        phase = .loading
        do {
            let content = try await ManuscriptService.fetchManuscript(
                trackId: currentTrack.number, services: services)
            if Task.isCancelled { return }
            phase = content.map(Phase.loaded) ?? .none
        } catch let error as ManuscriptServiceError {
            if Task.isCancelled { return }
            switch error {
            case .downloadFailed(let message):
                phase = .failed(message)
            }
        } catch let error as XmlyException {
            if Task.isCancelled { return }
            phase = .failed(error.message)
        } catch {
            if Task.isCancelled { return }
            phase = .failed("文稿加载失败，请重试")
        }
    }
}

/// Timed lines with karaoke highlight. Reading engine.position
/// in this small subview keeps the tick-frequency re-render
/// local (the player page's ProgressSectionView pattern, also
/// used by the probe's TimedLinesPreview).
private struct TimedManuscriptList: View {
    let lines: [TimedLine]
    let trackNumber: String

    @Environment(PlayerEngine.self) private var engine

    private var currentIndex: Int {
        // Only highlight while the engine is on this track.
        guard engine.currentTrack?.number == trackNumber else { return -1 }
        let position = engine.position
        var index = -1
        for (offset, line) in lines.enumerated() {
            if line.start <= position {
                index = offset
            } else {
                break
            }
        }
        return index
    }

    /// Batch 64 (Yuan picked the simplified lyrics-style
    /// manuscript, 2026-12-15): the current line is large
    /// and bright with karaoke word highlighting — spoken
    /// words full-strength, the word being spoken bold,
    /// upcoming words dimmed. Neighbour lines fade and blur
    /// by distance from the current line, Apple-Music
    /// style. The timestamp column and accent background
    /// of the batch-54 list are gone; tap-to-seek and
    /// auto-centring stay.
    private func lineText(_ line: TimedLine, isCurrent: Bool) -> Text {
        guard isCurrent, !line.words.isEmpty else {
            return Text(line.text)
                .foregroundStyle(isCurrent ? .primary : .secondary)
                .fontWeight(isCurrent ? .bold : .semibold)
        }
        let position = engine.position
        var result = Text("")
        for word in line.words {
            let active = position >= word.start && position < word.end
            let spoken = position >= word.end
            result = result + Text(word.text)
                .foregroundStyle(
                    Color.primary.opacity(active ? 1 : (spoken ? 0.92 : 0.42)))
                .fontWeight(active ? .bold : .semibold)
        }
        return result
    }

    /// Opacity/blur falloff by line distance from the
    /// current line. Blur is capped to ±8 lines so the
    /// lazy stack never pays for blurring far-off rows.
    private func distanceStyle(_ offset: Int) -> (opacity: Double, blur: CGFloat) {
        guard currentIndex >= 0 else { return (1, 0) }
        let distance = abs(offset - currentIndex)
        switch distance {
        case 0: return (1, 0)
        case 1: return (0.55, 1.2)
        case 2: return (0.38, 2.5)
        case 3: return (0.27, 4)
        case 4...8: return (0.2, 6)
        default: return (0.16, 0)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    Color.clear.frame(height: 240)
                    ForEach(Array(lines.enumerated()), id: \.offset) { offset, line in
                        let isCurrent = offset == currentIndex
                        let style = distanceStyle(offset)
                        Button {
                            engine.seek(to: line.start)
                        } label: {
                            lineText(line, isCurrent: isCurrent)
                                .font(isCurrent ? .title3 : .body)
                                .lineSpacing(4)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, isCurrent ? 10 : 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(style.opacity)
                        .blur(radius: style.blur)
                        .animation(.easeInOut(duration: 0.3), value: currentIndex)
                        .id(offset)
                    }
                    Color.clear.frame(height: 240)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
            }
            .onChange(of: currentIndex) { _, index in
                if index >= 0 {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
            }
            .onAppear {
                if currentIndex >= 0 {
                    proxy.scrollTo(currentIndex, anchor: .center)
                }
            }
        }
    }
}
