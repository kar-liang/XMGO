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
    /// Batch 27 (item 2): dark surround for the player's zoom-in.
    /// The cover is transparent (.presentationBackground(.clear))
    /// so the home page shows through around the shrinking card
    /// on dismiss — but on open the same transparency lets the
    /// white home page flash around the growing card for ~0.3s
    /// (top gap up to ~550px, bottom ~230px at mid-zoom). So the
    /// backdrop is black while the card zooms in and flips back to
    /// clear once it fills the screen; dismissals then still see
    /// the home page through. The pending clear is a cancellable
    /// Task so a quick re-open doesn't clear mid-zoom.
    @State private var playerBackdropDark = false
    @State private var playerBackdropClearTask: Task<Void, Never>?
    /// Batch 24: the 我的 tab icon is a pre-rendered circular
    /// UIImage, or nil for the generic person icon. Never a raw
    /// photo and never a custom view: in 0.5.2 the tab bar measured
    /// the tab from the icon view's intrinsic size, the multi-
    /// hundred-pixel photo stretched the tab to ~302pt wide, and
    /// the selected pill filled the whole frame. A fixed 28pt
    /// (84×84px @3x) image keeps the tab its normal width.
    @State private var tabAvatarImage: UIImage?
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
                if let tabAvatarImage {
                    Label {
                        Text("我的")
                    } icon: {
                        Image(uiImage: tabAvatarImage)
                            .renderingMode(.original)
                    }
                } else {
                    Label("我的", systemImage: "person.crop.circle.fill")
                }
            }
            Tab(value: 3, role: .search) {
                NavigationStack {
                    SearchView()
                }
            }
        }
        // Batch 27 (item 4, corrected): MeloX's MiniPlayer hides on
        // scroll down and returns on scroll up — and the source check
        // showed there is no custom scroll tracking behind it at all.
        // MeloX's ContentView puts a single system modifier on its
        // TabView: .tabBarMinimizeBehavior(.onScrollDown). On scroll
        // down the tab bar shrinks to a compact floating pill (current
        // tab icon only) and the tabViewBottomAccessory (MiniPlayer)
        // slides/fades away with it; on scroll up both come back.
        // The threshold, slide + fade animation and flicker guard are
        // all the system's, so this matches MeloX exactly instead of
        // re-implementing direction tracking by hand. It is on the
        // TabView itself, so it is universal across tabs (home,
        // history, 我的, search) exactly like MeloX's — no per-page
        // wiring, and HomeView's fixedHeader is untouched.
        .tabBarMinimizeBehavior(.onScrollDown)
        .environment(playerEngine)
        .environment(settingsStore)
        .environment(services)
        .environmentObject(accountStore)
        // Batch 24: load the avatar, render it once to a fixed-size
        // circular image, and hand only that image to the tab (see
        // renderTabAvatar below). Login / logout / avatar-URL change
        // restarts the load via the id; any failure or no URL leaves
        // tabAvatarImage nil, so the tab falls back to the generic
        // person icon — never a blank tab, never a raw photo.
        .task(id: accountStore.profile?.avatarCandidates) {
            tabAvatarImage = nil
            guard let urls = accountStore.profile?.avatarCandidates,
                  !urls.isEmpty else { return }
            for url in urls {
                guard let loaded = await DiskImageCache.load(url: url) else { continue }
                tabAvatarImage = renderTabAvatar(from: loaded)
                return
            }
        }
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
        // of an opaque backdrop — but only once the card fills the
        // screen (batch 27 item 2: while it zooms in the backdrop
        // is black, see playerBackdropDark below, so the white home
        // page never flashes around the growing card). Both open
        // paths (MiniPlayer tap above, this deep link) funnel
        // through showPlayer and therefore share the full-screen
        // cover.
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
                .presentationBackground(playerBackdropDark ? Color.black : .clear)
                .navigationTransition(.zoom(
                    sourceID: playerTransitionID,
                    in: playerTransitionNamespace))
        }
        // Batch 27 (item 2): the zoom-in backdrop. On open the
        // backdrop goes black with the presentation so the white
        // home page can't show around the growing card; 600ms
        // later (the zoom itself takes ~0.3s) it flips back to
        // clear, invisible because the card fills the screen by
        // then — and a later dismiss sees the home page through
        // the shrinking card as before. On dismiss the backdrop
        // clears immediately, so a grabber tap within the 600ms
        // window still dismisses over the home page. The one gap:
        // an interactive drag started within 600ms of opening
        // dismisses over black until the drag commits — a half-
        // second window, cosmetic only.
        .onChange(of: showPlayer) { _, presented in
            playerBackdropClearTask?.cancel()
            playerBackdropClearTask = nil
            if presented {
                playerBackdropDark = true
                playerBackdropClearTask = Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    guard !Task.isCancelled else { return }
                    playerBackdropDark = false
                }
            } else {
                playerBackdropDark = false
            }
        }
    }
}

/// Batch 24: render the account avatar into a fixed-size circular
/// UIImage for the 我的 tab icon. The tab bar sizes each tab from
/// the icon image's pixel size, so handing it a raw multi-hundred-
/// pixel photo stretched the tab to ~302pt wide in 0.5.2 (and the
/// selected pill filled the whole frame, hiding the photo). The
/// output is exactly 28pt at the device scale (84×84px @3x on
/// iPhone 16 Pro Max), aspect-fill cropped into a circle, so the
/// tab stays its normal width. No white ring: WeChat's tab avatar
/// is a bare circle, and a ring would read as a border inside the
/// selected pill. Batch 26: the returned image bakes in
/// `.withRenderingMode(.alwaysOriginal)` — the tab bar renders a
/// tab icon's UIImage as a template image (unselected tint black,
/// i.e. a solid black silhouette of the photo) and SwiftUI's
/// `.renderingMode(.original)` on the Image does not survive into
/// UITabBarItem; only the UIImage's own rendering mode is honoured.
private func renderTabAvatar(from source: UIImage) -> UIImage {
    let side: CGFloat = 28
    let size = CGSize(width: side, height: side)
    let format = UIGraphicsImageRendererFormat()
    format.scale = UIScreen.main.scale
    format.opaque = false
    let renderer = UIGraphicsImageRenderer(size: size, format: format)
    return renderer.image { _ in
        let rect = CGRect(origin: .zero, size: size)
        UIBezierPath(ovalIn: rect).addClip()
        // Aspect-fill: cover the square, centre-cropped, so a
        // non-square source is never squashed into an ellipse.
        let src = source.size
        let s = max(size.width / src.width, size.height / src.height)
        let w = src.width * s, h = src.height * s
        source.draw(in: CGRect(
            x: (size.width - w) / 2,
            y: (size.height - h) / 2,
            width: w, height: h))
    }.withRenderingMode(.alwaysOriginal)
}

#Preview {
    RootTabView()
}
