import SwiftUI

// MARK: - Library / 我的 (batch 5b, restructured in batch 8)
//
// Formerly the 书架 (bookshelf). Batch 8 renamed it 我的 and reshaped
// the segments per user request: 订阅 / 历史 / 关注的主播 — the 收藏
// segment (and its state/loading code) is gone from this page, and the
// following list moved from a top link row into the third segment.
// The XmlyExperience favorites endpoints are untouched: album/player
// pages still favourite tracks, they just no longer surface here.
// All three segments are account features: logged-out users get a
// login guide instead (the data layer also refuses locally). Resume
// from history goes through locateTrack to rebuild the album queue at
// the right page, falling back to a single-track play when
// positioning fails.

struct LibraryView: View {
    @Environment(AppServices.self) private var services
    @Environment(PlayerEngine.self) private var engine
    @EnvironmentObject private var accountStore: AccountStore

    @State private var segment = 0
    @State private var showLogin = false

    // Subscriptions
    @State private var subItems: [SubscriptionItem] = []
    @State private var subPage = 0
    @State private var subHasMore = true
    // History
    @State private var histItems: [HistoryRecord] = []
    @State private var histPage = 0
    @State private var histTotal = 0
    // Following anchors
    @State private var followingProfiles: [AnchorProfile] = []
    @State private var followingPage = 0
    @State private var followingHasMore = true

    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?
    @State private var statusText: String?

    private var histHasMore: Bool { histItems.count < histTotal }
    private var myUid: String? { accountStore.credentials?.uid }

    var body: some View {
        NavigationStack {
            Group {
                if !accountStore.isLoggedIn {
                    loginGuide
                } else {
                    content
                }
            }
            .navigationTitle("我的")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showLogin = !accountStore.isLoggedIn
                        if accountStore.isLoggedIn {
                            Task { await reloadCurrent() }
                        }
                    } label: {
                        Image(systemName: accountStore.isLoggedIn
                              ? "arrow.clockwise" : "person.crop.circle")
                    }
                }
            }
            .sheet(isPresented: $showLogin) {
                LoginView(store: accountStore)
            }
            .task(id: accountStore.isLoggedIn) {
                if accountStore.isLoggedIn {
                    await reloadCurrent()
                }
            }
        }
    }

    private var loginGuide: some View {
        ContentUnavailableView {
            Label("登录后查看我的", systemImage: "person.crop.circle")
        } description: {
            Text("订阅更新、收听历史和关注的主播都需要登录你的喜马拉雅账号。")
        } actions: {
            Button("去登录") { showLogin = true }
                .buttonStyle(.glassProminent)
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Picker("我的", selection: $segment) {
                Text("订阅").tag(0)
                Text("历史").tag(1)
                Text("关注的主播").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .onChange(of: segment) {
                Task { await reloadCurrent() }
            }

            if let statusText {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
            }

            if isLoading && currentIsEmpty {
                ProgressView("加载中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText, currentIsEmpty {
                ErrorRetryView(message: errorText) {
                    Task { await reloadCurrent() }
                }
            } else {
                segmentList
            }
        }
    }

    private var currentIsEmpty: Bool {
        switch segment {
        case 0: return subItems.isEmpty
        case 1: return histItems.isEmpty
        default: return followingProfiles.isEmpty
        }
    }

    @ViewBuilder
    private var segmentList: some View {
        switch segment {
        case 0:
            List {
                if subItems.isEmpty {
                    ContentUnavailableView("暂无订阅", systemImage: "bookmark",
                                           description: Text("订阅的专辑更新会显示在这里。"))
                    .listRowSeparator(.hidden)
                }
                ForEach(subItems, id: \.album.id) { item in
                    NavigationLink {
                        AlbumView(albumId: item.album.id, seed: item.album)
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(url: item.album.coverUrl, size: 56)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.album.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(2)
                                if !item.latestTitle.isEmpty {
                                    Text("最新：\(item.latestTitle)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            if item.unreadCount > 0 {
                                Text("\(item.unreadCount)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.red, in: Capsule())
                            }
                        }
                    }
                    .onAppear {
                        if item.album.id == subItems.last?.album.id {
                            Task { await loadMore() }
                        }
                    }
                }
                if isPaging || !subHasMore {
                    if !subItems.isEmpty {
                        PagingFooterView(isLoading: isPaging, hasMore: subHasMore)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await reloadCurrent() }
        case 1:
            List {
                if histItems.isEmpty {
                    ContentUnavailableView("暂无历史", systemImage: "clock",
                                           description: Text("听过的声音会显示在这里。"))
                    .listRowSeparator(.hidden)
                }
                ForEach(histItems, id: \.trackId) { record in
                    Button {
                        Task { await resume(record) }
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(url: record.coverUrl, size: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.title)
                                    .font(.subheadline)
                                    .lineLimit(2)
                                Text(record.albumTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if record.duration > 0 {
                                    ProgressView(
                                        value: min(1, max(0, record.position / record.duration)))
                                        .tint(.accentColor)
                                }
                                Text("听到 \(formatPlaybackTime(record.position))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if record.trackId == histItems.last?.trackId {
                            Task { await loadMore() }
                        }
                    }
                }
                if isPaging || !histHasMore {
                    if !histItems.isEmpty {
                        PagingFooterView(isLoading: isPaging, hasMore: histHasMore)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await reloadCurrent() }
        default:
            List {
                if followingProfiles.isEmpty {
                    ContentUnavailableView(
                        "暂无关注", systemImage: "person.2",
                        description: Text("关注的主播会显示在这里。"))
                    .listRowSeparator(.hidden)
                }
                ForEach(followingProfiles) { profile in
                    NavigationLink {
                        AnchorView(uid: profile.uid)
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(url: profile.avatar, size: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Text(profile.nickname)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    if profile.verified {
                                        Image(systemName: "checkmark.seal.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                                if !profile.intro.isEmpty {
                                    Text(profile.intro)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if let fans = profile.fans {
                                    Text("粉丝 \(formatXmlyCount(fans))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .onAppear {
                        if profile.uid == followingProfiles.last?.uid {
                            Task { await loadMore() }
                        }
                    }
                }
                if isPaging || !followingHasMore {
                    if !followingProfiles.isEmpty {
                        PagingFooterView(isLoading: isPaging, hasMore: followingHasMore)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await reloadCurrent() }
        }
    }

    // MARK: actions

    private func resume(_ record: HistoryRecord) async {
        do {
            let history = try services.history()
            let hint = try await history.locateTrack(
                albumId: record.albumId, trackId: record.trackNumber)
            let page = try await services.makeClient().album(
                albumId: record.albumId, page: hint.page,
                ascending: hint.sort == 0)
            guard page.tracks.indices.contains(hint.indexInList) else {
                throw XmlyException(code: "locate_failed",
                                    message: "定位失败，已改用单集播放")
            }
            engine.play(tracks: page.tracks, startIndex: hint.indexInList,
                        sourceAlbumId: record.albumId)
            let pager = AlbumQueuePager(
                albumId: record.albumId, ascending: hint.sort == 0,
                services: services, nextPage: hint.page + 1,
                loadedCount: (hint.page - 1) * hint.pageSize + page.tracks.count,
                total: page.total)
            engine.queueExtender = { await pager.next() }
            engine.seek(to: record.position)
        } catch {
            do {
                let track = try await services.makeClient().track(
                    trackId: record.trackNumber)
                engine.play(track: track)
                engine.seek(to: record.position)
            } catch {
                statusText = describe(error)
            }
        }
    }

    // MARK: loading

    private func reloadCurrent() async {
        guard accountStore.isLoggedIn else { return }
        isLoading = currentIsEmpty
        errorText = nil
        do {
            switch segment {
            case 0:
                services.invalidateLibrary()
                let result = try await services.experience().subscriptions(page: 1)
                subItems = result.items
                subPage = 1
                subHasMore = result.hasMore
            case 1:
                let result = try await services.history().list(page: 1)
                histItems = result.items
                histPage = result.page
                histTotal = result.total
            default:
                guard let uid = myUid else {
                    throw XmlyException(code: "not_logged_in",
                                        message: "请先登录", definitive: true)
                }
                let result = try await services.anchor().following(uid: uid, page: 1)
                followingProfiles = result.items
                followingPage = 1
                followingHasMore = result.hasMore
            }
        } catch {
            if currentIsEmpty { errorText = describe(error) }
        }
        isLoading = false
    }

    private func loadMore() async {
        guard !isPaging else { return }
        isPaging = true
        do {
            switch segment {
            case 0 where subHasMore:
                let result = try await services.experience().subscriptions(page: subPage + 1)
                let known = Set(subItems.map(\.album.id))
                subItems.append(contentsOf: result.items.filter { !known.contains($0.album.id) })
                subPage += 1
                subHasMore = result.hasMore
            case 1 where histHasMore:
                let result = try await services.history().list(page: histPage + 1)
                let known = Set(histItems.map(\.trackId))
                histItems.append(contentsOf: result.items.filter { !known.contains($0.trackId) })
                histPage = result.page
                histTotal = result.total
            case 2 where followingHasMore:
                guard let uid = myUid else { break }
                let result = try await services.anchor().following(
                    uid: uid, page: followingPage + 1)
                let known = Set(followingProfiles.map(\.uid))
                followingProfiles.append(contentsOf: result.items.filter {
                    !known.contains($0.uid)
                })
                followingPage += 1
                followingHasMore = result.hasMore
            default:
                break
            }
        } catch { }
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}
