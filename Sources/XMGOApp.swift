import SwiftUI

extension Notification.Name {
    /// Posted when a `xmgo://player` deep link arrives (batch 10: the
    /// Live Activity / Dynamic Island tap target). RootTabView observes
    /// it and presents the full player sheet — the same `showPlayer`
    /// state the MiniPlayer tap drives.
    static let xmgoOpenPlayer = Notification.Name("xmgo.openPlayer")
}

@main
struct XMGOApp: App {
    var body: some Scene {
        WindowGroup {
            RootTabView()
                .onOpenURL { url in
                    guard url.scheme == "xmgo", url.host == "player" else { return }
                    NotificationCenter.default.post(name: .xmgoOpenPlayer, object: nil)
                }
        }
    }
}
