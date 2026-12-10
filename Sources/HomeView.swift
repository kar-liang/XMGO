import SwiftUI

// MARK: - Home (batch 5b, trimmed in batch 8, block cards in batch 13)
//
// Recommendation-only feed: batch 8 removed the channels bar and the
// per-channel tab bar per user request — the page always shows the
// default (first) channel's home(pageId:) sections, with no channel
// entry points （小说 / 相声 / 儿童 …) anywhere in the UI. The feed is
// anonymous-friendly. (Batch 21: the toolbar account button that
// used to sit here moved to 我的 — HomeView has no account entry,
// no login/account sheets and no profile fetch anymore.)
//
// Batch 13 restyles the feed after MeloX's home page: each section is
// a bold section title over a horizontally scrolling row of square
// block cards (1:1 cover, two-line title, one-line anchor/subtitle).
// Ranking sections use the same cards (the orange 榜单 tag stays on
// the section header) so the page reads as one system. The old
// full-width list rows are gone. MeloX's gradient feature tiles
// （每日推荐 / 热歌榜） are NOT imitated: there is no matching content
// in this feed and nothing is fabricated to fill them.
//
// Batch 14: the feed state moved out of the view into HomeFeedStore
// (owned by AppServices, process lifetime). Tab switches rebuild
// HomeView and re-run its .task; with the state surviving in the
// store, loadIfNeeded() is a no-op once the feed exists, so the page
// only ever reloads on pull-to-refresh — or when the account
// identity changes, since the feed is personalised per account.
//
// Batch 15: the toolbar account entry shows the user's round avatar
// once the profile is fetched (the account page proved the avatar
// itself loads fine — the home entry just never rendered it). The
// view nudges refreshProfile() when logged in without a profile;
// that fetch is independent of the feed and never reloads it.
// Batch 21 supersedes this: the entry (and its refreshProfile
// nudge) moved to LibraryView's toolbar; see there.
//
// Batch 16 (0.4.3): a "now playing" row sits at the top of the feed,
// above the first section, whenever the engine has a current track:
// album cover + album title + the current episode's title, with a
// play/pause toggle on the right. Tapping the row proper posts the
// same .xmgoOpenPlayer notification the deep link uses, so
// RootTabView presents the full-screen player through its existing
// showPlayer path. The row is local playback state, not feed data —
// it neither triggers nor is affected by the feed's load-once /
// pull-to-refresh rule.

/// Process-lifetime home feed state (batch 14). Loads the default
/// channel's recommendation feed once; afterwards only refresh()
/// (pull-to-refresh) or an account-identity change fetches again.
@MainActor
@Observable
final class HomeFeedStore {
    private(set) var content: HomeContent?
    private(set) var isLoading = false
    private(set) var errorText: String?

    @ObservationIgnored private var channels: [HomeChannel] = []
    @ObservationIgnored private var defaultChannel: HomeChannel?
    @ObservationIgnored private var loadedIdentity: String?
    @ObservationIgnored private var loading = false

    /// Batch 25: disk snapshot of the last good feed (channels +
    /// content) so a cold start can render instantly. 6h TTL — the
    /// feed is personalised but slow-moving, and every restore is
    /// followed by a silent refresh anyway.
    private struct HomeDiskSnapshot: Codable {
        var channels: [HomeChannel]
        var content: HomeContent
    }

    private static let diskTTL: TimeInterval = 6 * 60 * 60
    private static func diskKey(identity: String) -> String { "home-\(identity)" }

    /// First-load entry: fetches when there is no content yet (or
    /// the account changed since the content was fetched); with
    /// content on screen for the same account it returns at once.
    /// Batch 25: on a cold start the previous process's feed is
    /// restored from disk first (6h TTL) and shown at once, while a
    /// silent refresh re-fetches in the background — killing the app
    /// no longer blanks the home page.
    func loadIfNeeded(services: AppServices) async {
        let identity = services.accountStore.credentials?.identity ?? "anonymous"
        if content != nil, loadedIdentity == identity { return }
        if content == nil, restoreFromDisk(identity: identity) {
            Task { await load(services: services, identity: identity, keepCurrent: true) }
            return
        }
        await load(services: services, identity: identity, keepCurrent: false)
    }

    /// Restores the last disk snapshot for this account (channels +
    /// feed). Returns false when there is no usable snapshot — the
    /// caller then falls through to the normal network load.
    private func restoreFromDisk(identity: String) -> Bool {
        guard let snapshot: HomeDiskSnapshot = DiskCache.read(
            HomeDiskSnapshot.self, key: Self.diskKey(identity: identity),
            maxAge: Self.diskTTL),
              !snapshot.channels.isEmpty, !snapshot.content.sections.isEmpty else {
            return false
        }
        channels = snapshot.channels
        defaultChannel = snapshot.channels.first
        content = snapshot.content
        loadedIdentity = identity
        errorText = nil
        return true
    }

    /// Pull-to-refresh: always re-fetches, keeping the current feed
    /// on screen while the new one loads.
    func refresh(services: AppServices) async {
        let identity = services.accountStore.credentials?.identity ?? "anonymous"
        await load(services: services, identity: identity, keepCurrent: true)
    }

    private func load(services: AppServices, identity: String,
                      keepCurrent: Bool) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        if channels.isEmpty {
            do {
                channels = try await services.experience().channels()
                if defaultChannel == nil {
                    defaultChannel = channels.first
                }
            } catch {
                if content == nil { errorText = describe(error) }
                return
            }
        }
        guard let channel = defaultChannel else { return }
        if !keepCurrent { isLoading = content == nil }
        do {
            let loaded = try await services.experience().home(
                pageId: channel.pageId, tabId: nil)
            content = loaded
            loadedIdentity = identity
            errorText = nil
            // Batch 25: persist the good feed so the next cold start
            // can render it instantly (channels included — the load
            // above may have just fetched them).
            DiskCache.write(
                HomeDiskSnapshot(channels: channels, content: loaded),
                key: Self.diskKey(identity: identity))
        } catch {
            if content == nil { errorText = describe(error) }
        }
        isLoading = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

struct HomeView: View {
    @Environment(AppServices.self) private var services
    @Environment(PlayerEngine.self) private var engine

    private var feed: HomeFeedStore { services.homeFeed }

    var body: some View {
        NavigationStack {
            Group {
                if let content = feed.content {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 28) {
                            if let track = engine.currentTrack {
                                nowPlayingRow(track)
                            }
                            ForEach(Array(content.sections.enumerated()),
                                    id: \.offset) { _, section in
                                sectionBlock(section)
                            }
                        }
                        .padding(.vertical, 16)
                    }
                    .refreshable { await feed.refresh(services: services) }
                } else if feed.isLoading {
                    ProgressView("加载中…")
                } else if let errorText = feed.errorText {
                    ErrorRetryView(message: errorText) {
                        Task { await feed.loadIfNeeded(services: services) }
                    }
                } else {
                    ProgressView("加载中…")
                }
            }
            .navigationTitle("首页")
            // Batch 14: no login-change reload handler anymore —
            // loadIfNeeded itself notices the identity change when
            // the view next appears, and does nothing otherwise.
            // Batch 21: no toolbar / sheets here anymore — the
            // account entry moved to 我的 (LibraryView).
            .task { await feed.loadIfNeeded(services: services) }
        }
    }

    // MARK: Now playing row (batch 16)

    /// Top-of-feed "now playing" row: the current track's album as
    /// the subject — square cover, album title, and the episode
    /// title under it — plus a play/pause toggle at the trailing
    /// edge. Rendered only while the engine has a current track
    /// (the same hasCurrentTrack condition the mini player uses, so
    /// the two never disagree about whether something is loaded);
    /// with nothing loaded the row simply isn't there. Tapping the
    /// cover/titles posts .xmgoOpenPlayer, which RootTabView already
    /// funnels into its showPlayer full-screen cover; the toggle
    /// button only flips playback and never navigates.
    private func nowPlayingRow(_ track: Track) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                // CoverImage's corner radius is size × 0.18 ≈ 10pt
                // at this size, and it is the same cover source the
                // mini player and full player render.
                CoverImage(url: track.coverUrl, size: 54)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.album.isEmpty ? track.title : track.album)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(track.album.isEmpty ? track.artist : track.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                NotificationCenter.default.post(
                    name: .xmgoOpenPlayer, object: nil)
            }
            .accessibilityLabel("打开播放器")

            Button {
                engine.togglePlayPause()
            } label: {
                if engine.isBuffering {
                    ProgressView()
                } else {
                    Image(systemName: engine.isPlaying
                          ? "pause.fill" : "play.fill")
                        .font(.title2)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(engine.isPlaying ? "暂停" : "播放")
        }
        .padding(.horizontal, 16)
    }

    // MARK: Section blocks (batch 13)

    private func sectionBlock(_ section: HomeSection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(section.title)
                    .font(.title3.weight(.bold))
                if section.isRanking {
                    Text("榜单")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange, in: Capsule())
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(section.albums, id: \.id) { album in
                        NavigationLink {
                            AlbumView(albumId: album.id, seed: album)
                        } label: {
                            HomeAlbumCard(album: album,
                                          stats: section.stats[album.id])
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // Loading lives in HomeFeedStore (batch 14, see above); the view
    // only renders the store's state.
}

/// One square block card in a home section row (batch 13, MeloX home
/// language): 1:1 cover with 12pt corners, a title held to two lines
/// (fixed height so cards in a row align), and a single sub-line —
/// the anchor name when there is one, otherwise the stats line
/// （集数 / 播放 / 订阅）, otherwise nothing.
private struct HomeAlbumCard: View {
    let album: Album
    var stats: HomeAlbumStats?

    private let side: CGFloat = 148

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            AsyncImage(url: album.coverUrl) { phase in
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
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text(album.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(height: 40, alignment: .topLeading)

            Group {
                if let subline {
                    Text(subline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Color.clear
                }
            }
            .frame(height: 16, alignment: .leading)
        }
        .frame(width: side, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var subline: String? {
        if !album.artist.isEmpty { return album.artist }
        var parts: [String] = []
        if album.total > 0 { parts.append("\(album.total)集") }
        if let stats {
            if let plays = stats.playCount { parts.append("播放 \(formatXmlyCount(plays))") }
            if let subs = stats.subscribeCount { parts.append("订阅 \(formatXmlyCount(subs))") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
