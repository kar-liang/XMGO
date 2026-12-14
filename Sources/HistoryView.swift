import SwiftUI

// MARK: - History / 历史 (split out of LibraryView in batch 21)
//
// Batch 21: 历史 used to be the middle segment of 我的 (LibraryView);
// the user asked for it as its own bottom tab, between 首页 and 我的
// in RootTabView. The page below is that segment moved as-is — the
// list, progress bars, "听到 x:xx", pull-to-refresh, the logged-out
// guide, the empty state and error retry all behave exactly as they
// did inside LibraryView.
//
// The data still lives in LibraryStore's history segment (segment 1,
// owned by AppServices, process lifetime); nothing about the store
// changed. The batch-19 dirty-mark rule moved with the page: in-app
// playback makes HistoryProgressSink mark the segment dirty, and
// this page's appearance (including switching to this tab) then
// revalidates silently — page 1 is refetched in place, with no
// spinner and no list flash. Inside LibraryView that check ran on
// the page's ensureLoaded(); here it runs on this page's.
//
// Resume from history goes through locateTrack to rebuild the album
// queue, falling back to a single-track play when positioning
// fails. Batch 17: the rebuild must never index catalogue pages
// with locateTrack's coordinates — locateTrack pages 30 at a time
// (PC show endpoint) while the catalogue pages 200 at a time, so
// the old code fetched the wrong page (or past the end of the
// book) and silently fell back to a one-track queue for every
// episode past the first 30. It now loads catalogue pages in the
// catalogue's own paging and finds the track by ID, like
// AlbumView.resumeFromCloud.

struct HistoryView: View {
    @Environment(AppServices.self) private var services
    @Environment(PlayerEngine.self) private var engine
    @EnvironmentObject private var accountStore: AccountStore

    @State private var showLogin = false
    @State private var statusText: String?

    // Batch 25 item 4: which track is currently being located /
    // started. Set the instant the row is tapped so the row can show
    // a spinner + dim immediately, long before locateTrack and the
    // catalogue paging finish. Cleared by resume() on every exit
    // (success, fallback success, failure, cancellation) as long as
    // this track is still the pending one.
    @State private var pendingTrackId: String?
    @State private var resumeTask: Task<Void, Never>?

    private var store: LibraryStore { services.library }
    private var isEmpty: Bool { store.isEmpty(segment: 1) }

    var body: some View {
        GeometryReader { proxy in
            NavigationStack {
                Group {
                    if !accountStore.isLoggedIn {
                        loginGuide
                    } else {
                        content
                    }
                }
                .navigationTitle("历史")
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
            // Batch 36/38: same account avatar button, same
            // top-right slot as 我的 (trailing 16pt, top =
            // safe-area top) — plain overlay on the
            // NavigationStack itself, NOT on its content:
            // batch 36 first hung it on the content Group,
            // whose frame starts below the large-title bar,
            // so the safe-area padding double-counted and
            // the button landed ~130pt too low, overlapping
            // the first history row (Yuan's 0.6.4 device
            // screenshot). This view keeps its own login
            // sheet for the login guide's 去登录 button.
            .overlay(alignment: .topTrailing) {
                AccountAvatarButton()
                    .padding(.trailing, 16)
                    .padding(.top, proxy.safeAreaInsets.top)
            }
        }
    }

    /// Batch 19 rule, batch 21 home: every appearance funnels here.
    /// loadIfNeeded makes it a no-op once the history segment has
    /// loaded for this account; when in-app playback dirtied the
    /// segment, page 1 is silently swapped in on top of that.
    private func ensureLoaded() async {
        await store.loadIfNeeded(segment: 1, services: services)
        await store.revalidateHistoryIfDirty(services: services)
    }

    private var loginGuide: some View {
        ContentUnavailableView {
            Label("登录后查看历史", systemImage: "clock.arrow.circlepath")
        } description: {
            Text("听过的声音和收听进度都需要登录你的喜马拉雅账号。")
        } actions: {
            Button("去登录") { showLogin = true }
                .buttonStyle(.glassProminent)
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if let statusText {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }

            if store.isLoading && isEmpty {
                ProgressView("加载中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText = store.errorText, isEmpty {
                ErrorRetryView(message: errorText) {
                    Task { await store.refresh(segment: 1, services: services) }
                }
            } else {
                historyList
            }
        }
    }

    private var historyList: some View {
        List {
            if store.histItems.isEmpty {
                ContentUnavailableView("暂无历史", systemImage: "clock",
                                       description: Text("听过的声音会显示在这里。"))
                .listRowSeparator(.hidden)
            }
            ForEach(store.histItems, id: \.trackId) { record in
                Button {
                    // Batch 25 item 4: instant feedback. .plain rows
                    // have no press highlight, and resume() can take
                    // seconds (locateTrack + catalogue paging), so
                    // mark the row pending right here, before the
                    // Task even starts. Re-tapping the same track
                    // while it is pending is ignored; tapping another
                    // track cancels the in-flight one and switches.
                    if pendingTrackId == record.trackId { return }
                    resumeTask?.cancel()
                    pendingTrackId = record.trackId
                    statusText = nil
                    resumeTask = Task { await resume(record) }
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
                        if pendingTrackId == record.trackId {
                            // Batch 25 item 4: the system-standard
                            // spinner, nothing custom — plain
                            // ProgressView (UIActivityIndicatorView),
                            // default size, following the system.
                            ProgressView()
                        }
                    }
                }
                .buttonStyle(.plain)
                .opacity(pendingTrackId == record.trackId ? 0.6 : 1)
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
    }

    // MARK: actions

    private func resume(_ record: HistoryRecord) async {
        // Batch 25 item 4: clear the pending mark on every exit, but
        // only if this track is still the pending one — if the user
        // tapped another track meanwhile, that track owns the mark.
        defer { if pendingTrackId == record.trackId { pendingTrackId = nil } }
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
            // Batch 25 item 4: a cancelled attempt (user tapped
            // another track) must not fall through to the single-track
            // fallback or leave an error message behind.
            if error is CancellationError { return }
            do {
                let track = try await services.makeClient().track(
                    trackId: record.trackNumber)
                engine.play(track: track)
                engine.seek(to: record.position)
            } catch {
                if error is CancellationError { return }
                statusText = describe(error)
            }
        }
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}
