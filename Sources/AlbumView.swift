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
    // Batch 9: play count (overview `playTimes`, falling back to the
    // album payload's whitelisted `play`) + intro folding + ambient tint.
    @State private var playCount: Int?
    @State private var introExpanded = false
    @State private var extractor = CoverColorExtractor()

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
                    ShareLink(item: shareText) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.body.weight(.medium))
                    }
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
            refreshAmbient()
            await reload()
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
            List {
                headerRow
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    trackRow(track, index: index)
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
                NavigationLink {
                    AnchorView(uid: anchorUid)
                } label: {
                    HStack(spacing: 3) {
                        Text(artist)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
            } else {
                Text(artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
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
                        withAnimation(.easeInOut(duration: 0.25)) {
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
                            Text("付费")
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
            .tint(.blue)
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
        .animation(.easeInOut(duration: 0.6), value: seed)
        .ignoresSafeArea()
    }
}
