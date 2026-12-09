import SwiftUI

// MARK: - Home (batch 5b)
//
// Channels bar (glass capsules) → home(pageId:tabId:) sections. The feed
// is anonymous-friendly; the account button in the toolbar opens the
// login sheet when logged out and the account page when logged in.

struct HomeView: View {
    @Environment(AppServices.self) private var services
    @EnvironmentObject private var accountStore: AccountStore

    @State private var channels: [HomeChannel] = []
    @State private var selectedChannel: HomeChannel?
    @State private var selectedTabId: Int?
    @State private var content: HomeContent?
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var showLogin = false
    @State private var showAccount = false

    var body: some View {
        NavigationStack {
            Group {
                if let content {
                    List {
                        if channels.count > 1 {
                            channelBar
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                        if let tabs = content.tabs.nilIfEmpty {
                            tabBar(tabs)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                        ForEach(Array(content.sections.enumerated()), id: \.offset) { _, section in
                            Section {
                                ForEach(section.albums, id: \.id) { album in
                                    NavigationLink {
                                        AlbumView(albumId: album.id, seed: album)
                                    } label: {
                                        AlbumRowView(album: album,
                                                       stats: section.stats[album.id])
                                    }
                                }
                            } header: {
                                HStack(spacing: 6) {
                                    Text(section.title)
                                    if section.isRanking {
                                        Text("榜单")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.orange, in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { await loadContent(keepCurrent: true) }
                } else if isLoading {
                    ProgressView("加载中…")
                } else if let errorText {
                    ErrorRetryView(message: errorText) {
                        Task { await loadAll() }
                    }
                } else {
                    ProgressView("加载中…")
                }
            }
            .navigationTitle("首页")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if accountStore.isLoggedIn {
                            showAccount = true
                        } else {
                            showLogin = true
                        }
                    } label: {
                        Label(
                            accountStore.isLoggedIn
                                ? (accountStore.profile?.nickname ?? "已登录")
                                : "登录",
                            systemImage: accountStore.isLoggedIn
                                ? "person.crop.circle.fill" : "person.crop.circle")
                    }
                }
            }
            .sheet(isPresented: $showLogin) {
                LoginView(store: accountStore)
            }
            .sheet(isPresented: $showAccount) {
                AccountView()
            }
            .task { await loadAll() }
            .onChange(of: accountStore.isLoggedIn) {
                Task { await loadContent(keepCurrent: true) }
            }
        }
    }

    // MARK: bars

    private var channelBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(channels, id: \.pageId) { channel in
                    Button(channel.title) {
                        guard selectedChannel?.pageId != channel.pageId else { return }
                        selectedChannel = channel
                        selectedTabId = nil
                        Task { await loadContent() }
                    }
                    .buttonStyle(.glass)
                    .tint(selectedChannel?.pageId == channel.pageId ? .accentColor : .secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func tabBar(_ tabs: [HomeTab]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tabs, id: \.tabId) { tab in
                    Button(tab.title) {
                        guard selectedTabId != tab.tabId else { return }
                        selectedTabId = tab.tabId
                        Task { await loadContent() }
                    }
                    .buttonStyle(.glass)
                    .tint(selectedTabId == tab.tabId ? .accentColor : .secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    // MARK: loading

    private func loadAll() async {
        if channels.isEmpty {
            do {
                channels = try await services.experience().channels()
                if selectedChannel == nil {
                    selectedChannel = channels.first
                }
            } catch {
                if content == nil { errorText = describe(error) }
                return
            }
        }
        await loadContent()
    }

    private func loadContent(keepCurrent: Bool = false) async {
        guard let channel = selectedChannel else { return }
        if !keepCurrent { isLoading = content == nil }
        do {
            let loaded = try await services.experience().home(
                pageId: channel.pageId, tabId: selectedTabId)
            content = loaded
            errorText = nil
        } catch {
            if content == nil { errorText = describe(error) }
        }
        isLoading = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

private extension Array {
    var nilIfEmpty: [Element]? { isEmpty ? nil : self }
}
