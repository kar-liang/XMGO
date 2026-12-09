import SwiftUI

// MARK: - Search (batch 5b)
//
// Global search over XmlyClient.search (album / track / user kinds) with
// a local recent-search history. Reached from the Home toolbar and the
// Discovery tab toolbar; AlbumSearchView is the in-album variant backed
// by XmlyClient.searchAlbum.

enum SearchHistory {
    private static let key = "xmgo.search.history.v1"

    static func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func add(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var items = load().filter { $0 != trimmed }
        items.insert(trimmed, at: 0)
        UserDefaults.standard.set(Array(items.prefix(12)), forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

struct SearchView: View {
    @Environment(AppServices.self) private var services
    @Environment(PlayerEngine.self) private var engine

    @State private var query = ""
    @State private var kind = "album"
    @State private var result: SearchPage?
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var history: [String] = SearchHistory.load()
    @State private var page = 1
    @State private var isPaging = false

    private var hasMore: Bool {
        guard let result else { return false }
        let shown = kind == "album" ? result.albums.count
            : kind == "user" ? result.anchors.count : result.tracks.count
        return shown < (result.totals[kind] ?? result.total)
    }

    var body: some View {
        Group {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, result == nil {
                historyView
            } else if isLoading, result == nil {
                ProgressView("搜索中…")
            } else if let errorText, result == nil {
                ErrorRetryView(message: errorText) {
                    Task { await runSearch(reset: true) }
                }
            } else if let result {
                resultsList(result)
            } else {
                ContentUnavailableView.search
            }
        }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "专辑 / 声音 / 主播")
        .onSubmit(of: .search) {
            Task { await runSearch(reset: true) }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("类型", selection: $kind) {
                    Text("专辑").tag("album")
                    Text("声音").tag("track")
                    Text("主播").tag("user")
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
                .onChange(of: kind) {
                    if result != nil {
                        Task { await runSearch(reset: true) }
                    }
                }
            }
        }
    }

    private var historyView: some View {
        List {
            if history.isEmpty {
                ContentUnavailableView(
                    "搜索喜马拉雅",
                    systemImage: "magnifyingglass",
                    description: Text("输入关键词，搜专辑、声音或主播。"))
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(history, id: \.self) { term in
                        Button {
                            query = term
                            Task { await runSearch(reset: true) }
                        } label: {
                            Label(term, systemImage: "clock.arrow.circlepath")
                        }
                    }
                } header: {
                    HStack {
                        Text("最近搜索")
                        Spacer()
                        Button("清除") {
                            SearchHistory.clear()
                            history = []
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private func resultsList(_ result: SearchPage) -> some View {
        List {
            if kind == "album" {
                ForEach(result.albums, id: \.id) { album in
                    NavigationLink {
                        AlbumView(albumId: album.id, seed: album)
                    } label: {
                        AlbumRowView(album: album)
                    }
                    .onAppear {
                        if album.id == result.albums.last?.id {
                            Task { await loadMore() }
                        }
                    }
                }
            } else if kind == "track" {
                ForEach(Array(result.tracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        engine.play(tracks: result.tracks, startIndex: index)
                    } label: {
                        TrackRowView(track: track,
                                     isCurrent: engine.currentTrack?.id == track.id)
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if track.id == result.tracks.last?.id {
                            Task { await loadMore() }
                        }
                    }
                }
            } else {
                ForEach(result.anchors, id: \.uid) { anchor in
                    // Phase 2: anchor rows now push the anchor page.
                    NavigationLink {
                        AnchorView(uid: anchor.uid)
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(url: anchor.avatarUrl, size: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(anchor.nickname)
                                    .font(.subheadline.weight(.medium))
                                if !anchor.description.isEmpty {
                                    Text(anchor.description)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .onAppear {
                        if anchor.uid == result.anchors.last?.uid {
                            Task { await loadMore() }
                        }
                    }
                }
            }
            if isPaging || !hasMore {
                PagingFooterView(isLoading: isPaging, hasMore: hasMore)
            }
        }
        .listStyle(.plain)
    }

    private func runSearch(reset: Bool) async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        if reset {
            SearchHistory.add(term)
            history = SearchHistory.load()
            page = 1
            isLoading = true
        }
        do {
            let loaded = try await services.makeClient().search(
                query: term, kind: kind, page: reset ? 1 : page)
            result = loaded
            errorText = nil
        } catch {
            if result == nil { errorText = describe(error) }
        }
        isLoading = false
    }

    private func loadMore() async {
        guard hasMore, !isPaging, let current = result else { return }
        isPaging = true
        page += 1
        do {
            let next = try await services.makeClient().search(
                query: query, kind: kind, page: page)
            var merged = current
            let knownAlbums = Set(merged.albums.map(\.id))
            merged.albums.append(contentsOf: next.albums.filter { !knownAlbums.contains($0.id) })
            let knownTracks = Set(merged.tracks.map(\.id))
            merged.tracks.append(contentsOf: next.tracks.filter { !knownTracks.contains($0.id) })
            let knownAnchors = Set(merged.anchors.map(\.uid))
            merged.anchors.append(contentsOf: next.anchors.filter { !knownAnchors.contains($0.uid) })
            merged.totals = next.totals
            merged.page = next.page
            result = merged
        } catch {
            page -= 1
        }
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

// MARK: - In-album search

struct AlbumSearchView: View {
    @Environment(AppServices.self) private var services
    @Environment(PlayerEngine.self) private var engine
    let album: Album

    @State private var query = ""
    @State private var tracks: [Track] = []
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var searched = false

    var body: some View {
        Group {
            if isLoading {
                ProgressView("搜索中…")
            } else if let errorText, tracks.isEmpty {
                ErrorRetryView(message: errorText) {
                    Task { await runSearch() }
                }
            } else if searched, tracks.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        Button {
                            engine.play(tracks: tracks, startIndex: index,
                                        sourceAlbumId: album.id)
                        } label: {
                            TrackRowView(track: track,
                                         isCurrent: engine.currentTrack?.id == track.id)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("专辑内搜索")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "在《\(album.title)》里搜")
        .onSubmit(of: .search) {
            Task { await runSearch() }
        }
    }

    private func runSearch() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        isLoading = true
        do {
            let page = try await services.makeClient().searchAlbum(
                albumId: album.id, query: term)
            tracks = page.tracks
            searched = true
            errorText = nil
        } catch {
            errorText = describe(error)
        }
        isLoading = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}
