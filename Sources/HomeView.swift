import SwiftUI

// MARK: - Home (batch 5b, trimmed in batch 8)
//
// Recommendation-only feed: batch 8 removed the channels bar and the
// per-channel tab bar per user request — the page always shows the
// default (first) channel's home(pageId:) sections, with no channel
// entry points （小说 / 相声 / 儿童 …) anywhere in the UI. The feed is
// anonymous-friendly; the account button in the toolbar opens the
// login sheet when logged out and the account page when logged in.

struct HomeView: View {
    @Environment(AppServices.self) private var services
    @EnvironmentObject private var accountStore: AccountStore

    @State private var channels: [HomeChannel] = []
    @State private var defaultChannel: HomeChannel?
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

    // MARK: loading

    private func loadAll() async {
        if channels.isEmpty {
            do {
                channels = try await services.experience().channels()
                if defaultChannel == nil {
                    defaultChannel = channels.first
                }
            } catch {
                if content == nil { errorText = describe(error) }
                return
            }
        }
        await loadContent()
    }

    private func loadContent(keepCurrent: Bool = false) async {
        guard let channel = defaultChannel else { return }
        if !keepCurrent { isLoading = content == nil }
        do {
            let loaded = try await services.experience().home(
                pageId: channel.pageId, tabId: nil)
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
