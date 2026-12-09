import SwiftUI

// MARK: - Anchor UI (phase 2 batch 1)
//
// AnchorView: profile header (background banner, avatar, nickname,
// verification, intro, location, counts), the follow/unfollow button
// (login-gated; logged-out users get the login sheet instead of an
// error), and the albums / tracks segments. Albums push AlbumView;
// tracks play as a queue from the loaded list (no single album
// context, same as search results). AnchorFollowingView is the paged
// "who this account follows" list, entered from the bookshelf's
// 关注 segment.

struct AnchorView: View {
    @Environment(AppServices.self) private var services
    @Environment(PlayerEngine.self) private var engine
    @EnvironmentObject private var accountStore: AccountStore

    let uid: String

    @State private var profile: AnchorProfile?
    @State private var following: Bool?
    @State private var segment = 0

    @State private var albums: [AnchorAlbum] = []
    @State private var albumPage = 0
    @State private var albumHasMore = true
    @State private var tracks: [Track] = []
    @State private var trackPage = 0
    @State private var trackHasMore = true

    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?
    @State private var statusText: String?
    @State private var showLogin = false

    private var isSelf: Bool { accountStore.credentials?.uid == uid }
    private var currentIsEmpty: Bool {
        segment == 0 ? albums.isEmpty : tracks.isEmpty
    }
    private var currentHasMore: Bool {
        segment == 0 ? albumHasMore : trackHasMore
    }

    var body: some View {
        Group {
            if profile == nil, isLoading {
                ProgressView("加载中…")
            } else if profile == nil, let errorText {
                ErrorRetryView(message: errorText) {
                    Task { await reload() }
                }
            } else {
                List {
                    if let profile { headerSection(profile) }
                    if let statusText {
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .listRowSeparator(.hidden)
                    }
                    segmentPicker
                    if segment == 0 {
                        albumRows
                    } else {
                        trackRows
                    }
                    if isPaging || !currentHasMore {
                        if !currentIsEmpty {
                            PagingFooterView(isLoading: isPaging,
                                             hasMore: currentHasMore)
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable { await reload() }
            }
        }
        .navigationTitle(profile?.nickname ?? "主播")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLogin) {
            LoginView(store: accountStore)
        }
        .task { await reload() }
    }

    // MARK: header

    private func headerSection(_ profile: AnchorProfile) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if let background = profile.background {
                    AsyncImage(url: background) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.12)
                    }
                    .frame(height: 110)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                HStack(alignment: .top, spacing: 14) {
                    CoverImage(url: profile.avatar, size: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(profile.nickname)
                                .font(.headline)
                                .lineLimit(1)
                            if profile.verified {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            if let level = profile.level {
                                Text("Lv.\(level)")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !profile.verification.isEmpty {
                            Text(profile.verification)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if !profile.location.isEmpty {
                            Text(profile.location)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        countsLine(profile)
                    }
                    Spacer(minLength: 0)
                    followButton(profile)
                }
                if !profile.intro.isEmpty {
                    Text(profile.intro)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
            }
            .listRowSeparator(.hidden)
        }
    }

    private func countsLine(_ profile: AnchorProfile) -> some View {
        var parts: [String] = []
        if let fans = profile.fans { parts.append("粉丝 \(formatXmlyCount(fans))") }
        if let following = profile.following {
            parts.append("关注 \(formatXmlyCount(following))")
        }
        if let albums = profile.albums { parts.append("专辑 \(albums)") }
        if let tracks = profile.tracks { parts.append("声音 \(tracks)") }
        return Group {
            if !parts.isEmpty {
                Text(parts.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func followButton(_ profile: AnchorProfile) -> some View {
        if !isSelf {
            Button {
                Task { await toggleFollow() }
            } label: {
                Label(following == true ? "已关注" : "关注",
                      systemImage: following == true ? "person.fill.checkmark" : "person.badge.plus")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.glass)
            .tint(following == true ? .secondary : .accentColor)
        }
    }

    private var segmentPicker: some View {
        Section {
            Picker("内容", selection: $segment) {
                Text("专辑").tag(0)
                Text("声音").tag(1)
            }
            .pickerStyle(.segmented)
            .onChange(of: segment) {
                Task { await loadSegmentIfNeeded() }
            }
            .listRowSeparator(.hidden)
        }
    }

    // MARK: rows

    @ViewBuilder
    private var albumRows: some View {
        if albums.isEmpty, !isLoading {
            ContentUnavailableView("暂无专辑", systemImage: "rectangle.stack",
                                   description: Text("这位主播还没有公开的专辑。"))
            .listRowSeparator(.hidden)
        }
        ForEach(albums, id: \.album.id) { item in
            NavigationLink {
                AlbumView(albumId: item.album.id, seed: item.album)
            } label: {
                AlbumRowView(album: item.album)
            }
            .onAppear {
                if item.album.id == albums.last?.album.id {
                    Task { await loadMore() }
                }
            }
        }
    }

    @ViewBuilder
    private var trackRows: some View {
        if tracks.isEmpty, !isLoading {
            ContentUnavailableView("暂无声音", systemImage: "waveform",
                                   description: Text("这位主播还没有公开的声音。"))
            .listRowSeparator(.hidden)
        }
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            Button {
                engine.play(tracks: tracks, startIndex: index)
            } label: {
                TrackRowView(track: track,
                             isCurrent: engine.currentTrack?.id == track.id)
            }
            .buttonStyle(.plain)
            .onAppear {
                if track.id == tracks.last?.id {
                    Task { await loadMore() }
                }
            }
        }
    }

    // MARK: actions

    private func toggleFollow() async {
        guard accountStore.isLoggedIn else {
            showLogin = true
            return
        }
        let current = following ?? false
        following = !current
        do {
            try await services.anchor().setFollowing(
                uid: uid, following: !current)
            statusText = !current ? "已关注" : "已取消关注"
            // Read the state back: the follow POST's already-applied
            // semantics live server-side, so confirm before trusting
            // the optimistic value.
            if let confirmed = try? await services.anchor().isFollowing(uid: uid) {
                following = confirmed
            }
        } catch {
            following = current
            statusText = describe(error)
        }
    }

    // MARK: loading

    private func reload() async {
        isLoading = profile == nil
        do {
            let anchor = try services.anchor()
            profile = try await anchor.profile(uid: uid)
            errorText = nil
            if accountStore.isLoggedIn, !isSelf {
                following = try? await anchor.isFollowing(uid: uid)
            } else {
                following = nil
            }
            albumPage = 0
            albumHasMore = true
            albums = []
            trackPage = 0
            trackHasMore = true
            tracks = []
            await loadSegment(reset: true)
        } catch {
            if profile == nil { errorText = describe(error) }
        }
        isLoading = false
    }

    private func loadSegmentIfNeeded() async {
        if segment == 0, albums.isEmpty, albumHasMore {
            await loadSegment(reset: true)
        }
        if segment == 1, tracks.isEmpty, trackHasMore {
            await loadSegment(reset: true)
        }
    }

    private func loadSegment(reset: Bool) async {
        do {
            let anchor = try services.anchor()
            if segment == 0 {
                let result = try await anchor.albums(
                    uid: uid, page: reset ? 1 : albumPage + 1, pageSize: 20)
                if reset { albums = result.items } else {
                    let known = Set(albums.map(\.album.id))
                    albums.append(contentsOf: result.items.filter {
                        !known.contains($0.album.id)
                    })
                }
                albumPage = result.page
                albumHasMore = result.hasMore
            } else {
                let result = try await anchor.tracks(
                    uid: uid, page: reset ? 1 : trackPage + 1, pageSize: 20)
                if reset { tracks = result.items } else {
                    let known = Set(tracks.map(\.id))
                    tracks.append(contentsOf: result.items.filter {
                        !known.contains($0.id)
                    })
                }
                trackPage = result.page
                trackHasMore = result.hasMore
            }
        } catch {
            if currentIsEmpty { statusText = describe(error) }
        }
    }

    private func loadMore() async {
        guard currentHasMore, !isPaging else { return }
        isPaging = true
        await loadSegment(reset: false)
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

// MARK: - Following list

struct AnchorFollowingView: View {
    @Environment(AppServices.self) private var services

    let uid: String

    @State private var profiles: [AnchorProfile] = []
    @State private var page = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?

    var body: some View {
        Group {
            if profiles.isEmpty, isLoading {
                ProgressView("加载中…")
            } else if profiles.isEmpty, let errorText {
                ErrorRetryView(message: errorText) {
                    Task { await reload() }
                }
            } else {
                List {
                    if profiles.isEmpty {
                        ContentUnavailableView(
                            "暂无关注", systemImage: "person.2",
                            description: Text("关注的主播会显示在这里。"))
                        .listRowSeparator(.hidden)
                    }
                    ForEach(profiles) { profile in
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
                            if profile.uid == profiles.last?.uid {
                                Task { await loadMore() }
                            }
                        }
                    }
                    if isPaging || !hasMore {
                        if !profiles.isEmpty {
                            PagingFooterView(isLoading: isPaging, hasMore: hasMore)
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable { await reload() }
            }
        }
        .navigationTitle("我关注的主播")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    private func reload() async {
        isLoading = profiles.isEmpty
        do {
            let result = try await services.anchor().following(uid: uid, page: 1)
            profiles = result.items
            page = 1
            hasMore = result.hasMore
            errorText = nil
        } catch {
            if profiles.isEmpty { errorText = describe(error) }
        }
        isLoading = false
    }

    private func loadMore() async {
        guard hasMore, !isPaging else { return }
        isPaging = true
        do {
            let result = try await services.anchor().following(
                uid: uid, page: page + 1)
            let known = Set(profiles.map(\.uid))
            profiles.append(contentsOf: result.items.filter {
                !known.contains($0.uid)
            })
            page += 1
            hasMore = result.hasMore
        } catch { }
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}
