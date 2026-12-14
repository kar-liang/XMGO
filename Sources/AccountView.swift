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
    @Environment(ThemeStore.self) private var themeStore
    @Environment(UpdateStore.self) private var updateStore
    @Environment(\.dismiss) private var dismiss

    @State private var loggingOut = false
    @State private var showLogin = false
    @State private var showAccountSwitch = false
    @State private var showProbe = false
    @State private var imageCacheSize: Int64?
    @State private var dataCacheSize: Int64?
    @State private var confirmClearImages = false
    @State private var confirmClearData = false
    @State private var confirmLogout = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    profileCard
                    if accountStore.isLoggedIn {
                        accountGroup
                        settingsGroup
                        storageGroup
                        aboutGroup
                        logoutCard
                    } else {
                        storageGroup
                        aboutGroup
                        probeGroup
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
            .sheet(isPresented: $showAccountSwitch) {
                AccountSwitchSheet()
            }
            .sheet(isPresented: $showProbe) {
                ManuscriptProbeView()
            }
            .task {
                await accountStore.refreshProfile()
                refreshCacheSizes()
            }
        }
        // Batch 32: the account page is a sheet — the root view's
        // .preferredColorScheme does not re-apply to an already
        // presented sheet, so this page carries its own copy and
        // follows light/dark switches live.
        .xmgoAppearance()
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

    // MARK: Account group (batch 31)

    /// Switches between the saved accounts (sheet) — the multi-account
    /// entry. The list, the switch and the add/delete flows live in
    /// AccountSwitchSheet; this row only opens it.
    private var accountGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("账号")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)

            VStack(spacing: 0) {
                Button {
                    showAccountSwitch = true
                } label: {
                    settingsRow(icon: "person.2.arrow.trianglehead.counterclockwise",
                                title: "切换账号",
                                showsChevron: true)
                }
                .buttonStyle(.plain)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in:
                            RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    // MARK: Storage group (batch 31)

    /// Device cache sizes, computed off the main thread on appear;
    /// each row confirms before clearing and re-reads the size after.
    private var storageGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("存储")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)

            VStack(spacing: 0) {
                Button {
                    confirmClearImages = true
                } label: {
                    storageRow(icon: "photo", title: "图片缓存",
                               sizeText: formatSize(imageCacheSize))
                }
                .buttonStyle(.plain)
                // Batch 32: the dialog lives on the tapped row, not
                // on the whole page — iOS 26 anchors the popover to
                // the view the modifier is attached to, and on the
                // NavigationStack it landed at the top of the page,
                // far from the row that was tapped.
                .confirmationDialog(
                    "清理图片缓存？",
                    isPresented: $confirmClearImages
                ) {
                    Button("清理", role: .destructive) {
                        Task.detached {
                            DiskImageCache.clearAll()
                            await MainActor.run { refreshCacheSizes() }
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将删除已缓存的封面与头像图片，下次打开时重新下载。")
                }

                Divider().padding(.leading, 56)

                Button {
                    confirmClearData = true
                } label: {
                    storageRow(icon: "internaldrive", title: "数据缓存",
                               sizeText: formatSize(dataCacheSize))
                }
                .buttonStyle(.plain)
                .confirmationDialog(
                    "清理数据缓存？",
                    isPresented: $confirmClearData
                ) {
                    Button("清理", role: .destructive) {
                        Task.detached {
                            DiskCache.clearAll()
                            await MainActor.run { refreshCacheSizes() }
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将删除首页、订阅、历史与专辑的本地快照，下次打开时重新联网加载。")
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in:
                            RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func storageRow(icon: String, title: String, sizeText: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Text(sizeText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    // MARK: About group (batch 31)

    /// Version from the bundle (never hardcoded), the AGPL page and
    /// the source link.
    private var aboutGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("关于")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "info.circle")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28)
                    Text("版本")
                        .font(.body)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Text(appVersionText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                Divider().padding(.leading, 56)

                NavigationLink {
                    UpdateView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28)
                        Text("检查更新")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        updateStatusText
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 56)

                NavigationLink {
                    LicenseView()
                } label: {
                    settingsRow(icon: "doc.text", title: "许可证",
                                showsChevron: true)
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 56)

                Link(destination: URL(string: "https://github.com/kar-liang/XMGO")!) {
                    settingsRow(icon: "chevron.left.forwardslash.chevron.right",
                                title: "源码",
                                showsChevron: true)
                }
                .buttonStyle(.plain)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in:
                            RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    /// Right-hand status on the 检查更新 row (batch 35): flags a
    /// pending update in the accent colour, stays quiet otherwise.
    @ViewBuilder
    private var updateStatusText: some View {
        switch updateStore.phase {
        case .checking:
            Text("检查中…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .available(let release):
            Text("有新版 \(release.version)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
        case .upToDate:
            Text("已是最新")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .idle, .failed:
            EmptyView()
        }
    }

    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (short, build) {
        case let (.some(short), .some(build)): return "\(short) (\(build))"
        case let (.some(short), .none): return short
        default: return "未知"
        }
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private func formatSize(_ bytes: Int64?) -> String {
        guard let bytes else { return "计算中…" }
        return Self.byteFormatter.string(fromByteCount: bytes)
    }

    /// Sizes are read off the main thread (the image directory can
    /// hold hundreds of files) and published back on it.
    @MainActor
    private func refreshCacheSizes() {
        Task.detached {
            let images = DiskImageCache.totalSize()
            let data = DiskCache.totalSize()
            await MainActor.run {
                imageCacheSize = images
                dataCacheSize = data
            }
        }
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

                Divider().padding(.leading, 56)

                // Batch 31: theme colour — six dots in the row, the
                // current one checked and ringed; a tap re-themes the
                // whole app at once (the root .tint reads the store)
                // and persists.
                HStack(spacing: 12) {
                    Image(systemName: "paintpalette")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28)
                    Text("主题色")
                        .font(.body)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    ForEach(ThemeColor.allCases) { option in
                        Button {
                            themeStore.selectTheme(option)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(option.color)
                                    .frame(width: 26, height: 26)
                                if themeStore.theme == option {
                                    Circle()
                                        .stroke(Color.primary, lineWidth: 2)
                                        .frame(width: 30, height: 30)
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(option.name)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().padding(.leading, 56)

                // Batch 31: appearance override — system / light /
                // dark. System passes nil to .preferredColorScheme.
                HStack(spacing: 12) {
                    Image(systemName: "moon.circle")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28)
                    Text("深色模式")
                        .font(.body)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Picker("深色模式", selection: appearanceBinding) {
                        ForEach(AppAppearance.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Divider().padding(.leading, 56)

                // Batch 33: playback log viewer — the log only
                // covers playback (last 3 days), kept in its own
                // Caches directory so cache clearing never deletes it.
                NavigationLink {
                    LogView()
                } label: {
                    settingsRow(icon: "list.clipboard", title: "运行日志",
                                showsChevron: true)
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 56)

                // Batch 43: manuscript probe — tries candidate
                // subtitle endpoints with the live session and
                // reports what each returns (diagnostic sheet).
                Button {
                    showProbe = true
                } label: {
                    settingsRow(icon: "text.magnifyingglass", title: "文稿探针",
                                showsChevron: true)
                }
                .buttonStyle(.plain)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in:
                            RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    /// Batch 43: logged-out counterpart of the settings-group
    /// probe row — the anonymous candidates still run, so the
    /// probe stays reachable without an account.
    private var probeGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("诊断")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)

            VStack(spacing: 0) {
                Button {
                    showProbe = true
                } label: {
                    settingsRow(icon: "text.magnifyingglass", title: "文稿探针",
                                showsChevron: true)
                }
                .buttonStyle(.plain)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in:
                            RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private var appearanceBinding: Binding<AppAppearance> {
        Binding(get: { themeStore.appearance },
                set: { themeStore.selectAppearance($0) })
    }

    private func settingsRow(icon: String, title: String,
                             showsChevron: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.accentColor)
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
        // Batch 31: the tap only asks; the actual logout runs from
        // the confirmation dialog in body (logout + invalidateLibrary
        // + dismiss only when no saved account remains).
        Button(role: .destructive) {
            confirmLogout = true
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
        // Batch 32: same anchoring fix as the cache rows — the
        // dialog sits on the logout card, not on the whole page.
        .confirmationDialog(
            "退出当前账号？",
            isPresented: $confirmLogout
        ) {
            Button("退出登录", role: .destructive) {
                loggingOut = true
                Task {
                    await accountStore.logout()
                    services.invalidateLibrary()
                    loggingOut = false
                    // Batch 31: other saved accounts stay, and
                    // logout falls through to the next one — only
                    // dismiss when none remain.
                    if !accountStore.isLoggedIn { dismiss() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除当前账号的登录凭据与本机个人缓存；其他已保存的账号不受影响。")
        }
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
                guard let loaded = await DiskImageCache.load(url: url) else { continue }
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
            // Batch 31: preload the next episode. The engine resolves
            // the immediate next track and prepares its player item
            // while the current one plays, so advancing skips the
            // resolve wait; off keeps the old resolve-on-advance
            // behaviour. Only the immediate next track is prefetched.
            Section("预加载") {
                Toggle("预加载下一集", isOn: preloadBinding)
                Text("当前集开始播放后，提前准备好下一集，切集时等待更短；关掉后切集时才解析。")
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

    private var preloadBinding: Binding<Bool> {
        Binding(get: { settingsStore.preloadNext },
                set: { settingsStore.setPreloadNext($0) })
    }

}
