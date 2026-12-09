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
// from history goes through locateTrack to rebuild the album queue,
// falling back to a single-track play when positioning fails.
// Batch 17: the rebuild must never index catalogue pages with
// locateTrack's coordinates — locateTrack pages 30 at a time (PC show
// endpoint) while the catalogue pages 200 at a time, so the old code
// fetched the wrong page (or past the end of the book) and silently
// fell back to a one-track queue for every episode past the first
// 30. It now loads catalogue pages in the catalogue's own paging
// and finds the track by ID, like AlbumView.resumeFromCloud.
// Batch 19: the three segments' state moved out of the view into
// LibraryStore (owned by AppServices, process lifetime), the same
// fix batch 14 gave the home feed. Each segment loads once per
// account via loadIfNeeded(); only pull-to-refresh fetches again.
// The history segment also revalidates silently when
// HistoryProgressSink marks it dirty (the user listened to
// something in this app, so its positions / order may be stale):
// the data is swapped in place, with no spinner and no list flash.

/// Process-lifetime 我的 state (batch 19): the three segments'
/// items, paging cursors, per-segment load flags and the shared
/// loading / error surface LibraryView renders. A segment counts as
/// loaded only for the account identity that fetched it, mirroring
/// HomeFeedStore's rule; pull-to-refresh always re-fetches page 1.
@MainActor
@Observable
final class LibraryStore {
    // Subscriptions
    private(set) var subItems: [SubscriptionItem] = []
    private(set) var subHasMore = true
    // History
    private(set) var histItems: [HistoryRecord] = []
    private(set) var histTotal = 0
    // Following anchors
    private(set) var followingProfiles: [AnchorProfile] = []
    private(set) var followingHasMore = true

    private(set) var isLoading = false
    private(set) var isPaging = false
    private(set) var errorText: String?

    var histHasMore: Bool { histItems.count < histTotal }

    @ObservationIgnored private var subPage = 0
    @ObservationIgnored private var histPage = 0
    @ObservationIgnored private var followingPage = 0
    @ObservationIgnored private var subIdentity: String?
    @ObservationIgnored private var histIdentity: String?
    @ObservationIgnored private var followingIdentity: String?
    @ObservationIgnored private var loadingSegments: Set<Int> = []
    /// Set by HistoryProgressSink whenever a playback event is
    /// synced to the official history; cleared by the next
    /// successful history page-1 load.
    @ObservationIgnored private var historyDirty = false

    func isEmpty(segment: Int) -> Bool {
        switch segment {
        case 0: return subItems.isEmpty
        case 1: return histItems.isEmpty
        default: return followingProfiles.isEmpty
        }
    }

    private func isLoaded(segment: Int, identity: String) -> Bool {
        switch segment {
        case 0: return subIdentity == identity
        case 1: return histIdentity == identity
        default: return followingIdentity == identity
        }
    }

    /// First-load entry for a segment: fetches page 1 when the
    /// segment has not loaded for the current account; a no-op
    /// once it has (so re-entering 我的 never reloads).
    func loadIfNeeded(segment: Int, services: AppServices) async {
        let identity = services.accountStore.credentials?.identity ?? "anonymous"
        if isLoaded(segment: segment, identity: identity) { return }
        await loadFirstPage(segment: segment, services: services,
                            identity: identity)
    }

    /// Pull-to-refresh / error retry: always re-fetches page 1,
    /// keeping the current items on screen while it loads.
    func refresh(segment: Int, services: AppServices) async {
        let identity = services.accountStore.credentials?.identity ?? "anonymous"
        await loadFirstPage(segment: segment, services: services,
                            identity: identity)
    }

    /// History-only silent revalidation: after in-app playback has
    /// dirtied the segment, refetch page 1 in place on the next
    /// appearance. Never a spinner — the segment has items by
    /// definition (it must have loaded to be revalidated), and the
    /// load below only raises isLoading for an empty segment.
    func revalidateHistoryIfDirty(services: AppServices) async {
        guard historyDirty, histIdentity != nil else { return }
        await refresh(segment: 1, services: services)
    }

    /// Called by HistoryProgressSink whenever a playback event
    /// (start / progress / pause / finish) is synced to the
    /// official history.
    func markHistoryDirty() {
        historyDirty = true
    }

    private func loadFirstPage(segment: Int, services: AppServices,
                               identity: String) async {
        guard !loadingSegments.contains(segment) else { return }
        loadingSegments.insert(segment)
        defer { loadingSegments.remove(segment) }
        // Spinner only when there is nothing to show yet — same
        // rule the view-local loader used before batch 19.
        isLoading = isEmpty(segment: segment)
        errorText = nil
        do {
            switch segment {
            case 0:
                services.invalidateLibrary()
                let result = try await services.experience().subscriptions(page: 1)
                subItems = result.items
                subPage = 1
                subHasMore = result.hasMore
                subIdentity = identity
            case 1:
                let result = try await services.history().list(page: 1)
                histItems = result.items
                histPage = result.page
                histTotal = result.total
                histIdentity = identity
                historyDirty = false
            default:
                guard let uid = services.accountStore.credentials?.uid else {
                    throw XmlyException(code: "not_logged_in",
                                        message: "请先登录", definitive: true)
                }
                let result = try await services.anchor().following(uid: uid, page: 1)
                followingProfiles = result.items
                followingPage = 1
                followingHasMore = result.hasMore
                followingIdentity = identity
            }
        } catch {
            if isEmpty(segment: segment) { errorText = describe(error) }
        }
        isLoading = false
    }

    /// Paging, with the pre-batch-19 semantics unchanged: append
    /// the next page de-duplicated by each segment's stable key,
    /// swallow errors, one page in flight at a time.
    func loadMore(segment: Int, services: AppServices) async {
        guard !isPaging else { return }
        isPaging = true
        defer { isPaging = false }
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
                guard let uid = services.accountStore.credentials?.uid else { break }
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
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

struct LibraryView: View {
    @Environment(AppServices.self) private var services
    @Environment(PlayerEngine.self) private var engine
    @EnvironmentObject private var accountStore: AccountStore

    @State private var segment = 0
    @State private var showLogin = false
    @State private var statusText: String?

    private var store: LibraryStore { services.library }
    private var currentIsEmpty: Bool { store.isEmpty(segment: segment) }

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
            // Batch 13: the top-right toolbar button (refresh when
            // logged in, login when logged out) was removed by user
            // request. Pull-to-refresh stays in every segment, and
            // the logged-out guide below keeps its own login button.
            .sheet(isPresented: $showLogin) {
                LoginView(store: accountStore)
            }
            .task(id: accountStore.isLoggedIn) {
                if accountStore.isLoggedIn {
                    await ensureLoaded()
                }
            }
            .onAppear {
                if accountStore.isLoggedIn {
                    Task { await ensureLoaded() }
                }
            }
        }
    }

    /// Batch 19: every appearance / login / segment switch funnels
    /// here. loadIfNeeded makes it a no-op for segments that have
    /// already loaded; the history segment additionally swaps in
    /// fresh data when in-app playback dirtied it.
    private func ensureLoaded() async {
        await store.loadIfNeeded(segment: segment, services: services)
        await store.revalidateHistoryIfDirty(services: services)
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
                Task { await ensureLoaded() }
            }

            if let statusText {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
            }

            if store.isLoading && currentIsEmpty {
                ProgressView("加载中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText = store.errorText, currentIsEmpty {
                ErrorRetryView(message: errorText) {
                    Task { await store.refresh(segment: segment, services: services) }
                }
            } else {
                segmentList
            }
        }
    }

    @ViewBuilder
    private var segmentList: some View {
        switch segment {
        case 0:
            List {
                if store.subItems.isEmpty {
                    ContentUnavailableView("暂无订阅", systemImage: "bookmark",
                                           description: Text("订阅的专辑更新会显示在这里。"))
                    .listRowSeparator(.hidden)
                }
                ForEach(store.subItems, id: \.album.id) { item in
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
                            // Batch 17 follow-up (user request): the red unread-count
                            // badge is not shown; unreadCount stays in the model.
                        }
                    }
                    .onAppear {
                        if item.album.id == store.subItems.last?.album.id {
                            Task { await store.loadMore(segment: 0, services: services) }
                        }
                    }
                }
                if store.isPaging || !store.subHasMore {
                    if !store.subItems.isEmpty {
                        PagingFooterView(isLoading: store.isPaging, hasMore: store.subHasMore)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await store.refresh(segment: 0, services: services) }
        case 1:
            List {
                if store.histItems.isEmpty {
                    ContentUnavailableView("暂无历史", systemImage: "clock",
                                           description: Text("听过的声音会显示在这里。"))
                    .listRowSeparator(.hidden)
                }
                ForEach(store.histItems, id: \.trackId) { record in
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
                        if record.trackId == store.histItems.last?.trackId {
                            Task { await store.loadMore(segment: 1, services: services) }
                        }
                    }
                }
                if store.isPaging || !store.histHasMore {
                    if !store.histItems.isEmpty {
                        PagingFooterView(isLoading: store.isPaging, hasMore: store.histHasMore)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await store.refresh(segment: 1, services: services) }
        default:
            List {
                if store.followingProfiles.isEmpty {
                    ContentUnavailableView(
                        "暂无关注", systemImage: "person.2",
                        description: Text("关注的主播会显示在这里。"))
                    .listRowSeparator(.hidden)
                }
                ForEach(store.followingProfiles) { profile in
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
                        if profile.uid == store.followingProfiles.last?.uid {
                            Task { await store.loadMore(segment: 2, services: services) }
                        }
                    }
                }
                if store.isPaging || !store.followingHasMore {
                    if !store.followingProfiles.isEmpty {
                        PagingFooterView(isLoading: store.isPaging,
                                         hasMore: store.followingHasMore)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await store.refresh(segment: 2, services: services) }
        }
    }

    // MARK: actions

    private func resume(_ record: HistoryRecord) async {
        do {
            let history = try services.history()
            let hint = try await history.locateTrack(
                albumId: record.albumId, trackId: record.trackNumber)
            let client = try services.makeClient()
            let ascending = hint.sort == 0
            // Batch 17: hint.page / hint.indexInList are coordinates in
            // the PC show endpoint's 30-per-page system; the catalogue
            // endpoint pages xmlyAlbumPageSize (200) at a time. The two
            // systems must not be mixed — see the file header. Use the
            // hint only for its absolute offset: which catalogue page
            // should hold the track. Then load catalogue pages from
            // page 1 in the catalogue's own paging (so the queue holds
            // the whole book up to that page, like the album page's
            // resume) and find the track by ID; if the offset's sort
            // assumption was off, keep paging until it shows up or the
            // book runs out.
            let targetPage = hint.absoluteOffset / xmlyAlbumPageSize + 1
            var tracks: [Track] = []
            var total = 0
            var loadedPage = 0
            while loadedPage < targetPage || tracks.count < total {
                let page = try await client.album(
                    albumId: record.albumId, page: loadedPage + 1,
                    ascending: ascending)
                loadedPage = page.page
                total = page.total
                let known = Set(tracks.map(\.id))
                let fresh = page.tracks.filter { !known.contains($0.id) }
                tracks.append(contentsOf: fresh)
                if tracks.contains(where: { $0.id == record.trackId }) { break }
                if fresh.isEmpty { break }
            }
            guard let index = tracks.firstIndex(where: { $0.id == record.trackId }) else {
                throw XmlyException(code: "locate_failed",
                                    message: "定位失败，已改用单集播放")
            }
            engine.play(tracks: tracks, startIndex: index,
                        sourceAlbumId: record.albumId)
            let pager = AlbumQueuePager(
                albumId: record.albumId, ascending: ascending,
                services: services, nextPage: loadedPage + 1,
                loadedCount: tracks.count, total: total)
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

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}
