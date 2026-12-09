import SwiftUI

// MARK: - Discovery (batch 5b)
//
// Top: all-site hot ranking (XmlyRanking.hot) as a horizontal scroller.
// Main line: PC channel flow — categoryGroups → group channels →
// ChannelAlbumsView (categoryInfo dimension filters + categoryAlbums
// paging). Fallback: XmlyBrowse categories → paged album list.

struct DiscoveryView: View {
    @Environment(AppServices.self) private var services

    @State private var hot: HomeSection?
    @State private var groups: [CategoryGroup] = []
    @State private var categories: [BrowseCategory] = []
    @State private var isLoading = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Group {
                if !groups.isEmpty || hot != nil {
                    List {
                        if let hot, !hot.albums.isEmpty {
                            Section("全站热播") {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(alignment: .top, spacing: 12) {
                                        ForEach(Array(hot.albums.enumerated()), id: \.element.id) { index, album in
                                            NavigationLink {
                                                AlbumView(albumId: album.id, seed: album)
                                            } label: {
                                                AlbumCardView(album: album, rank: index + 1)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            }
                        }
                        ForEach(groups, id: \.id) { group in
                            Section(group.title) {
                                ForEach(group.channels, id: \.channelId) { channel in
                                    NavigationLink {
                                        ChannelAlbumsView(group: group, channel: channel)
                                    } label: {
                                        Label(channel.title, systemImage: "waveform")
                                    }
                                }
                            }
                        }
                        if !categories.isEmpty {
                            Section("全部分类") {
                                ForEach(categories, id: \.id) { category in
                                    NavigationLink {
                                        BrowseAlbumsView(category: category)
                                    } label: {
                                        Label(category.title, systemImage: "square.grid.2x2")
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { await load(keepCurrent: true) }
                } else if isLoading {
                    ProgressView("加载中…")
                } else if let errorText {
                    ErrorRetryView(message: errorText) {
                        Task { await load() }
                    }
                } else {
                    ProgressView("加载中…")
                }
            }
            .navigationTitle("发现")
            .task { await load() }
        }
    }

    private func load(keepCurrent: Bool = false) async {
        if !keepCurrent { isLoading = groups.isEmpty }
        do {
            hot = try? await services.ranking().hot()
            groups = try await services.discovery().categoryGroups()
            categories = (try? await services.browse().categories()) ?? []
            errorText = nil
        } catch {
            if groups.isEmpty { errorText = describe(error) }
        }
        isLoading = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

// MARK: - Channel albums (dimension filters + paging)

struct ChannelAlbumsView: View {
    @Environment(AppServices.self) private var services
    let group: CategoryGroup
    let channel: CategoryChannel

    @State private var info: CategoryChannelInfo?
    @State private var selections: [Int: Int] = [:]
    @State private var albums: [Album] = []
    @State private var page = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?

    var body: some View {
        Group {
            if albums.isEmpty, isLoading {
                ProgressView("加载中…")
            } else if albums.isEmpty, let errorText {
                ErrorRetryView(message: errorText) {
                    Task { await reload() }
                }
            } else {
                List {
                    if let info {
                        filterBar(info)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(albums, id: \.id) { album in
                        NavigationLink {
                            AlbumView(albumId: album.id, seed: album)
                        } label: {
                            AlbumRowView(album: album)
                        }
                        .onAppear {
                            if album.id == albums.last?.id {
                                Task { await loadMore() }
                            }
                        }
                    }
                    if isPaging || !hasMore {
                        PagingFooterView(isLoading: isPaging, hasMore: hasMore)
                    }
                }
                .listStyle(.plain)
                .refreshable { await reload() }
            }
        }
        .navigationTitle(channel.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadInfo()
            await reload()
        }
    }

    private func filterBar(_ info: CategoryChannelInfo) -> some View {
        let dimensions = info.reachableDimensions(selections)
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(dimensions, id: \.id) { dimension in
                HStack(spacing: 8) {
                    Text(dimension.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(dimension.values, id: \.id) { value in
                                Button(value.title) {
                                    if let updated = try? info.selectValue(
                                        selections, dimensionId: dimension.id,
                                        valueId: value.id) {
                                        selections = updated
                                    }
                                    Task { await reload() }
                                }
                                .buttonStyle(.glass)
                                .tint(selections[dimension.id] == value.id
                                      ? .accentColor : .secondary)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func loadInfo() async {
        info = try? await services.discovery().categoryInfo(
            channelRelationMetadataId: channel.relationMetadataValueId)
    }

    private func reload() async {
        isLoading = albums.isEmpty
        page = 0
        hasMore = true
        do {
            let result = try await services.discovery().categoryAlbums(
                groupId: group.id,
                metadataValueId: channel.relationMetadataValueId,
                page: 1, metadata: selections)
            albums = result.items
            page = result.page
            hasMore = result.hasMore
            errorText = nil
        } catch {
            if albums.isEmpty { errorText = describe(error) }
        }
        isLoading = false
    }

    private func loadMore() async {
        guard hasMore, !isPaging else { return }
        isPaging = true
        do {
            let result = try await services.discovery().categoryAlbums(
                groupId: group.id,
                metadataValueId: channel.relationMetadataValueId,
                page: page + 1, metadata: selections)
            let known = Set(albums.map(\.id))
            albums.append(contentsOf: result.items.filter { !known.contains($0.id) })
            page = result.page
            hasMore = result.hasMore
        } catch {
            // Keep the current page; the footer stays retryable by scroll.
        }
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

// MARK: - Browse fallback albums

struct BrowseAlbumsView: View {
    @Environment(AppServices.self) private var services
    let category: BrowseCategory

    @State private var albums: [Album] = []
    @State private var stats: [String: HomeAlbumStats] = [:]
    @State private var page = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?

    var body: some View {
        Group {
            if albums.isEmpty, isLoading {
                ProgressView("加载中…")
            } else if albums.isEmpty, let errorText {
                ErrorRetryView(message: errorText) {
                    Task { await reload() }
                }
            } else {
                List {
                    ForEach(albums, id: \.id) { album in
                        NavigationLink {
                            AlbumView(albumId: album.id, seed: album)
                        } label: {
                            AlbumRowView(album: album, stats: stats[album.id])
                        }
                        .onAppear {
                            if album.id == albums.last?.id {
                                Task { await loadMore() }
                            }
                        }
                    }
                    if isPaging || !hasMore {
                        PagingFooterView(isLoading: isPaging, hasMore: hasMore)
                    }
                }
                .listStyle(.plain)
                .refreshable { await reload() }
            }
        }
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    private func reload() async {
        isLoading = albums.isEmpty
        do {
            let result = try await services.browse().albums(
                categoryId: category.id, page: 1)
            albums = result.section.albums
            stats = result.section.stats
            page = result.page
            hasMore = result.hasMore
            errorText = nil
        } catch {
            if albums.isEmpty { errorText = describe(error) }
        }
        isLoading = false
    }

    private func loadMore() async {
        guard hasMore, !isPaging else { return }
        isPaging = true
        do {
            let result = try await services.browse().albums(
                categoryId: category.id, page: page + 1)
            let known = Set(albums.map(\.id))
            albums.append(contentsOf: result.section.albums.filter { !known.contains($0.id) })
            stats.merge(result.section.stats) { _, new in new }
            page = result.page
            hasMore = result.hasMore
        } catch { }
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}
