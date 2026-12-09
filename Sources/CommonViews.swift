import SwiftUI

// MARK: - Shared UI pieces (batch 5b)
//
// Rows/cards reused by Home, Discovery, Search, Album and Library pages.
// CoverImage itself stays in PlayerView.swift (batch 4) and is used as-is.

/// "12.3万" style compact count used for play/subscribe numbers.
func formatXmlyCount(_ value: Int) -> String {
    if value >= 100_000_000 {
        return String(format: "%.1f亿", Double(value) / 100_000_000)
    }
    if value >= 10_000 {
        return String(format: "%.1f万", Double(value) / 10_000)
    }
    return "\(value)"
}

/// Album row: cover + title + anchor + optional stats line.
struct AlbumRowView: View {
    let album: Album
    var stats: HomeAlbumStats?

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: album.coverUrl, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(album.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                if !album.artist.isEmpty {
                    Text(album.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let line = statsLine {
                    Text(line)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var statsLine: String? {
        var parts: [String] = []
        if album.total > 0 { parts.append("\(album.total)集") }
        if let stats {
            if let plays = stats.playCount { parts.append("播放 \(formatXmlyCount(plays))") }
            if let subs = stats.subscribeCount { parts.append("订阅 \(formatXmlyCount(subs))") }
            if let score = stats.score { parts.append(String(format: "%.1f分", score)) }
            if stats.finished { parts.append("已完结") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Vertical album card for horizontal scrollers (ranking, channels).
struct AlbumCardView: View {
    let album: Album
    var rank: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                CoverImage(url: album.coverUrl, size: 104)
                if let rank {
                    Text("\(rank)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.85), in: Capsule())
                        .padding(5)
                }
            }
            Text(album.title)
                .font(.caption.weight(.medium))
                .lineLimit(2)
                .frame(width: 104, alignment: .leading)
            if !album.artist.isEmpty {
                Text(album.artist)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 104, alignment: .leading)
            }
        }
    }
}

/// One catalogue/history/favourite track row with a play affordance.
struct TrackRowView: View {
    let track: Track
    var isCurrent: Bool = false
    var isFavorite: Bool = false
    var progress: Double? = nil

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                CoverImage(url: track.coverUrl, size: 46)
                if isCurrent {
                    Image(systemName: "waveform")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    if track.duration > 0 {
                        Text(formatPlaybackTime(track.duration))
                    }
                    if let episode = track.episode {
                        Text("第\(episode)集")
                    }
                    if track.isPaid == true {
                        Text("VIP")
                            .foregroundStyle(.orange)
                    }
                    if isFavorite {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(.red)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                if let progress, track.duration > 0 {
                    ProgressView(value: min(1, max(0, progress / track.duration)))
                        .tint(.accentColor)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// Full-page error with retry (pages' first-load failure state).
struct ErrorRetryView: View {
    let message: String
    var retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("加载失败", systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("重试", action: retry)
                .buttonStyle(.glassProminent)
        }
    }
}

/// Bottom-of-list paging footer.
struct PagingFooterView: View {
    let isLoading: Bool
    let hasMore: Bool

    var body: some View {
        HStack {
            Spacer()
            if isLoading {
                ProgressView()
            } else if !hasMore {
                Text("— 已经到底了 —")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 10)
        .listRowSeparator(.hidden)
    }
}
