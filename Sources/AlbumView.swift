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

// MARK: - Album page (batch 5b)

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
    @State private var favoriteIds: Set<String> = []
    @State private var cloudRecord: HistoryRecord?
    @State private var statusText: String?
    @State private var showSearch = false
    // Phase 2: per-track comments + album reviews destinations.
    @State private var commentTrack: Track?
    @State private var showComments = false
    @State private var showReviews = false

    private var hasMore: Bool { tracks.count < total }

    var body: some View {
        Group {
            if tracks.isEmpty, isLoading {
                ProgressView("加载中…")
            } else if tracks.isEmpty, let errorText {
                ErrorRetryView(message: errorText) {
                    Task { await reload() }
                }
            } else {
                List {
                    headerSection
                    if let cloudRecord, cloudRecord.position > 0 {
                        resumeSection(cloudRecord)
                    }
                    controlsSection
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(track, index: index)
                    }
                    if isPaging || !hasMore {
                        PagingFooterView(isLoading: isPaging, hasMore: hasMore)
                    }
                }
                .listStyle(.plain)
                .refreshable { await reload() }
            }
        }
        .navigationTitle(album?.title ?? seed?.title ?? "专辑")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .disabled(album == nil)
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
        .task { await reload() }
    }

    // MARK: sections

    private var headerSection: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                CoverImage(url: (album ?? seed)?.coverUrl, size: 92)
                VStack(alignment: .leading, spacing: 5) {
                    Text((album ?? seed)?.title ?? "")
                        .font(.headline)
                        .lineLimit(3)
                    if let artist = (album ?? seed)?.artist, !artist.isEmpty {
                        // Phase 2: tappable when the album payload
                        // carries the anchor uid (Album.anchorUid);
                        // plain text otherwise.
                        if let anchorUid = (album ?? seed)?.anchorUid {
                            NavigationLink {
                                AnchorView(uid: anchorUid)
                            } label: {
                                HStack(spacing: 3) {
                                    Text(artist)
                                        .font(.subheadline)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                }
                                .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(artist)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if total > 0 {
                        Text("共 \(total) 集")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    subscribeButton
                }
                Spacer(minLength: 0)
            }
            if let intro = (album ?? seed)?.intro, !intro.isEmpty {
                Text(intro)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            if let statusText {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var subscribeButton: some View {
        if accountStore.isLoggedIn, let subscribed {
            Button {
                Task { await toggleSubscribe(subscribed) }
            } label: {
                Label(subscribed ? "已订阅" : "订阅",
                      systemImage: subscribed ? "bookmark.fill" : "bookmark")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.glass)
            .tint(subscribed ? .accentColor : .secondary)
        }
    }

    private func resumeSection(_ record: HistoryRecord) -> some View {
        Section {
            Button {
                Task { await resumeFromCloud(record) }
            } label: {
                HStack {
                    Image(systemName: "play.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("继续收听：\(record.title)")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text("上次听到 \(formatPlaybackTime(record.position))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var controlsSection: some View {
        Section {
            HStack {
                Button {
                    playFrom(startIndex: 0)
                } label: {
                    Label("播放全集", systemImage: "play.fill")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.glassProminent)
                Spacer()
                Button {
                    ascending.toggle()
                    Task { await reload() }
                } label: {
                    Label(ascending ? "正序" : "倒序",
                          systemImage: ascending ? "arrow.down" : "arrow.up")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.glass)
                Button {
                    showReviews = true
                } label: {
                    Label("评价", systemImage: "star.bubble")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.glass)
                .disabled(album == nil)
            }
            .listRowSeparator(.hidden)
        }
    }

    private func trackRow(_ track: Track, index: Int) -> some View {
        Button {
            playFrom(startIndex: index)
        } label: {
            TrackRowView(
                track: track,
                isCurrent: engine.currentTrack?.id == track.id,
                isFavorite: favoriteIds.contains(track.id),
                progress: cloudRecord?.trackId == track.id ? cloudRecord?.position : nil)
        }
        .buttonStyle(.plain)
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
            if accountStore.isLoggedIn {
                Button {
                    Task { await toggleFavorite(track) }
                } label: {
                    Label(favoriteIds.contains(track.id) ? "取消收藏" : "收藏",
                          systemImage: favoriteIds.contains(track.id) ? "heart.slash" : "heart")
                }
                .tint(.red)
            }
        }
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

    private func toggleFavorite(_ track: Track) async {
        let target = !favoriteIds.contains(track.id)
        do {
            try await services.experience().setFavorite(track: track, favorite: target)
            if target {
                favoriteIds.insert(track.id)
            } else {
                favoriteIds.remove(track.id)
            }
            services.invalidateLibrary()
        } catch {
            statusText = describe(error)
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
        if accountStore.isLoggedIn {
            await loadAccountState()
        }
    }

    private func loadAccountState() async {
        if let experience = try? services.experience() {
            subscribed = try? await experience.isSubscribed(albumId: albumId)
            // First isFavorite call performs the (cached) membership
            // scan; the rest are set lookups on the same service.
            var favorites: Set<String> = []
            for track in tracks {
                if let hit = try? await experience.isFavorite(trackId: track.number),
                   hit {
                    favorites.insert(track.id)
                }
            }
            favoriteIds = favorites
        }
        if let history = try? services.history() {
            cloudRecord = try? await history.progress(albumId: albumId)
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
