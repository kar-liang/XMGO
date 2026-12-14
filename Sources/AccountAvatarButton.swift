import SwiftUI

// MARK: - Account avatar button (batch 36)
//
// The 44pt round account entry shared by 首页 / 历史 / 我的： the
// user's avatar with the theme ring once the profile is in,
// otherwise the generic person label. Tap opens the account page
// (logged in) or the login sheet; the button owns both sheets so
// every tab root gets identical behaviour from one place.
//
// Batch 23 moved this entry out of the toolbar into a plain
// overlay — iOS 26 wraps every ToolbarItem in a fixed-height
// glass capsule that .buttonStyle(.plain) cannot reach, so no
// toolbar styling can make it a circle. Batch 36 extracts it
// from LibraryView and puts it on all three tab roots at the
// identical top-right slot (trailing 16pt, centred in the 44pt
// bar row under the status bar), replacing Home's old glass
// capsule (now-playing waveform + 28pt avatar). The waveform's
// job — opening the player — is already covered by the mini
// player and the home now-playing row.

struct AccountAvatarButton: View {
    @EnvironmentObject private var accountStore: AccountStore
    @State private var showAccount = false
    @State private var showLogin = false

    var body: some View {
        Button {
            if accountStore.isLoggedIn {
                showAccount = true
            } else {
                showLogin = true
            }
        } label: {
            label
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            accountStore.isLoggedIn
                ? (accountStore.profile?.nickname ?? "账号")
                : "登录")
        .sheet(isPresented: $showLogin) {
            LoginView(store: accountStore)
        }
        .sheet(isPresented: $showAccount) {
            AccountView()
        }
        // The avatar only renders once the profile is in; nudge
        // the fetch here so every tab root gets the photo without
        // the user having to open 我的 first (no-op when loaded,
        // swallows failures, never touches anything else).
        .task {
            if accountStore.isLoggedIn, accountStore.profile == nil {
                await accountStore.refreshProfile()
            }
        }
    }

    /// The user's own round avatar at 44pt once the profile has
    /// been fetched and carries avatar candidates; before that —
    /// logged out, or logged in with no profile / no avatar on
    /// the account — the generic person-symbol label, held to
    /// the same 44pt height so the slot never shifts between
    /// states or pages. .contentShape(Circle()) rides on the
    /// avatar itself so its tap target is circular; the text
    /// label keeps its natural rectangular hit area.
    @ViewBuilder
    private var label: some View {
        if accountStore.isLoggedIn,
           let candidates = accountStore.profile?.avatarCandidates,
           !candidates.isEmpty {
            AvatarImageView(urls: candidates)
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.accentColor, lineWidth: 1))
                .contentShape(Circle())
        } else {
            Label(
                accountStore.isLoggedIn
                    ? (accountStore.profile?.nickname ?? "已登录")
                    : "登录",
                systemImage: accountStore.isLoggedIn
                    ? "person.crop.circle.fill" : "person.crop.circle")
                .frame(height: 44)
        }
    }
}
