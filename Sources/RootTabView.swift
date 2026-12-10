import Combine
import SwiftUI

/// App shell: four tabs (首页 / 历史 / 我的 / 搜索) with the mini player
/// in the iOS 26 tabViewBottomAccessory slot above the tab bar. Batch
/// 5b wired the real pages (Home / Library + Search and Album pushed
/// inside each tab's stack); batch 8 dropped the 发现 tab per user
/// request and deleted DiscoveryView.swift outright. Batch 21 split
/// 历史 out of 我的 into its own tab (HistoryView) between 首页 and
/// 我的, per user request. Services are built once here and shared
/// via the environment, keyed to the account identity by
/// AppServices.
struct RootTabView: View {
    @StateObject private var accountStore: AccountStore
    @State private var settingsStore: PlaybackSettingsStore
    @State private var services: AppServices
    @State private var playerEngine: PlayerEngine
    @State private var selectedTab = 0
    @State private var showPlayer = false
    /// Batch 22 (item 5): zoom-transition identity shared by the
    /// mini player's artwork (source) and the full player (see
    /// fullScreenCover below) — the same pair MeloX wires in
    /// ContentView (playerTransitionID / playerTransitionNamespace).
    @Namespace private var playerTransitionNamespace
    private let playerTransitionID = "xmgo-player"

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
            Tab("历史", systemImage: "clock.arrow.circlepath", value: 1) {
                HistoryView()
            }
            Tab(value: 2) {
                LibraryView()
            } label: {
                Label {
                    Text("我的")
                } icon: {
                    AccountTabIconView()
                }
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
                MiniPlayerView(
                    onOpen: { showPlayer = true },
                    artworkTransitionID: playerTransitionID,
                    artworkTransitionNamespace: playerTransitionNamespace
                )
            }
        }
        // xmgo://player deep link presents the player, like a
        // MiniPlayer tap. (Added in batch 10 for the Live Activity;
        // the activity is gone since batch 12, the link stays.)
        // Batch 11: presentation is a full-screen cover (was a sheet)
        // so the ambient background reaches every screen edge, MeloX
        // style. Batch 22 (item 5): dismissal is the system zoom
        // transition, not a manual drag — the cover's content gets
        // .navigationTransition(.zoom) against the mini player's
        // artwork source, so a downward drag shrinks the page into
        // a rounded card over the home page (and tapping the player's
        // grabber dismisses the same way, like MeloX's
        // dismissalHandle); .presentationBackground(.clear) lets the
        // home page show through around the shrinking card instead
        // of an opaque backdrop. Both open paths (MiniPlayer tap
        // above, this deep link) funnel through showPlayer and
        // therefore share the full-screen cover.
        .onReceive(NotificationCenter.default.publisher(for: .xmgoOpenPlayer)) { _ in
            if playerEngine.hasCurrentTrack { showPlayer = true }
        }
        .task {
            playerEngine.skipRecommendationProvider =
                ServicesSkipProvider(services: services)
            try? accountStore.load()
            playerEngine.restoreLastSession()
        }
        .fullScreenCover(isPresented: $showPlayer) {
            PlayerView(
                artworkTransitionID: playerTransitionID,
                artworkTransitionNamespace: playerTransitionNamespace
            )
                .environment(playerEngine)
                .environment(settingsStore)
                .environment(services)
                .environmentObject(accountStore)
                .presentationBackground(.clear)
                .navigationTransition(.zoom(
                    sourceID: playerTransitionID,
                    in: playerTransitionNamespace))
        }
    }
}

/// Batch 23 (item 3): the 我的 tab icon is the account avatar —
/// a full-colour circular photo, like WeChat's 设置 tab. The label
/// text stays "我的"; the system still draws the selected pill
/// behind the icon and tints the text blue, but the avatar itself
/// must never be tinted, in either state.
///
/// How full colour survives the tab bar: tab bar icons are template
/// images by default, so a plain photo would be flattened to the
/// accent tint. The avatar Image carries `.renderingMode(.original)`
/// (the documented opt-out: template rendering is what the tab bar
/// applies, `.original` draws the photo with its own colours), and
/// the system TabView / tabViewBottomAccessory (MiniPlayer) are
/// untouched — no custom bottom bar was needed.
///
/// States: logged out (or no avatar URL) → the generic person icon,
/// which stays template-rendered like the other tabs; loading →
/// same person icon, never a blank tab; load failure → same
/// fallback; login/logout or avatar-URL change restarts the load
/// via `.task(id:)` and the tab icon follows. The photo is clipped
/// to a 28pt circle (WeChat's scale), never square or elliptical.
private struct AccountTabIconView: View {
    @EnvironmentObject private var accountStore: AccountStore
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 28, height: 28)
                    .clipShape(Circle())
                    .renderingMode(.original)
            } else {
                Image(systemName: "person.crop.circle.fill")
            }
        }
        .task(id: accountStore.profile?.avatarCandidates) {
            image = nil
            guard let urls = accountStore.profile?.avatarCandidates,
                  !urls.isEmpty else { return }
            for url in urls {
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      let loaded = UIImage(data: data) else { continue }
                image = loaded
                return
            }
        }
    }
}

#Preview {
    RootTabView()
}
