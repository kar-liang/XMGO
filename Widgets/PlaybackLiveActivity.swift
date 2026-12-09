import ActivityKit
import SwiftUI
import WidgetKit

/// Live Activity UI for playback (batch 10): lock-screen banner card +
/// Dynamic Island. Every region deep-links to `xmgo://player`, which
/// the app turns into "present the full player sheet" — tapping the
/// island now opens XMGO instead of only expanding the system media
/// controls (the old MPNowPlayingInfoCenter-only behaviour).
struct PlaybackLiveActivity: Widget {
    private var deepLink: URL? { URL(string: "xmgo://player") }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PlaybackActivityAttributes.self) { context in
            LockScreenActivityView(context: context)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(Color.white)
                .widgetURL(deepLink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ActivityCoverView(coverUrl: context.attributes.coverUrl, size: 44)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if let quality = context.state.qualityLabel {
                            Text(quality)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.white.opacity(0.16), in: Capsule())
                        } else {
                            Image(systemName: context.state.isPlaying
                                  ? "waveform" : "pause.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.trackTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(context.state.anchorName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 5) {
                        ActivityProgressView(state: context.state)
                        HStack {
                            Text(context.attributes.albumTitle)
                                .lineLimit(1)
                            Spacer()
                            Text(context.state.isPlaying ? "播放中" : "已暂停")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
            } compactLeading: {
                ActivityCoverView(coverUrl: context.attributes.coverUrl, size: 22)
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                    .font(.caption2)
                    .foregroundStyle(context.state.isPlaying ? .orange : .secondary)
            } minimal: {
                ActivityCoverView(coverUrl: context.attributes.coverUrl, size: 20)
            }
            .widgetURL(deepLink)
            .keylineTint(.orange)
        }
    }
}

// MARK: - Lock screen banner

private struct LockScreenActivityView: View {
    let context: ActivityViewContext<PlaybackActivityAttributes>

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                ActivityCoverView(coverUrl: context.attributes.coverUrl, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.state.trackTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(context.state.anchorName)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                    Text(context.attributes.albumTitle)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: context.state.isPlaying
                      ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title)
                    .foregroundStyle(.white)
            }
            ActivityProgressView(state: context.state)
                .tint(.orange)
        }
        .padding(14)
    }
}

// MARK: - Shared bits

/// Cover loaded straight from its URL (the extension cannot reach the
/// app's image cache); placeholder on failure or missing URL.
private struct ActivityCoverView: View {
    let coverUrl: String?
    let size: CGFloat

    var body: some View {
        Group {
            if let coverUrl, let url = URL(string: coverUrl) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
    }

    private var placeholder: some View {
        ZStack {
            Color.white.opacity(0.15)
            Image(systemName: "waveform")
                .font(.system(size: size * 0.45))
                .foregroundStyle(.white.opacity(0.7))
        }
    }
}

/// Progress bar driven by the state's snapshot: while playing it is a
/// self-animating timer-range bar (start = updatedAt - position,
/// end = start + duration) so no per-second updates are needed; while
/// paused (or duration unknown) it is a static bar.
private struct ActivityProgressView: View {
    let state: PlaybackActivityAttributes.ContentState

    var body: some View {
        if state.isPlaying, state.duration > 0 {
            let start = state.updatedAt.addingTimeInterval(-state.position)
            ProgressView(
                timerInterval: start...start.addingTimeInterval(state.duration),
                countsDown: false,
                label: { EmptyView() },
                currentValueLabel: { EmptyView() })
                .progressViewStyle(.linear)
        } else if state.duration > 0 {
            ProgressView(value: min(state.position, state.duration),
                         total: state.duration)
                .progressViewStyle(.linear)
        } else {
            ProgressView(value: 0, total: 1)
                .progressViewStyle(.linear)
        }
    }
}
