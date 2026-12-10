import SwiftUI

extension Notification.Name {
    /// Posted when a `xmgo://player` deep link arrives. RootTabView
    /// observes it and presents the full-screen player — the same
    /// `showPlayer` state the MiniPlayer tap drives. (Batch 10 added
    /// this as the Live Activity tap target; batch 12 removed the
    /// Live Activity, but the deep link itself is kept, harmless and
    /// available for future use.)
    static let xmgoOpenPlayer = Notification.Name("xmgo.openPlayer")
}

/// Cold-start splash (batch 11): the Ximalaya cat artwork on the
/// brand orange, shown over the (already loading) tab UI for one
/// second, then faded out. The image asset is pre-cropped to the
/// device aspect, so scaledToFill shows it undistorted.
private struct SplashView: View {
    var body: some View {
        ZStack {
            Color("SplashOrange")
                .ignoresSafeArea()
            Image("SplashCat")
                .resizable()
                .scaledToFill()
                .ignoresSafeArea()
        }
        // Purely visual: touches pass straight through to the UI
        // underneath, and the deep-link handler is not gated on the
        // splash in any way.
        .allowsHitTesting(false)
    }
}

@main
struct XMGOApp: App {
    /// App-level state: initialised once per process, so the splash
    /// appears on cold start only — returning from the background
    /// never re-triggers it (no scenePhase involvement).
    @State private var showSplash = true

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootTabView()
                if showSplash {
                    SplashView()
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .onOpenURL { url in
                guard url.scheme == "xmgo", url.host == "player" else { return }
                NotificationCenter.default.post(name: .xmgoOpenPlayer, object: nil)
            }
            .task {
                try? await Task.sleep(for: .seconds(1.0))
                // Batch 22: MeloX has no splash fade; normalised
                // into its interface family (.smooth 0.34, the
                // MotionSpec core show/hide duration).
                withAnimation(.smooth(duration: 0.34)) {
                    showSplash = false
                }
            }
            // Batch 26: belt-and-braces for the brand accent. The
            // build setting ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME
            // (project.yml) is the canonical declaration, but 0.5.4
            // shipped with the accent still system blue, so the root
            // view also forces the tint explicitly. Every
            // .accentColor / default-tint use site then resolves to
            // the splash orange #E9552D without touching any of them.
            .tint(Color("AccentColor"))
        }
    }
}
