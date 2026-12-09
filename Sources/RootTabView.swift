import SwiftUI

/// App shell: three tabs (首页 / 发现 / 书架) with the floating glass
/// mini player pinned above the tab bar. Since batch 4 the mini player
/// is real (PlayerEngine via environment); the tab pages themselves are
/// still placeholders pending the UI wiring batch.
struct RootTabView: View {
    @StateObject private var accountStore: AccountStore
    @State private var settingsStore: PlaybackSettingsStore
    @State private var playerEngine: PlayerEngine
    @State private var selectedTab = 0
    @State private var showLogin = false
    @State private var showPlayer = false

    init() {
        let store = AccountStore()
        _accountStore = StateObject(wrappedValue: store)
        let settings = PlaybackSettingsStore()
        _settingsStore = State(initialValue: settings)
        _playerEngine = State(initialValue: PlayerEngine(
            clientProvider: { try store.makeClient() },
            settings: settings))
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("首页", systemImage: "house.fill", value: 0) {
                HomePlaceholderView(accountStore: accountStore) {
                    showLogin = true
                }
            }
            Tab("发现", systemImage: "compass.drawing", value: 1) {
                DiscoveryPlaceholderView()
            }
            Tab("书架", systemImage: "books.vertical.fill", value: 2) {
                LibraryPlaceholderView()
            }
        }
        .environment(playerEngine)
        .environment(settingsStore)
        .safeAreaInset(edge: .bottom) {
            if playerEngine.hasCurrentTrack {
                MiniPlayerView { showPlayer = true }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
            }
        }
        .task {
            try? accountStore.load()
            playerEngine.restoreLastSession()
        }
        .sheet(isPresented: $showLogin) {
            LoginView(store: accountStore)
        }
        .sheet(isPresented: $showPlayer) {
            PlayerView()
                .environment(playerEngine)
                .environment(settingsStore)
        }
    }
}

private struct PlaceholderScaffold: View {
    let title: String
    let systemImage: String
    let note: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(note)
            }
            .navigationTitle(title)
        }
    }
}

struct HomePlaceholderView: View {
    @ObservedObject var accountStore: AccountStore
    var onAccountTap: () -> Void

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("首页", systemImage: "house.fill")
            } description: {
                Text("推荐流 / 榜单 / 分类入口将在模型层与网络核心就绪后接入。")
            }
            .navigationTitle("首页")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onAccountTap) {
                        Label(
                            accountStore.isLoggedIn
                                ? (accountStore.profile?.nickname ?? "已登录")
                                : "登录",
                            systemImage: accountStore.isLoggedIn
                                ? "person.crop.circle.fill" : "person.crop.circle"
                        )
                    }
                }
            }
        }
    }
}

struct DiscoveryPlaceholderView: View {
    var body: some View {
        PlaceholderScaffold(
            title: "发现",
            systemImage: "compass.drawing",
            note: "分类频道与分类专辑列表将在发现服务就绪后接入。"
        )
    }
}

struct LibraryPlaceholderView: View {
    var body: some View {
        PlaceholderScaffold(
            title: "书架",
            systemImage: "books.vertical.fill",
            note: "收藏 / 订阅更新 / 收听历史将在书架服务就绪后接入。"
        )
    }
}

#Preview {
    RootTabView()
}
