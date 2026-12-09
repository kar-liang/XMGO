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

struct HomeView: View {
    @Environment(AppServices.self) private var services
    @EnvironmentObject private var accountStore: AccountStore

    @State private var channels: [HomeChannel] = []
    @State private var defaultChannel: HomeChannel?
    @State private var content: HomeContent?
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var showLogin = false
    @State private var showAccount = false

    var body: some View {
        NavigationStack {
            Group {
                if let content {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 28) {
                            ForEach(Array(content.sections.enumerated()),
                                    id: \.offset) { _, section in
                                sectionBlock(section)
                            }
                        }
                        .padding(.vertical, 16)
                    }
                    .refreshable { await loadContent(keepCurrent: true) }
                } else if isLoading {
                    ProgressView("加载中…")
                } else if let errorText {
                    ErrorRetryView(message: errorText) {
                        Task { await loadAll() }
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
                        Label(
                            accountStore.isLoggedIn
                                ? (accountStore.profile?.nickname ?? "已登录")
                                : "登录",
                            systemImage: accountStore.isLoggedIn
                                ? "person.crop.circle.fill" : "person.crop.circle")
                    }
                }
            }
            .sheet(isPresented: $showLogin) {
                LoginView(store: accountStore)
            }
            .sheet(isPresented: $showAccount) {
                AccountView()
            }
            .task { await loadAll() }
            .onChange(of: accountStore.isLoggedIn) {
                Task { await loadContent(keepCurrent: true) }
            }
        }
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

    // MARK: loading

    private func loadAll() async {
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
        await loadContent()
    }

    private func loadContent(keepCurrent: Bool = false) async {
        guard let channel = defaultChannel else { return }
        if !keepCurrent { isLoading = content == nil }
        do {
            let loaded = try await services.experience().home(
                pageId: channel.pageId, tabId: nil)
            content = loaded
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
