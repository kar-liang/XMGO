import SwiftUI

// MARK: - Home (batch 5b, trimmed in batch 8, block cards in batch 13)
//
// Recommendation-only feed: batch 8 removed the channels bar and the
// per-channel tab bar per user request — the page always shows the
// default (first) channel's home(pageId:) sections, with no channel
// entry points （小说 / 相声 / 儿童 …) anywhere in the UI. The feed is
// anonymous-friendly; the account button in the toolbar opens the
// login sheet when logged out and the account page when logged in.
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

    /// First-load entry: fetches when there is no content yet (or
    /// the account changed since the content was fetched); with
    /// content on screen for the same account it returns at once.
    func loadIfNeeded(services: AppServices) async {
        let identity = services.accountStore.credentials?.identity ?? "anonymous"
        if content != nil, loadedIdentity == identity { return }
        await load(services: services, identity: identity, keepCurrent: false)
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
    @EnvironmentObject private var accountStore: AccountStore

    @State private var showLogin = false
    @State private var showAccount = false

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
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if accountStore.isLoggedIn {
                            showAccount = true
                        } else {
                            showLogin = true
                        }
                    } label: {
                        accountButtonLabel
                    }
                    .accessibilityLabel(
                        accountStore.isLoggedIn
                            ? (accountStore.profile?.nickname ?? "账号")
                            : "登录")
                }
            }
            .sheet(isPresented: $showLogin) {
                LoginView(store: accountStore)
            }
            .sheet(isPresented: $showAccount) {
                AccountView()
            }
            // Batch 14: no login-change reload handler anymore —
            // loadIfNeeded itself notices the identity change when
            // the view next appears, and does nothing otherwise.
            .task { await feed.loadIfNeeded(services: services) }
            // Batch 15: the toolbar account entry shows the avatar
            // once the profile is in; fetch it here if the account
            // page hasn't already (refreshProfile no-ops logged out
            // and swallows failures). This touches ONLY the profile
            // — the feed keeps its batch-14 rule (pull-to-refresh
            // or identity change only) and is never reloaded from
            // here.
            .task {
                if accountStore.isLoggedIn, accountStore.profile == nil {
                    await accountStore.refreshProfile()
                }
            }
        }
    }

    /// Toolbar account entry (batch 15): once the profile has been
    /// fetched and carries avatar candidates, the entry is the
    /// user's own round avatar (32pt, the same candidate-fallback
    /// chain as the account page). Before that — logged out, or
    /// logged in with no profile / no avatar on the account — it
    /// keeps the previous generic person-symbol label.
    @ViewBuilder
    private var accountButtonLabel: some View {
        if accountStore.isLoggedIn,
           let candidates = accountStore.profile?.avatarCandidates,
           !candidates.isEmpty {
            AvatarImageView(urls: candidates)
                .frame(width: 32, height: 32)
                .clipShape(Circle())
        } else {
            Label(
                accountStore.isLoggedIn
                    ? (accountStore.profile?.nickname ?? "已登录")
                    : "登录",
                systemImage: accountStore.isLoggedIn
                    ? "person.crop.circle.fill" : "person.crop.circle")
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
