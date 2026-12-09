import SwiftUI

/// App shell: three tabs (首页 / 发现 / 书架) with the mini player in the
/// iOS 26 tabViewBottomAccessory slot above the tab bar. Batch 5b wired
/// the real pages (Home / Discovery / Library + Search and Album pushed
/// inside each tab's stack); services are built once here and shared via
/// the environment, keyed to the account identity by AppServices.
struct RootTabView: View {
    @StateObject private var accountStore: AccountStore
    @State private var settingsStore: PlaybackSettingsStore
    @State private var services: AppServices
    @State private var playerEngine: PlayerEngine
    @State private var selectedTab = 0
    @State private var showPlayer = false

    init() {
        let store = AccountStore()
        _accountStore = StateObject(wrappedValue: store)
        let settings = PlaybackSettingsStore()
        _settingsStore = State(initialValue: settings)
        let appServices = AppServices(accountStore: store)
        _services = State(initialValue: appServices)
        let engine = PlayerEngine(
            clientProvider: { try store.makeClient() },
            settings: settings,
            sink: HistoryProgressSink(services: appServices))
        _playerEngine = State(initialValue: engine)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("首页", systemImage: "house.fill", value: 0) {
                HomeView()
            }
            Tab("发现", systemImage: "compass.drawing", value: 1) {
                DiscoveryView()
            }
            Tab("书架", systemImage: "books.vertical.fill", value: 2) {
                LibraryView()
            }
            Tab(value: 3, role: .search) {
                NavigationStack {
                    SearchView()
                }
            }
        }
        .environment(playerEngine)
        .environment(settingsStore)
        .environment(services)
        .environmentObject(accountStore)
        .tabViewBottomAccessory {
            if playerEngine.hasCurrentTrack {
                MiniPlayerView { showPlayer = true }
            }
        }
        .task {
            playerEngine.skipRecommendationProvider =
                ServicesSkipProvider(services: services)
            try? accountStore.load()
            playerEngine.restoreLastSession()
        }
        .sheet(isPresented: $showPlayer) {
            PlayerView()
                .environment(playerEngine)
                .environment(settingsStore)
                .environment(services)
                .environmentObject(accountStore)
        }
    }
}

#Preview {
    RootTabView()
}
