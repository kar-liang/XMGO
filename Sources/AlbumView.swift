import SwiftUI

// MARK: - Album queue pager (batch 5b)
//
// Owns the catalogue paging state for the *playback queue* of one album:
// when PlayerEngine hits the end of the loaded queue it calls next()
// (installed as engine.queueExtender) to fetch the following page. The
// album page's own list paging is independent — the engine dedupes by
// track ID when appending, so overlapping fetches are harmless.

@MainActor
final class AlbumQueuePager {
    let albumId: String
    let ascending: Bool
    private let services: AppServices
    private var nextPage: Int
    private var loadedCount: Int
    private let total: Int

    init(albumId: String, ascending: Bool, services: AppServices,
         nextPage: Int, loadedCount: Int, total: Int) {
        self.albumId = albumId
        self.ascending = ascending
        self.services = services
        self.nextPage = nextPage
        self.loadedCount = loadedCount
        self.total = total
    }

    func next() async -> [Track]? {
        guard loadedCount < total else { return nil }
        do {
            let page = try await services.makeClient().album(
                albumId: albumId, page: nextPage, ascending: ascending)
            nextPage += 1
            loadedCount += page.tracks.count
            return page.tracks.isEmpty ? nil : page.tracks
        } catch {
            return nil
        }
    }
}

// MARK: - Album page cache (batch 20)
//
// Process-lifetime snapshots of recently visited album pages, so
// re-entering an album (even the same one, seconds later) renders
// the catalogue at once instead of re-fetching detail + pages from
// scratch. A snapshot mirrors exactly what AlbumView had on screen:
// the album detail, the loaded catalogue prefix in the current sort
// order, the paging cursor, the subscription state and the track
// the user was last looking at. Cloud resume state is deliberately
// NOT snapshotted — it is re-fetched on every entry (see
// silentRefresh / loadAccountState), so the cache can never mask a
// fresher cloud progress point.

struct AlbumSnapshot: Codable {
    let albumId: String
    /// Account identity the snapshot's account-bound fields
    /// (subscribed) belong to; catalogue data itself is public and
    /// identity-independent.
    var identity: String
    var album: Album
    var tracks: [Track]
    /// Last loaded catalogue page (1-based, matches `page` in the view).
    var page: Int
    var total: Int
    var ascending: Bool
    var subscribed: Bool?
    var playCount: Int?
    /// Last track row that entered the viewport; the restore anchor.
    var lastSeenTrackId: String?
}

@MainActor
@Observable
final class AlbumCacheStore {
    private(set) var snapshots: [String: AlbumSnapshot] = [:]
    @ObservationIgnored private var recency: [String] = []
    private let capacity = 5

    /// Batch 25: album snapshots are public catalogue data, so they
    /// are keyed by album id only (no identity in the key — the
    /// account-bound `subscribed` field is gated by snapshot
    /// identity at apply time, as before). 7-day TTL: every entry
    /// revalidates its first page on entry anyway, so a stale
    /// snapshot self-corrects instead of masking new episodes.
    private static let diskTTL: TimeInterval = 7 * 24 * 60 * 60
    private static let indexKey = "album-index"
    private static func diskKey(albumId: String) -> String { "album-\(albumId)" }

    /// Cold start: restores the last process's snapshots (at most
    /// the LRU capacity) into memory, so AlbumView's existing
    /// snapshot flow hits them exactly like in-process ones.
    init() {
        guard let ids: [String] = DiskCache.read(
            [String].self, key: Self.indexKey, maxAge: Self.diskTTL) else { return }
        for albumId in ids {
            guard let snapshot: AlbumSnapshot = DiskCache.read(
                AlbumSnapshot.self, key: Self.diskKey(albumId: albumId),
                maxAge: Self.diskTTL) else { continue }
            snapshots[albumId] = snapshot
            recency.append(albumId)
        }
    }

    func snapshot(for albumId: String) -> AlbumSnapshot? {
        guard let snapshot = snapshots[albumId] else { return nil }
        touch(albumId)
        return snapshot
    }

    func store(_ snapshot: AlbumSnapshot) {
        snapshots[snapshot.albumId] = snapshot
        touch(snapshot.albumId)
        // Batch 25: write through to disk, and delete the disk files
        // of evicted albums so the cache cannot grow past capacity.
        DiskCache.write(snapshot, key: Self.diskKey(albumId: snapshot.albumId))
        while recency.count > capacity {
            let victim = recency.removeFirst()
            snapshots.removeValue(forKey: victim)
            DiskCache.delete(key: Self.diskKey(albumId: victim))
        }
        writeIndex()
    }

    /// Anchor-only write-through from row appearances: cheaper than
    /// rebuilding a whole snapshot per scrolled row, and it never
    /// touches the catalogue fields.
    func updateAnchor(albumId: String, trackId: String) {
        guard var snapshot = snapshots[albumId],
              snapshot.lastSeenTrackId != trackId else { return }
        snapshot.lastSeenTrackId = trackId
        snapshots[albumId] = snapshot
        // Batch 25: keep the disk copy's anchor in step, so a cold
        // start restores the scroll position too.
        DiskCache.write(snapshot, key: Self.diskKey(albumId: albumId))
    }

    private func touch(_ albumId: String) {
        recency.removeAll { $0 == albumId }
        recency.append(albumId)
    }

    /// The LRU order itself lives on disk (no TTL of its own — the
    /// snapshots it points at carry theirs). The index is written
    /// on every store; a missing/corrupt index simply means no
    /// restore, never a crash.
    private func writeIndex() {
        DiskCache.write(recency, key: Self.indexKey)
    }
}

// MARK: - Album page (batch 5b; MeloX-style redesign in batch 9)
//
// Layout follows the Apple Music / MeloX album page: cover-colour
// ambient background (extraction shared with the player page via
// CoverColorExtractor), in-album search capsule, centred cover / title /
// anchor / meta, a three-piece button row (sort · play · subscribe),
// collapsible intro, then the catalogue list. All batch 5b/6 behaviour
// is preserved: catalogue paging, sort toggle, subscription read-back,
// per-track comments (swipe), album reviews (now in the toolbar menu),
// in-album search, cloud-resume positioning and queue cross-page
// extension. The standalone resume banner is gone — its information
// moved into the play button (label + caption line below the row).

struct AlbumView: View {
    @Environment(AppServices.self) private var services
    @Environment(PlayerEngine.self) private var engine
    @EnvironmentObject private var accountStore: AccountStore

    let albumId: String
    var seed: Album? = nil

    @State private var album: Album?
    @State private var tracks: [Track] = []
    @State private var page = 0
    @State private var total = 0
    @State private var ascending = true
    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?
    @State private var subscribed: Bool?
    @State private var cloudRecord: HistoryRecord?
    @State private var statusText: String?
    @State private var showSearch = false
    // Phase 2: per-track comments + album reviews destinations.
    @State private var commentTrack: Track?
    @State private var showComments = false
    @State private var showReviews = false
    @State private var showAnchor = false
    // Batch 9: play count (overview `playTimes`, falling back to the
    // album payload's whitelisted `play`) + intro folding + ambient tint.
    @State private var playCount: Int?
    @State private var introExpanded = false
    @State private var extractor = CoverColorExtractor()
    // Batch 20: cache anchor (last track row seen) + the one-shot
    // scroll-restore target armed by applySnapshot.
    @State private var lastSeenTrackId: String?
    @State private var pendingRestoreTrackId: String?

    private var hasMore: Bool { tracks.count < total }
    private var displayAlbum: Album? { album ?? seed }

    var body: some View {
        ZStack {
            AlbumAmbientBackground(color: extractor.color, seed: albumId)
            content
        }
        // No inline title: the album name lives in the centred header.
        // The system back button stays — on iOS 26 it already renders
        // as a glass circle; the bar is forced to the dark scheme so it
        // reads correctly over the ambient background.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 16) {
                    // Share button removed (user request, batch 17 follow-up).
                    Menu {
                        if let subscribed {
                            Button {
                                Task { await toggleSubscribe(subscribed) }
                            } label: {
                                Label(subscribed ? "取消订阅" : "订阅",
                                      systemImage: subscribed ? "bookmark.fill" : "bookmark")
                            }
                        }
                        Button {
                            showReviews = true
                        } label: {
                            Label("评价", systemImage: "star.bubble")
                        }
                        .disabled(album == nil)
                        Button {
                            toggleSort()
                        } label: {
                            Label(ascending ? "切换为倒序" : "切换为正序",
                                  systemImage: ascending ? "arrow.up" : "arrow.down")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body.weight(.semibold))
                    }
                }
                .foregroundStyle(.white)
            }
        }
        .navigationDestination(isPresented: $showSearch) {
            if let album {
                AlbumSearchView(album: album)
            }
        }
        .navigationDestination(isPresented: $showComments) {
            if let commentTrack {
                TrackCommentsView(track: commentTrack)
            }
        }
        .navigationDestination(isPresented: $showReviews) {
            if let album {
                AlbumReviewsView(album: album)
            }
        }
        .task {
            // Batch 20 entry flow: a cache hit renders the snapshot
            // synchronously (no spinner, no empty flash) and then
            // revalidates quietly; a miss — or a surviving view whose
            // state is already populated — keeps the old behaviour
            // split the same way (silent revalidation, never a reset).
            let hadContent = !tracks.isEmpty
            var appliedSnapshot = false
            if !hadContent, let snapshot = services.albumCache.snapshot(for: albumId) {
                applySnapshot(snapshot)
                appliedSnapshot = true
            }
            refreshAmbient()
            if hadContent || appliedSnapshot {
                await silentRefresh()
            } else {
                await reload()
            }
        }
    }

    private var shareText: String {
        "\(displayAlbum?.title ?? "专辑")\nhttps://www.ximalaya.com/album/\(albumId)"
    }

    // MARK: content states

    @ViewBuilder
    private var content: some View {
        if tracks.isEmpty, isLoading {
            ProgressView("加载中…")
                .tint(.white)
                .foregroundStyle(.white)
        } else if tracks.isEmpty, let errorText {
            ErrorRetryView(message: errorText) {
                Task { await reload() }
            }
            .environment(\.colorScheme, .dark)
        } else {
            ScrollViewReader { proxy in
                List {
                    headerRow
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(track, index: index)
                            .id(track.id)
                    }
                    if isPaging || !hasMore {
                        PagingFooterView(isLoading: isPaging, hasMore: hasMore)
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.colorScheme, .dark)
                .refreshable { await reload() }
                // Batch 20: one-shot scroll restore. Fires from
                // onAppear when the List is built after the snapshot
                // was applied, or from onChange when the List was
                // already on screen — whichever comes second; the
                // pending id is consumed by the first one to run.
                .onAppear { restoreScrollIfNeeded(proxy) }
                .onChange(of: pendingRestoreTrackId) { _, _ in
                    restoreScrollIfNeeded(proxy)
                }
            }
        }
    }

    /// Scrolls once to the snapshot's anchor track (no animation, so
    /// it reads as "the page was just left here"), then disarms.
    /// Only applySnapshot arms it — silent refreshes and user
    /// scrolling never call this, so nothing fights the user.
    private func restoreScrollIfNeeded(_ proxy: ScrollViewProxy) {
        guard let target = pendingRestoreTrackId,
              tracks.contains(where: { $0.id == target }) else { return }
        pendingRestoreTrackId = nil
        DispatchQueue.main.async {
            proxy.scrollTo(target, anchor: .top)
        }
    }

    // MARK: header

    private var headerRow: some View {
        VStack(spacing: 16) {
            searchCapsule
            coverBlock
            titleBlock
            if let metaText {
                Text(metaText)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
            }
            buttonRow
            resumeCaption
            introBlock
            if let statusText {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
            }
        }
        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 18, trailing: 20))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var searchCapsule: some View {
        Button {
            showSearch = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                Text("在专辑中搜索")
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.7))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.white.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(album == nil)
    }

    private static var bigCoverSize: CGFloat {
        min(UIScreen.main.bounds.width * 0.58, 300)
    }

    private var coverBlock: some View {
        CoverImage(url: displayAlbum?.coverUrl, size: Self.bigCoverSize)
            .shadow(color: .black.opacity(0.45), radius: 24, x: 0, y: 12)
            .frame(maxWidth: .infinity)
    }

    private var titleBlock: some View {
        VStack(spacing: 6) {
            Text(displayAlbum?.title ?? "")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            artistLine
        }
    }

    @ViewBuilder
    private var artistLine: some View {
        if let artist = displayAlbum?.artist, !artist.isEmpty {
            // Tappable when the album payload carries the anchor uid
            // (Album.anchorUid); plain text otherwise.
            if let anchorUid = displayAlbum?.anchorUid {
                // Plain button + navigationDestination: a NavigationLink in
                // this container renders as a full-width row with a system
                // disclosure chevron stranded at the right edge (user flagged
                // it as clutter). The name alone stays tappable, centred.
                Button {
                    showAnchor = true
                } label: {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .buttonStyle(.plain)
                .navigationDestination(isPresented: $showAnchor) {
                    AnchorView(uid: anchorUid)
                }
            } else {
                Text(artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private var metaText: String? {
        var parts: [String] = []
        let count = total > 0 ? total : (displayAlbum?.total ?? 0)
        if count > 0 { parts.append("共 \(count) 集") }
        if let playCount { parts.append("播放 \(formatXmlyCount(playCount))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: button row (sort · play · subscribe)

    private var buttonRow: some View {
        HStack(spacing: 18) {
            sortButton
            playButton
            subscribeButton
        }
        .frame(maxWidth: .infinity)
    }

    private var sortButton: some View {
        Button {
            toggleSort()
        } label: {
            Image(systemName: ascending ? "arrow.down" : "arrow.up")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(ascending ? "当前正序，切换为倒序" : "当前倒序，切换为正序")
    }

    private var resumeRecord: HistoryRecord? {
        guard let cloudRecord, cloudRecord.position > 0 else { return nil }
        return cloudRecord
    }

    private var playButton: some View {
        Button {
            if let resumeRecord {
                Task { await resumeFromCloud(resumeRecord) }
            } else {
                playFrom(startIndex: 0)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "play.fill")
                Text(resumeRecord != nil ? "继续收听" : "播放")
            }
            .font(.headline)
            .foregroundStyle(.black)
            .padding(.horizontal, 40)
            .padding(.vertical, 15)
            .background(Color.white, in: Capsule())
            .shadow(color: .black.opacity(0.3), radius: 12, x: 0, y: 6)
        }
        .buttonStyle(.plain)
        .disabled(tracks.isEmpty)
    }

    private var subscribeButton: some View {
        Button {
            if let subscribed {
                Task { await toggleSubscribe(subscribed) }
            } else if !accountStore.isLoggedIn {
                statusText = "登录后可订阅"
            }
        } label: {
            Image(systemName: (subscribed ?? false) ? "bookmark.fill" : "bookmark")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .opacity(subscribed == nil ? 0.45 : 1)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(subscribed == true ? "已订阅，点按取消订阅" : "订阅")
    }

    @ViewBuilder
    private var resumeCaption: some View {
        if let record = resumeRecord {
            Text(resumeCaptionText(record))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
        }
    }

    private func resumeCaptionText(_ record: HistoryRecord) -> String {
        var parts: [String] = []
        if let index = tracks.firstIndex(where: { $0.id == record.trackId }) {
            parts.append("第 \(index + 1) 集")
        }
        if !record.title.isEmpty { parts.append(record.title) }
        parts.append("上次听到 \(formatPlaybackTime(record.position))")
        return parts.joined(separator: " · ")
    }

    // MARK: intro

    @ViewBuilder
    private var introBlock: some View {
        if let intro = displayAlbum?.intro, !intro.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(intro)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(introNeedsFold(intro) && !introExpanded ? 4 : nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if introNeedsFold(intro) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            introExpanded.toggle()
                        }
                    } label: {
                        Text(introExpanded ? "收起" : "展开")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Long intros collapse to four lines behind an expand toggle;
    /// short ones render in full with no toggle.
    private func introNeedsFold(_ intro: String) -> Bool { intro.count > 80 }

    // MARK: catalogue rows

    private func trackRow(_ track: Track, index: Int) -> some View {
        let isCurrent = engine.currentTrack?.id == track.id
        return Button {
            playFrom(startIndex: index)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    CoverImage(url: track.coverUrl, size: 48)
                    if isCurrent {
                        Image(systemName: "waveform")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                }
                Text("\(index + 1)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isCurrent ? Color.accentColor : .white.opacity(0.55))
                    .frame(width: 26, alignment: .center)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.accentColor : .white)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        if track.duration > 0 {
                            Text(formatPlaybackTime(track.duration))
                        }
                        if isVipTrack(track) {
                            Text("VIP")
                                .foregroundStyle(.orange)
                        } else if track.isPaid == true {
                            Text("VIP")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
                    if let record = cloudRecord, record.trackId == track.id,
                       track.duration > 0, record.position > 0 {
                        ProgressView(value: min(1, max(0, record.position / track.duration)))
                            .tint(.accentColor)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(.white.opacity(0.12))
        .onAppear {
            // Batch 20: keep the cache anchor at the last row the
            // user actually saw, so a re-entry can restore position.
            if lastSeenTrackId != track.id {
                lastSeenTrackId = track.id
                services.albumCache.updateAnchor(albumId: albumId, trackId: track.id)
            }
            if track.id == tracks.last?.id {
                Task { await loadMore() }
            }
        }
        .swipeActions(edge: .trailing) {
            Button {
                commentTrack = track
                showComments = true
            } label: {
                Label("评论", systemImage: "text.bubble")
            }
            .tint(.accentColor)
        }
    }

    /// Upstream treats `vipType` 1/2 as VIP-only content.
    private func isVipTrack(_ track: Track) -> Bool {
        if case .number(let value)? = track.raw["vipType"] {
            return value == 1 || value == 2
        }
        return false
    }

    // MARK: actions

    private func toggleSort() {
        ascending.toggle()
        Task { await reload() }
    }

    // MARK: playback

    private func playFrom(startIndex: Int) {
        guard !tracks.isEmpty else { return }
        engine.play(tracks: tracks, startIndex: startIndex, sourceAlbumId: albumId)
        let pager = AlbumQueuePager(
            albumId: albumId, ascending: ascending, services: services,
            nextPage: page + 1, loadedCount: tracks.count, total: total)
        engine.queueExtender = { await pager.next() }
    }

    private func resumeFromCloud(_ record: HistoryRecord) async {
        do {
            let history = try services.history()
            let hint = try await history.locateTrack(
                albumId: albumId, trackId: record.trackNumber,
                sort: ascending ? 0 : 1)
            // Make sure the catalogue page holding the track is loaded.
            while page < hint.page, hasMore {
                await loadMore()
            }
            if let index = tracks.firstIndex(where: { $0.id == record.trackId }) {
                playFrom(startIndex: index)
                engine.seek(to: record.position)
                return
            }
            _ = hint
        } catch {
            // Fall through to the single-track path below.
        }
        do {
            let track = try await services.makeClient().track(trackId: record.trackNumber)
            engine.play(track: track)
            engine.seek(to: record.position)
        } catch {
            statusText = describe(error)
        }
    }

    // MARK: library actions

    private func toggleSubscribe(_ current: Bool) async {
        do {
            try await services.experience().setSubscribed(
                albumId: albumId, subscribed: !current)
            subscribed = !current
            writeSnapshot()
            services.invalidateLibrary()
            statusText = !current ? "已订阅" : "已取消订阅"
        } catch {
            statusText = describe(error)
        }
    }

    // MARK: ambient + meta

    /// Feeds the shared CoverColorExtractor with the album cover. The
    /// extractor is keyed by track id and reads `coverUrl`, so the album
    /// cover is probed through a lightweight Track shell — the extraction
    /// and its cache stay the single implementation the player page uses.
    private func refreshAmbient() {
        guard let coverUrl = displayAlbum?.coverUrl,
              let probe = try? Track(id: albumId, coverUrl: coverUrl) else {
            extractor.update(track: nil)
            return
        }
        extractor.update(track: probe)
    }

    /// Play count, mirroring upstream catalogue_page: the overview map's
    /// `playTimes` wins, the album payload's whitelisted `play` is the
    /// fallback; when neither exists the meta line omits the count.
    private func extractPlayCount(overview: [String: JSONValue]?) {
        if let overview, overview["playTimes"] != nil {
            playCount = xmlyCount(overview["playTimes"])
            return
        }
        if playCount == nil, let rawPlay = displayAlbum?.raw["play"] {
            playCount = xmlyCount(rawPlay)
        }
    }

    // MARK: loading

    // MARK: batch 20 cache plumbing

    /// Renders a snapshot synchronously. Account-bound state is
    /// honoured only when the snapshot was taken under the current
    /// account identity — after an account switch the catalogue
    /// (public data) still renders instantly, but `subscribed`
    /// starts unknown again instead of leaking the previous
    /// account's state. Arms the one-shot scroll restore when the
    /// anchor track is part of the snapshot.
    private func applySnapshot(_ snapshot: AlbumSnapshot) {
        album = snapshot.album
        tracks = snapshot.tracks
        page = snapshot.page
        total = snapshot.total
        ascending = snapshot.ascending
        playCount = snapshot.playCount
        let identity = services.accountStore.credentials?.identity ?? "anonymous"
        subscribed = snapshot.identity == identity ? snapshot.subscribed : nil
        lastSeenTrackId = snapshot.lastSeenTrackId
        if let anchor = snapshot.lastSeenTrackId,
           snapshot.tracks.contains(where: { $0.id == anchor }) {
            pendingRestoreTrackId = anchor
        }
        errorText = nil
    }

    /// Background revalidation after a cache hit. Re-fetches page 1
    /// in the snapshot's sort order and compares track IDs:
    /// - First page unchanged → the loaded catalogue (however many
    ///   pages deep) stays exactly as it is; only detail-level
    ///   fields move (album payload, total, play count, and — via
    ///   loadAccountState — subscription + cloud resume record).
    /// - First page changed (new episodes prepended in descending
    ///   order, removals, reordering) → the loaded catalogue resets
    ///   to the fresh first page, keeping the sort order. No
    ///   programmatic scrolling happens either way, so a user who
    ///   has already started scrolling is never yanked.
    /// Failures are silent: the snapshot keeps rendering.
    /// Cloud resume stays authoritative — cloudRecord is not part
    /// of the snapshot and is re-fetched here on every entry, so a
    /// fresher cloud point always wins over anything cached.
    private func silentRefresh() async {
        do {
            let result = try await services.makeClient().album(
                albumId: albumId, page: 1, ascending: ascending)
            if !result.tracks.isEmpty || tracks.isEmpty {
                let freshIds = result.tracks.map(\.id)
                let cachedIds = tracks.prefix(freshIds.count).map(\.id)
                album = result.album
                total = result.total
                if freshIds != cachedIds {
                    tracks = result.tracks
                    page = result.page
                }
                errorText = nil
            }
        } catch {
            // Silent: the snapshot stays on screen.
        }
        refreshAmbient()
        extractPlayCount(overview: nil)
        if accountStore.isLoggedIn {
            await loadAccountState()
        }
        writeSnapshot()
    }

    /// Mirrors the view's current state into the process cache.
    /// No-ops until an album payload exists (nothing worth caching
    /// before the first successful load).
    private func writeSnapshot() {
        guard let album else { return }
        services.albumCache.store(AlbumSnapshot(
            albumId: albumId,
            identity: services.accountStore.credentials?.identity ?? "anonymous",
            album: album,
            tracks: tracks,
            page: page,
            total: total,
            ascending: ascending,
            subscribed: subscribed,
            playCount: playCount,
            lastSeenTrackId: lastSeenTrackId))
    }

    private func reload() async {
        isLoading = tracks.isEmpty
        do {
            let result = try await services.makeClient().album(
                albumId: albumId, page: 1, ascending: ascending)
            album = result.album
            tracks = result.tracks
            page = result.page
            total = result.total
            errorText = nil
        } catch {
            if tracks.isEmpty { errorText = describe(error) }
            isLoading = false
            return
        }
        isLoading = false
        refreshAmbient()
        extractPlayCount(overview: nil)
        if accountStore.isLoggedIn {
            await loadAccountState()
        }
        writeSnapshot()
    }

    private func loadAccountState() async {
        if let experience = try? services.experience() {
            subscribed = try? await experience.isSubscribed(albumId: albumId)
        }
        if let history = try? services.history() {
            cloudRecord = try? await history.progress(albumId: albumId)
        }
        // The overview endpoint needs an account; it also carries the
        // play count the plain catalogue payload may not have.
        if let overview = try? await services.makeClient().albumOverview(albumId: albumId) {
            extractPlayCount(overview: overview)
        }
    }

    private func loadMore() async {
        guard hasMore, !isPaging else { return }
        isPaging = true
        do {
            let result = try await services.makeClient().album(
                albumId: albumId, page: page + 1, ascending: ascending)
            let known = Set(tracks.map(\.id))
            tracks.append(contentsOf: result.tracks.filter { !known.contains($0.id) })
            page = result.page
            total = result.total
            // Batch 20: fold the newly loaded page into the snapshot.
            writeSnapshot()
        } catch { }
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

// MARK: - Ambient background (album page)
//
// Same gradient composition as the player page's AmbientBackground —
// that view is file-private to PlayerView.swift and the player page is
// not touched by this batch, so the ~10 lines of gradient are mirrored
// here; the colour itself comes from the one shared CoverColorExtractor
// implementation (no second extraction code).

private struct AlbumAmbientBackground: View {
    let color: Color
    let seed: String

    var body: some View {
        ZStack {
            Color.black
            LinearGradient(
                colors: [color, color.opacity(0.5), Color.black.opacity(0.94)],
                startPoint: .top, endPoint: .bottom)
                .id(seed)
                .transition(.opacity)
        }
        // Batch 22: MeloX has no per-album ambient crossfade; the
        // duration is normalised into its background-crossfade
        // family (easeInOut 0.55, NowPlayingBackground style swap).
        .animation(.easeInOut(duration: 0.55), value: seed)
        .ignoresSafeArea()
    }
}
