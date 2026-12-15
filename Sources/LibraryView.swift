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
// Batch 21: 历史 left this page for its own bottom tab
// (HistoryView.swift, between 首页 and 我的). The store below keeps
// all three segments with their batch-19 indices — segment 1 is
// history and is now driven by HistoryView, which also owns the
// dirty-mark revalidation on appearance; this page's picker only
// offers 订阅 (0) and 关注的主播 (2), and the batch-17 resume
// machinery moved to HistoryView with the list. Also batch 21: the
// toolbar account entry (avatar / login) moved here from HomeView
// — not the refresh/login composite batch 13 removed, but the
// account entry proper — and the view nudges refreshProfile() so
// the avatar has data, exactly as HomeView used to.

/// Process-lifetime 我的 state (batch 19): the three segments'
/// items, paging cursors, per-segment load flags and the shared
/// loading / error surface LibraryView / HistoryView render (the
/// history segment belongs to HistoryView since batch 21, but its
/// state stays here). A segment counts as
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
    /// Batch 59: observable (no longer @ObservationIgnored)
    /// so the view can tell "this segment is loading" from
    /// "this segment never loaded" — the latter used to
    /// spin forever when a load died without an error.
    private(set) var loadingSegments: Set<Int> = []
    /// Batch 59: segments whose first load has been kicked
    /// off at least once — before that, the view spins
    /// (the load is about to start) instead of flashing
    /// the retry view for a frame.
    private(set) var attemptedSegments: Set<Int> = []
    /// Batch 59: segments that already used their one
    /// automatic retry after a cancellation; cleared on
    /// success so a later cancellation retries again.
    @ObservationIgnored private var cancellationRetried: Set<Int> = []
    /// Batch 57: the in-flight page-1 load per segment, run
    /// as an unstructured task so SwiftUI cancelling the
    /// .refreshable / .task waiter (segment switch, content
    /// branch churn) cannot cancel the network work itself —
    /// on device that cancellation surfaced as a bogus
    /// "加载失败 (CancellationError)" on the following tab.
    @ObservationIgnored private var inFlightLoads: [Int: (id: UUID, task: Task<Void, Never>, startedAt: Date)] = [:]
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

    /// Batch 57: whether the segment has completed a page-1
    /// load (or disk restore) for the current account. The
    /// view shows a spinner — not the empty state — until
    /// this is true, so a first switch to 关注的主播 no
    /// longer flashes 暂无关注 before data arrives.
    func hasLoaded(segment: Int, services: AppServices) -> Bool {
        let identity = services.accountStore.credentials?.identity ?? "anonymous"
        return isLoaded(segment: segment, identity: identity)
    }

    /// Batch 25: per-segment page-1 disk snapshots so a cold start
    /// renders the last good list instantly. TTLs reflect how fast
    /// each list moves (history positions change with every listen;
    /// following barely moves); every restore is followed by a
    /// silent page-1 refresh anyway.
    private struct SubDisk: Codable {
        var items: [SubscriptionItem]
        var page: Int
        var hasMore: Bool
    }

    private struct HistoryDisk: Codable {
        var items: [HistoryRecord]
        var page: Int
        var total: Int
    }

    private struct FollowingDisk: Codable {
        var items: [AnchorProfile]
        var page: Int
        var hasMore: Bool
    }

    private static let subDiskTTL: TimeInterval = 6 * 60 * 60
    private static let historyDiskTTL: TimeInterval = 60 * 60
    private static let followingDiskTTL: TimeInterval = 12 * 60 * 60

    private static func diskKey(segment: Int, identity: String) -> String {
        let name: String
        switch segment {
        case 0: name = "sub"
        case 1: name = "history"
        default: name = "following"
        }
        return "library-\(name)-\(identity)"
    }

    /// First-load entry for a segment: fetches page 1 when the
    /// segment has not loaded for the current account; a no-op
    /// once it has (so re-entering 我的 never reloads).
    /// Batch 25: on a cold start the segment's last disk snapshot
    /// is restored and shown at once, with a silent page-1 refresh
    /// behind it.
    func loadIfNeeded(segment: Int, services: AppServices) async {
        let identity = services.accountStore.credentials?.identity ?? "anonymous"
        if isLoaded(segment: segment, identity: identity) { return }
        if restoreFromDisk(segment: segment, identity: identity, services: services) {
            Task {
                await loadFirstPage(segment: segment, services: services, identity: identity)
            }
            return
        }
        await loadFirstPage(segment: segment, services: services,
                            identity: identity)
    }

    /// Restores one segment's last disk snapshot for this account.
    /// Personal data is only ever restored while logged in — an
    /// anonymous identity never reads another account's files.
    /// Returns false when there is no usable snapshot.
    private func restoreFromDisk(segment: Int, identity: String,
                                 services: AppServices) -> Bool {
        guard services.accountStore.isLoggedIn else { return false }
        switch segment {
        case 0:
            guard let snapshot: SubDisk = DiskCache.read(
                SubDisk.self, key: Self.diskKey(segment: segment, identity: identity),
                maxAge: Self.subDiskTTL), !snapshot.items.isEmpty else { return false }
            subItems = snapshot.items
            subPage = snapshot.page
            subHasMore = snapshot.hasMore
            subIdentity = identity
        case 1:
            guard let snapshot: HistoryDisk = DiskCache.read(
                HistoryDisk.self, key: Self.diskKey(segment: segment, identity: identity),
                maxAge: Self.historyDiskTTL), !snapshot.items.isEmpty else { return false }
            histItems = snapshot.items
            histPage = snapshot.page
            histTotal = snapshot.total
            histIdentity = identity
        default:
            guard let snapshot: FollowingDisk = DiskCache.read(
                FollowingDisk.self, key: Self.diskKey(segment: segment, identity: identity),
                maxAge: Self.followingDiskTTL), !snapshot.items.isEmpty else { return false }
            followingProfiles = snapshot.items
            followingPage = snapshot.page
            followingHasMore = snapshot.hasMore
            followingIdentity = identity
        }
        errorText = nil
        return true
    }

    /// Persists the segment's freshly loaded page 1. Only ever
    /// called for a logged-in identity (the views gate loading on
    /// login, and segment 2 throws when logged out).
    private func writeDisk(segment: Int, identity: String) {
        guard identity != "anonymous" else { return }
        switch segment {
        case 0:
            DiskCache.write(
                SubDisk(items: subItems, page: subPage, hasMore: subHasMore),
                key: Self.diskKey(segment: segment, identity: identity))
        case 1:
            DiskCache.write(
                HistoryDisk(items: histItems, page: histPage, total: histTotal),
                key: Self.diskKey(segment: segment, identity: identity))
        default:
            DiskCache.write(
                FollowingDisk(items: followingProfiles, page: followingPage,
                              hasMore: followingHasMore),
                key: Self.diskKey(segment: segment, identity: identity))
        }
    }

    /// Pull-to-refresh / error retry: always re-fetches page 1,
    /// keeping the current items on screen while it loads.
    /// Batch 60: a load still in flight after 35s is treated
    /// as stuck — cancel it and start fresh instead of
    /// coalescing onto it (its cancellation retry in
    /// performFirstPageLoad coalesces onto the new load).
    func refresh(segment: Int, services: AppServices) async {
        let identity = services.accountStore.credentials?.identity ?? "anonymous"
        if let inFlight = inFlightLoads[segment],
           Date().timeIntervalSince(inFlight.startedAt) > 35 {
            inFlight.task.cancel()
            inFlightLoads[segment] = nil
            loadingSegments.remove(segment)
        }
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
        attemptedSegments.insert(segment)
        // Batch 57: coalesce concurrent callers onto one
        // unstructured load task (see inFlightLoads). Awaiters
        // may come and go; the load itself is never cancelled
        // by view churn.
        if let inFlight = inFlightLoads[segment] {
            await inFlight.task.value
            return
        }
        let loadID = UUID()
        let task: Task<Void, Never> = Task { [weak self] in
            guard let self else { return }
            await self.performFirstPageLoad(segment: segment,
                                            services: services,
                                            identity: identity)
        }
        inFlightLoads[segment] = (loadID, task, Date())
        // Batch 59 watchdog: the client's retry loop can
        // legitimately run ~2 minutes on a flaky network
        // (25s timeout × 5 attempts + backoff), which read
        // as a stuck spinner on device (2026-12-15 08:28).
        // After 30s with nothing to show, surface a retry
        // affordance; the load itself continues and a late
        // success replaces the message with the list.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard let self,
                  self.inFlightLoads[segment]?.id == loadID,
                  self.isEmpty(segment: segment),
                  !self.isLoaded(segment: segment, identity: identity)
            else { return }
            self.errorText = "加载超时，请重试"
        }
        await task.value
        if inFlightLoads[segment]?.id == loadID {
            inFlightLoads[segment] = nil
        }
    }

    private func performFirstPageLoad(segment: Int, services: AppServices,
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
            // Batch 25: persist the good page 1 so the next cold
            // start renders it instantly. Paged-in rows are not
            // written — the snapshot is page 1 by design.
            writeDisk(segment: segment, identity: identity)
            // Batch 59: a late success (after the 30s watchdog
            // already offered a retry) clears the message.
            errorText = nil
            cancellationRetried.remove(segment)
        } catch {
            // Batch 57: cancellation is not a load failure —
            // it only means a waiter went away. Never surface
            // it, and leave the segment unloaded so the next
            // appearance retries. Batch 59: retry once
            // automatically right away — "next appearance"
            // never comes while the user stares at the tab,
            // and with the spinner keyed to actual loading
            // the segment would otherwise sit on the retry
            // view despite a transient cause.
            if isCancellation(error) {
                if !cancellationRetried.contains(segment) {
                    cancellationRetried.insert(segment)
                    Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        guard let self else { return }
                        // inFlightLoads still holds the finished
                        // task until loadFirstPage's awaiter
                        // clears it; clear it here so the retry
                        // starts a fresh load instead of
                        // coalescing onto the dead one.
                        self.inFlightLoads[segment] = nil
                        await self.loadFirstPage(segment: segment,
                                                 services: services,
                                                 identity: identity)
                    }
                }
            } else if isEmpty(segment: segment) {
                errorText = describe(error)
            }
        }
        isLoading = false
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        return false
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
    @EnvironmentObject private var accountStore: AccountStore

    @State private var segment = 0
    @State private var showLogin = false
    /// Batch 47: the segment picker hides while scrolling down
    /// (see segmentPickerHeader). Shared by both segment lists.
    @State private var pickerHidden = false

    private var store: LibraryStore { services.library }
    private var currentIsEmpty: Bool { store.isEmpty(segment: segment) }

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
                .navigationTitle("我的")
                .sheet(isPresented: $showLogin) {
                    LoginView(store: accountStore)
                }
                .task(id: accountStore.isLoggedIn) {
                    if accountStore.isLoggedIn {
                        await ensureLoaded()
                    }
                }
                // Batch 62: segment loads trigger here, on the
                // stable Group — NOT from the picker's onChange.
                // Since batch 45 the picker lives inside the
                // per-segment List headers and the spinner/error
                // branches, so switching segments replaces the
                // picker view in the same update that changes
                // `segment`: the old picker's onChange never
                // fires and the new one starts already at the
                // new value. Following (segment 2) therefore
                // never started its first load from 0.6.10 on
                // (0.6.9's safeAreaInset picker had stable
                // identity and worked; device-confirmed by
                // rollback comparison 2026-12-15). task(id:)
                // re-runs on every segment change regardless
                // of branch identity; the store coalesces
                // duplicates onto one in-flight load.
                .task(id: segment) {
                    if accountStore.isLoggedIn {
                        await ensureLoaded()
                    }
                }
                .onAppear {
                    if accountStore.isLoggedIn {
                        Task { await ensureLoaded() }
                    }
                }
                // Batch 21 (was batch 15 on HomeView): the overlay
                // account entry shows the avatar once the profile is
                // in; fetch it here if the account page hasn't already
                // (refreshProfile no-ops logged out and swallows
                // failures). This touches ONLY the profile.
                .task {
                    if accountStore.isLoggedIn, accountStore.profile == nil {
                        await accountStore.refreshProfile()
                    }
                }
            }
            // Batch 23 item 2: the account button lives here, as
            // a plain overlay in the navigation bar's top-right
            // corner — NOT in a ToolbarItem. iOS 26 wraps every
            // ToolbarItem in a fixed-height glass capsule that
            // .buttonStyle(.plain) cannot reach: batch 22's fix
            // failed on device (the 53x44pt capsule survived,
            // photo squeezed inside it). No toolbar styling can
            // make this a circle, so the button left the toolbar
            // entirely. In the overlay there is no capsule at
            // all — the only visible shape is the 44x44 circular
            // label itself. Position matches the old toolbar
            // slot: trailing 16pt, top = safe-area top, 44pt
            // tall, i.e. centred in the 44pt bar row under the
            // status bar. The overlay is fixed to the
            // NavigationStack (not the scrolling content), so it
            // stays put when the large title collapses on scroll,
            // exactly like a toolbar item would — and it sits
            // above the large title / segmented picker, never
            // covering them. Batch 36: the button itself is the
            // shared AccountAvatarButton; batch 39 removed the
            // Home / History copies after three rounds of
            // cross-page position mismatch on device, so this
            // overlay on 我的 is now the only account entry.
            // This view keeps the overlay positioning and its
            // own login sheet for the login guide's 去登录
            // button.
            .overlay(alignment: .topTrailing) {
                AccountAvatarButton()
                    .padding(.trailing, 16)
                    .padding(.top, proxy.safeAreaInsets.top)
            }
        }
    }

    /// Batch 19: every appearance / login / segment switch funnels
    /// here. loadIfNeeded makes it a no-op for segments that have
    /// already loaded. (The history segment's dirty-mark
    /// revalidation moved to HistoryView with the segment itself
    /// in batch 21.)
    private func ensureLoaded() async {
        await store.loadIfNeeded(segment: segment, services: services)
    }

    private var loginGuide: some View {
        ContentUnavailableView {
            Label("登录后查看我的", systemImage: "person.crop.circle")
        } description: {
            Text("订阅更新和关注的主播都需要登录你的喜马拉雅账号。")
        } actions: {
            Button("去登录") { showLogin = true }
                .buttonStyle(.glassProminent)
        }
    }

    /// Batch 45: the segment picker is the List's section header
    /// (plain style pins section headers). Batch 42 floated it in
    /// a top safe-area inset, which fixed the scroll/frost
    /// behaviour but cost the large title: on device the 我的
    /// page at rest showed no large title at all — the picker sat
    /// directly under the status bar and the bar was frosted from
    /// the start, because the inset shrinks the scroll view's top
    /// safe area so the navigation bar treats the page as already
    /// scrolled. As a section header the picker lives inside the
    /// scroll content: at rest the large title shows with the
    /// picker under it; scrolling collapses the title, frosts
    /// the bar and pins the picker — the same behaviour as
    /// 历史. The loading / error states keep the picker visible
    /// in a plain VStack (no scroll there, so the large title
    /// shows and nothing jumps on segment switch).
    private var content: some View {
        Group {
            // Batch 57: spin until the segment has actually
            // loaded once — isLoading alone could be false
            // while a first load was still queued behind
            // another caller, flashing the empty state.
            // Batch 59: key the spinner to the segment's own
            // in-flight load. A segment that is neither
            // loaded nor loading (its load died without an
            // error, or the 30s watchdog fired) shows the
            // retry view instead of spinning forever.
            if currentIsEmpty, store.errorText == nil,
               store.loadingSegments.contains(segment)
                || !store.attemptedSegments.contains(segment) {
                VStack(spacing: 0) {
                    segmentPicker
                    ProgressView("加载中…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if currentIsEmpty,
                      !store.hasLoaded(segment: segment, services: services) {
                VStack(spacing: 0) {
                    segmentPicker
                    ErrorRetryView(message: store.errorText ?? "加载失败，请重试") {
                        Task { await store.refresh(segment: segment, services: services) }
                    }
                }
            } else if let errorText = store.errorText, currentIsEmpty {
                VStack(spacing: 0) {
                    segmentPicker
                    ErrorRetryView(message: errorText) {
                        Task { await store.refresh(segment: segment, services: services) }
                    }
                }
            } else {
                segmentList
            }
        }
    }

    /// Batch 45: the picker as a plain-list section header. The
    /// default header insets are zeroed so the .bar strip spans
    /// the full width edge to edge, and textCase is cleared so
    /// no header styling leaks into the picker row.
    ///
    /// Batch 47 (three characterizations on device, 0.6.10):
    /// the pinned picker stopped too high and overlapped the
    /// avatar button (the NavigationStack-level overlay at the
    /// top safe area, sitting on the 关注的主播 segment's
    /// right end), and hairlines around the picker strip —
    /// the section separators plus the picker's own bottom
    /// Divider — looked abrupt. Yuan's call: hide the picker
    /// while scrolling. So: the Divider is gone and the
    /// sections hide their separators (see segmentList), and
    /// the picker collapses on scroll down (PickerVisibility
    /// Tracker below: hidden past ~80pt of downward scroll,
    /// back on scroll up or under 40pt from the top). The 44pt
    /// band on top of the header (the navigation bar's height)
    /// stays in both states: it keeps the visible picker below
    /// the bar's title/avatar row, and when the picker is
    /// hidden it remains as a frosted placeholder so the
    /// pinned header never overlaps the avatar row and the
    /// content shift is only the animated picker height. The
    /// .bar background covers the whole header including that
    /// band, so it reads as one frosted surface with the bar
    /// and leaves no seam line. At rest the band is just extra
    /// space between the large title and the picker.
    /// Batch 49 (device, 0.6.11): the .bar background covering
    /// the whole header — including the 44pt band — rendered
    /// as one big flat gray slab under the small title (the
    /// band has nothing in it, so its frosted fill read as a
    /// solid block, unlike the navigation bar's own blur over
    /// scrolling content). The band is now transparent: the
    /// bar's blur and the content scrolling under it show
    /// through, and only the picker row itself keeps the .bar
    /// fill (segmentPicker's own background), so the frosted
    /// strip is exactly the picker's height.
    /// Batch 53 (device, 0.6.15): at rest the always-on 44pt
    /// band pushed the picker 44pt lower than the pre-batch-47
    /// layout. The band now grows with the first 44pt of
    /// scroll (PickerVisibilityTracker drives bandHeight), so
    /// at rest the picker sits right under the large title
    /// and full clearance is reached before the header pins.
    /// Batch 58 (device, 0.6.16): the band — even transparent
    /// — extended the top frosted region 44pt below the
    /// navigation bar, so 我的 scrolled frost was taller
    /// than 历史/首页. The band is gone: the picker hides
    /// before the header pins (dist > 48) and returns only
    /// near the top (dist < 40) with the large title, so
    /// the pinned header contributes zero height and the
    /// frost matches the other pages. The avatar never
    /// overlaps: the picker is gone before it could reach
    /// the bar row.
    private var segmentPickerHeader: some View {
        VStack(spacing: 0) {
            if !pickerHidden {
                segmentPicker
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: pickerHidden)
        .textCase(nil)
        .listRowInsets(EdgeInsets())
    }

    private var segmentPicker: some View {
        // Batch 21: only 订阅 / 关注的主播 remain here — the
        // tags keep their LibraryStore segment indices (0 / 2);
        // 历史 is segment 1 in the store but lives in
        // HistoryView now.
        Picker("我的", selection: $segment) {
            Text("订阅").tag(0)
            Text("关注的主播").tag(2)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        // Batch 47: no bottom Divider any more — with the
        // section separators hidden (segmentList), the .bar
        // strip meets the list and the navigation bar without
        // a visible seam line.
        // Batch 51 (device comparison, 0.6.12): the .bar fill
        // still read as a gray band behind the picker at
        // rest, which the pre-47 layout did not have. The
        // row now takes the list's own background colour:
        // invisible at rest, and when pinned it hides rows
        // scrolling under it without a gray strip.
        .background(Color(.systemBackground))
        .onChange(of: segment) {
            // A fresh segment starts at its top; the picker
            // shows again (the scroll tracker would also catch
            // this, but switching must not depend on it).
            // Batch 62: loading moved to the body's
            // task(id: segment) — this onChange sits on the
            // picker, whose view identity changes with the
            // segment branch, so it cannot be trusted to
            // fire on a switch.
            pickerHidden = false
        }
    }

    @ViewBuilder
    private var segmentList: some View {
        switch segment {
        case 0:
            List {
                Section {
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
                } header: {
                    segmentPickerHeader
                }
                // Batch 47: no section hairlines around the
                // picker strip (top or bottom edge).
                .listSectionSeparator(.hidden)
            }
            .listStyle(.plain)
            .modifier(PickerVisibilityTracker(hidden: $pickerHidden))
            .refreshable { await store.refresh(segment: 0, services: services) }
        default:
            List {
                Section {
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
                } header: {
                    segmentPickerHeader
                }
                // Batch 47: no section hairlines around the
                // picker strip (top or bottom edge).
                .listSectionSeparator(.hidden)
            }
            .listStyle(.plain)
            .modifier(PickerVisibilityTracker(hidden: $pickerHidden))
            .refreshable { await store.refresh(segment: 2, services: services) }
        }
    }
}

/// Batch 47: drives the segment picker's hide-on-scroll.
/// The tracked value is the distance scrolled from the top
/// (contentOffset plus the top content inset, so 0 at rest
/// regardless of the large-title inset). Scrolling down past
/// ~80pt hides the picker; scrolling up, or coming back
/// within 40pt of the top, shows it again. The 2pt direction
/// deadband keeps rubber-band jitter from flickering it.
/// onScrollGeometryChange is iOS 18+; the deployment target
/// is iOS 26, and it applies to List as a scroll view.
private struct PickerVisibilityTracker: ViewModifier {
    @Binding var hidden: Bool

    /// Distance at the last visibility toggle (batch 56
    /// hysteresis: a toggle needs 12pt of travel since the
    /// previous one, so rubber-band jitter cannot flicker
    /// the picker).
    @State private var lastToggleDist: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: ScrollSnapshot.self) { geometry in
                ScrollSnapshot(
                    dist: geometry.contentOffset.y + geometry.contentInsets.top,
                    maxDist: geometry.contentSize.height
                        - geometry.containerSize.height
                        + geometry.contentInsets.top
                        + geometry.contentInsets.bottom)
            } action: { oldValue, newValue in
                // Batch 58: no clearance band any more. The
                // picker hides at dist > 48 — before the
                // header pins and before it could reach the
                // avatar's bar row — and returns only within
                // 40pt of the top, with the large title. The
                // pinned header is then zero-height, so the
                // frosted region matches the other pages.
                // Batch 56: freeze visibility while
                // overscrolled past either end (bottom bounce
                // oscillated the offset and twitched the
                // page), and require 12pt of travel since
                // the last toggle before toggling again.
                let dist = newValue.dist
                if dist < 40 {
                    if hidden {
                        hidden = false
                        lastToggleDist = dist
                    }
                    return
                }
                if dist > newValue.maxDist - 1 || dist < 0 {
                    return
                }
                if !hidden, dist > 48, dist - lastToggleDist > 12 {
                    hidden = true
                    lastToggleDist = dist
                }
            }
    }

    private struct ScrollSnapshot: Equatable {
        let dist: CGFloat
        let maxDist: CGFloat
    }
}
