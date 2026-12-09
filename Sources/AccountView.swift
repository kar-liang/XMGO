import SwiftUI

// MARK: - Account (batch 5b)
//
// Profile header (avatar / nickname / membership), playback-settings
// entry and logout. Membership is whatever XmlyClient.userProfile's
// conservative probe found — nil honestly renders as "会员状态待确认"
// instead of a guess (upstream has no VIP-status endpoint).

struct AccountView: View {
    @Environment(AppServices.self) private var services
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss

    @State private var loggingOut = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        CoverImage(url: accountStore.profile?.avatarUrl, size: 58)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(accountStore.profile?.nickname ?? "喜马拉雅账号")
                                .font(.headline)
                            Text(membershipText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(membershipColor)
                            if let uid = accountStore.credentials?.uid {
                                Text("UID \(uid)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    if accountStore.expired {
                        Label("登录已过期，请重新登录", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    Button {
                        Task { await accountStore.refreshProfile() }
                    } label: {
                        Label("刷新资料", systemImage: "arrow.clockwise")
                    }
                    NavigationLink {
                        PlaybackSettingsFormView()
                    } label: {
                        Label("播放设置", systemImage: "slider.horizontal.3")
                    }
                }

                Section {
                    Button(role: .destructive) {
                        loggingOut = true
                        Task {
                            await accountStore.logout()
                            services.invalidateLibrary()
                            loggingOut = false
                            dismiss()
                        }
                    } label: {
                        HStack {
                            Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                            if loggingOut { ProgressView() }
                        }
                    }
                    .disabled(loggingOut)
                }
            }
            .navigationTitle("账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await accountStore.refreshProfile()
            }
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
            Section("快进 / 快退步长") {
                Stepper("快进 \(settingsStore.global.seekForwardSeconds) 秒",
                        value: forwardBinding, in: 5...90, step: 5)
                Stepper("快退 \(settingsStore.global.seekBackwardSeconds) 秒",
                        value: backwardBinding, in: 5...90, step: 5)
            }
            Section("播放方式") {
                Picker("循环模式", selection: loopBinding) {
                    ForEach(LoopMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                Toggle("播完自动下一集", isOn: autoNextBinding)
            }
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

    private var forwardBinding: Binding<Int> {
        Binding(get: { settingsStore.global.seekForwardSeconds },
                set: { value in settingsStore.updateGlobal { $0.seekForwardSeconds = value } })
    }

    private var backwardBinding: Binding<Int> {
        Binding(get: { settingsStore.global.seekBackwardSeconds },
                set: { value in settingsStore.updateGlobal { $0.seekBackwardSeconds = value } })
    }

    private var loopBinding: Binding<LoopMode> {
        Binding(get: { settingsStore.global.loopMode },
                set: { value in settingsStore.updateGlobal { $0.loopMode = value } })
    }

    private var autoNextBinding: Binding<Bool> {
        Binding(get: { settingsStore.global.autoNext },
                set: { value in settingsStore.updateGlobal { $0.autoNext = value } })
    }
}
