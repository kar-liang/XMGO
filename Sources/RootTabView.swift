import SwiftUI

/// App shell: three tabs (首页 / 发现 / 书架) with a floating mini player
/// pinned above the tab bar. Placeholder content for now; the tab bar itself
/// is the native iOS 26 Liquid Glass bar.
struct RootTabView: View {
    @State private var selectedTab = 0
    @StateObject private var accountStore = AccountStore()
    @State private var showLogin = false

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
        .safeAreaInset(edge: .bottom) {
            MiniPlayerPlaceholderView()
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
        }
        .task {
            try? accountStore.load()
        }
        .sheet(isPresented: $showLogin) {
            LoginView(store: accountStore)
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

/// Floating glass mini player placeholder; becomes the real player bar once
/// PlayerEngine lands.
struct MiniPlayerPlaceholderView: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("未在播放")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text("登录后从书架或首页选一集开始听")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "play.fill")
                .font(.title3)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: Capsule())
    }
}

#Preview {
    RootTabView()
}
