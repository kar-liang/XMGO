import SwiftUI
import UIKit

// MARK: - Account (batch 5b, MeloX-style cards in batch 13)
//
// Batch 13 restyles the page after MeloX's account page: a light
// grouped background with big white rounded cards — a profile card
// (round avatar / nickname / UID), a settings card group with a
// group title, and a standalone red logout card. The data is
// unchanged: the profile (nickname + avatar) comes from
// XmlyClient.userProfile — the batch-3 port of upstream
// XmlyProfile.load, which AccountStore.refreshProfile already calls
// with the stored credentials' uid — and membership stays whatever
// that port's conservative probe found: nil honestly renders as
// "会员状态待确认" instead of a guess (upstream has no VIP-status
// endpoint). Nothing about the settings bindings changed; the form
// itself is still PlaybackSettingsFormView below.
//
// Batch 14: the avatar now renders through AvatarImageView, which
// walks the profile's candidate URLs (the client upgrades them to
// https and keeps all three sizes) instead of a single AsyncImage.

struct AccountView: View {
    @Environment(AppServices.self) private var services
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss

    @State private var loggingOut = false
    @State private var showLogin = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    profileCard
                    if accountStore.isLoggedIn {
                        settingsGroup
                        logoutCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 18)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showLogin) {
                LoginView(store: accountStore)
            }
            .task {
                await accountStore.refreshProfile()
            }
        }
    }

    // MARK: Profile card

    private var profileCard: some View {
        HStack(spacing: 14) {
            avatarView
            VStack(alignment: .leading, spacing: 4) {
                Text(accountStore.profile?.nickname
                     ?? (accountStore.isLoggedIn ? "喜马拉雅账号" : "未登录"))
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                if let uid = accountStore.credentials?.uid {
                    Text("UID \(uid)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if accountStore.isLoggedIn {
                    Text(membershipText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(membershipColor)
                }
                if accountStore.expired {
                    Label("登录已过期，请重新登录", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if !accountStore.isLoggedIn {
                    Button("去登录") { showLogin = true }
                        .font(.subheadline.weight(.semibold))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in:
                        RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// Round 64pt avatar from the profile the batch-3 port fetched.
    /// Batch 14: walks the profile's candidate list (middle → small
    /// → large) until one loads — batch 13 fed AsyncImage only the
    /// first candidate, and a single failed load (the CDN's http
    /// URLs, now upgraded to https in the client) left the placeholder
    /// up forever. All candidates failing (or no profile yet) still
    /// lands on the system person placeholder.
    private var avatarView: some View {
        AvatarImageView(urls: accountStore.profile?.avatarCandidates ?? [])
            .frame(width: 64, height: 64)
            .clipShape(Circle())
    }

    // MARK: Settings group

    private var settingsGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("设置")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)

            VStack(spacing: 0) {
                Button {
                    Task { await accountStore.refreshProfile() }
                } label: {
                    settingsRow(icon: "arrow.clockwise", title: "刷新资料",
                                showsChevron: false)
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 56)

                NavigationLink {
                    PlaybackSettingsFormView()
                } label: {
                    settingsRow(icon: "slider.horizontal.3", title: "播放设置",
                                showsChevron: true)
                }
                .buttonStyle(.plain)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in:
                            RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func settingsRow(icon: String, title: String,
                             showsChevron: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(.red)
                .frame(width: 28)
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    // MARK: Logout card

    private var logoutCard: some View {
        Button(role: .destructive) {
            loggingOut = true
            Task {
                await accountStore.logout()
                services.invalidateLibrary()
                loggingOut = false
                dismiss()
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.body.weight(.medium))
                Text("退出登录")
                    .font(.body.weight(.medium))
                if loggingOut { ProgressView() }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.red)
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in:
                            RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loggingOut)
    }

    private var membershipText: String {
        switch accountStore.profile?.isVip {
        case .some(true): return "喜马拉雅会员"
        case .some(false): return "非会员账号"
        case .none: return "会员状态待确认"
        }
    }

    private var membershipColor: Color {
        switch accountStore.profile?.isVip {
        case .some(true): return .orange
        case .some(false): return .secondary
        case .none: return .secondary
        }
    }
}

// MARK: - Avatar with candidate fallback (batch 14)

/// Tries each candidate URL in order and shows the first image that
/// decodes; the placeholder stands in while loading and after every
/// candidate has failed. A manual sequential load (instead of nested
/// AsyncImage phases) keeps the fallback chain trivially ordered.
/// Shared (not private) since batch 15: the home toolbar's account
/// entry renders the same candidate chain at 32pt.
struct AvatarImageView: View {
    let urls: [URL]

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(uiColor: .systemGray5)
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: urls) {
            image = nil
            for url in urls {
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      let loaded = UIImage(data: data) else { continue }
                image = loaded
                return
            }
        }
    }
}

// MARK: - Playback settings form

struct PlaybackSettingsFormView: View {
    @Environment(PlaybackSettingsStore.self) private var settingsStore

    private let speedChoices: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    var body: some View {
        Form {
            Section("默认倍速") {
                Picker("倍速", selection: speedBinding) {
                    ForEach(speedChoices, id: \.self) { speed in
                        Text(label(for: speed)).tag(speed)
                    }
                }
                .pickerStyle(.segmented)
                // Batch 18: speed is per-album; this row is only the
                // default for albums without their own stored speed.
                Text("只对没有单独设过倍速的专辑生效；在播放页里改的倍速只记给当时在听的那本专辑。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("跳过片头片尾（全局）") {
                Stepper("片头 \(settingsStore.global.skipIntroSeconds) 秒",
                        value: introBinding, in: 0...600, step: 5)
                Stepper("片尾 \(settingsStore.global.skipOutroSeconds) 秒",
                        value: outroBinding, in: 0...600, step: 5)
                Text("专辑页的服务器推荐值与专辑级覆盖优先于这里的全局值。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // Batch 11: the seek-step section and the 播放方式 section
            // (loop mode / auto-next) were removed with those features;
            // playback is fixed sequential now.
        }
        .navigationTitle("播放设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func label(for speed: Double) -> String {
        speed == speed.rounded() ? "\(Int(speed))×" : String(format: "%g×", speed)
    }

    private var speedBinding: Binding<Double> {
        Binding(get: { settingsStore.global.speed },
                set: { value in settingsStore.updateGlobal { $0.speed = value } })
    }

    private var introBinding: Binding<Int> {
        Binding(get: { settingsStore.global.skipIntroSeconds },
                set: { value in settingsStore.updateGlobal { $0.skipIntroSeconds = value } })
    }

    private var outroBinding: Binding<Int> {
        Binding(get: { settingsStore.global.skipOutroSeconds },
                set: { value in settingsStore.updateGlobal { $0.skipOutroSeconds = value } })
    }

}
