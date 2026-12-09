import SwiftUI

// MARK: - Library / bookshelf (batch 5b)
//
// Three segments — subscriptions, favourites, history — all account
// features: logged-out users get a login guide instead (the data layer
// also refuses locally). Resume from history goes through locateTrack to
// rebuild the album queue at the right page, falling back to a
// single-track play when positioning fails.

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
    // Favourites
    @State private var favTracks: [Track] = []
    @State private var favPage = 0
    @State private var favHasMore = true
    // History
    @State private var histItems: [HistoryRecord] = []
    @State private var histPage = 0
    @State private var histTotal = 0

    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?
    @State private var statusText: String?

    private var histHasMore: Bool { histItems.count < histTotal }

    var body: some View {
        NavigationStack {
            Group {
                if !accountStore.isLoggedIn {
                    loginGuide
                } else {
                    content
                }
            }
            .navigationTitle("书架")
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
            Label("登录后查看书架", systemImage: "books.vertical")
        } description: {
            Text("订阅更新、收藏和收听历史都需要登录你的喜马拉雅账号。")
        } actions: {
            Button("去登录") { showLogin = true }
                .buttonStyle(.glassProminent)
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            // Phase 2: the following list is a full page of its own
            // (AnchorFollowingView); the bookshelf keeps its three
            // segments untouched and links to it from the top.
            if let myUid = accountStore.credentials?.uid {
                NavigationLink {
                    AnchorFollowingView(uid: myUid)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "person.2.fill")
                            .foregroundStyle(Color.accentColor)
                        Text("我关注的主播")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider()
            }

            Picker("书架", selection: $segment) {
                Text("订阅").tag(0)
                Text("收藏").tag(1)
                Text("历史").tag(2)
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
        case 1: return favTracks.isEmpty
        default: return histItems.isEmpty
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
                if favTracks.isEmpty {
                    ContentUnavailableView("暂无收藏", systemImage: "heart",
                                           description: Text("收藏的声音会显示在这里。"))
                    .listRowSeparator(.hidden)
                }
                ForEach(Array(favTracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        engine.play(tracks: favTracks, startIndex: index)
                    } label: {
                        TrackRowView(track: track,
                                     isCurrent: engine.currentTrack?.id == track.id,
                                     isFavorite: true)
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if track.id == favTracks.last?.id {
                            Task { await loadMore() }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await removeFavorite(track) }
                        } label: {
                            Label("取消收藏", systemImage: "heart.slash")
                        }
                    }
                }
                if isPaging || !favHasMore {
                    if !favTracks.isEmpty {
                        PagingFooterView(isLoading: isPaging, hasMore: favHasMore)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await reloadCurrent() }
        default:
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

    private func removeFavorite(_ track: Track) async {
        do {
            try await services.experience().setFavorite(track: track, favorite: false)
            favTracks.removeAll { $0.id == track.id }
            services.invalidateLibrary()
        } catch {
            statusText = describe(error)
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
                let result = try await services.experience().favorites(page: 1)
                favTracks = result.items
                favPage = 1
                favHasMore = result.hasMore
            default:
                let result = try await services.history().list(page: 1)
                histItems = result.items
                histPage = result.page
                histTotal = result.total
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
            case 1 where favHasMore:
                let result = try await services.experience().favorites(page: favPage + 1)
                let known = Set(favTracks.map(\.id))
                favTracks.append(contentsOf: result.items.filter { !known.contains($0.id) })
                favPage += 1
                favHasMore = result.hasMore
            case 2 where histHasMore:
                let result = try await services.history().list(page: histPage + 1)
                let known = Set(histItems.map(\.trackId))
                histItems.append(contentsOf: result.items.filter { !known.contains($0.trackId) })
                histPage = result.page
                histTotal = result.total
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
