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

    /// Batch 54: the current line renders its word pieces
    /// karaoke-style — the word being spoken is bold, the
    /// rest of the sentence regular, both primary — like
    /// the official client. Other lines stay secondary.
    /// Lines without word pieces fall back to plain text.
    private func lineText(_ line: TimedLine, isCurrent: Bool) -> Text {
        guard isCurrent, !line.words.isEmpty else {
            return Text(line.text)
                .foregroundStyle(isCurrent ? .primary : .secondary)
                .fontWeight(isCurrent ? .semibold : .regular)
        }
        let position = engine.position
        var result = Text("")
        for word in line.words {
            let active = position >= word.start && position < word.end
            result = result + Text(word.text)
                .foregroundStyle(.primary)
                .fontWeight(active ? .bold : .regular)
        }
        return result
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { offset, line in
                        Button {
                            engine.seek(to: line.start)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Text(ManuscriptProbeRunner.timeText(line.start))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 46, alignment: .trailing)
                                    .padding(.top, 3)
                                lineText(line, isCurrent: offset == currentIndex)
                                    .font(.body)
                                    .lineSpacing(3)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 8)
                            .background(
                                offset == currentIndex
                                    ? Color.accentColor.opacity(0.15)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(offset)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .onChange(of: currentIndex) { _, index in
                if index >= 0 {
                    withAnimation(.easeInOut(duration: 0.25)) {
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
