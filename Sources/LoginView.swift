import SwiftUI

/// Minimal login screen (batch 3): phone number → Geetest sheet → SMS
/// code → logged-in state via AccountStore. Visual polish is deferred;
/// the flow wiring (sendSms → optional Geetest → verifySms → commit →
/// profile refresh) is the deliverable.
///
/// Batch 31: `forceLoginForm` shows the login form even while another
/// account is current, for the switch sheet's "添加账号" — commit
/// appends the new account to the saved list instead of replacing
/// the current one, so the form must not fall through to the
/// logged-in section.
struct LoginView: View {
    @ObservedObject var store: AccountStore
    @Environment(\.dismiss) private var dismiss

    /// When true, always show the SMS login form (add-account flow).
    var forceLoginForm = false

    @State private var mobile = ""
    @State private var code = ""
    @State private var challengeId: String?
    @State private var cooldown = 0
    @State private var message: String?
    @State private var busy = false
    @State private var showGeetest = false

    var body: some View {
        NavigationStack {
            Form {
                if let credentials = store.credentials, !forceLoginForm {
                    loggedInSection(credentials)
                } else {
                    loginSection
                }
                if let message {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: $showGeetest) {
                GeetestSheet(captchaId: LoginService.captchaId) { result in
                    showGeetest = false
                    if let result {
                        Task { await sendSms(geetest: result) }
                    }
                }
            }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                if cooldown > 0 { cooldown -= 1 }
            }
        }
    }

    // MARK: Logged out

    private var loginSection: some View {
        Section {
            TextField("手机号", text: $mobile)
                .keyboardType(.phonePad)
                .textContentType(.telephoneNumber)
                .disabled(busy)
            HStack {
                TextField("短信验证码", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .disabled(busy)
                Button(cooldown > 0 ? "\(cooldown) 秒后重发" : "获取验证码") {
                    showGeetest = true
                }
                .disabled(busy || cooldown > 0 || mobile.isEmpty)
            }
            Button {
                Task { await verify() }
            } label: {
                HStack {
                    Text("登录")
                    if busy { ProgressView() }
                }
            }
            .disabled(busy || challengeId == nil || code.isEmpty)
            if store.credentialMissing {
                Text("已保存的登录凭据缺失，请重新登录。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if store.expired {
                Text("登录信息已失效，请重新登录。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("短信登录")
        } footer: {
            Text("使用你的喜马拉雅会员账号登录；凭据只存本机钥匙串。")
        }
    }

    // MARK: Logged in

    private func loggedInSection(_ credentials: Credentials) -> some View {
        Section {
            LabeledContent("账号") {
                Text(store.profile?.nickname ?? credentials.uid)
            }
            LabeledContent("UID") {
                Text(credentials.uid)
            }
            LabeledContent("会员状态") {
                // Upstream exposes no VIP-status endpoint; until a real
                // logged-in response proves the field, this stays unknown
                // (see AccountProfile.isVip).
                if let isVip = store.profile?.isVip {
                    Text(isVip ? "会员" : "非会员")
                } else {
                    Text("待验证")
                        .foregroundStyle(.secondary)
                }
            }
            if store.expired {
                Text("登录信息已失效，请退出后重新登录。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button("刷新资料") {
                Task { await store.refreshProfile() }
            }
            Button("退出登录", role: .destructive) {
                Task {
                    await store.logout()
                    message = nil
                    challengeId = nil
                    code = ""
                }
            }
        } header: {
            Text("已登录")
        }
    }

    // MARK: Actions

    private func sendSms(geetest: [String: String]) async {
        busy = true
        defer { busy = false }
        do {
            let challenge = try await store.login.sendSms(mobile: mobile, geetest: geetest)
            challengeId = challenge.challengeId
            cooldown = challenge.retryAfterSeconds
            message = "验证码已发送，\(challenge.expiresInSeconds / 60) 分钟内有效。"
        } catch {
            message = Self.describe(error)
        }
    }

    private func verify() async {
        guard let challengeId else { return }
        busy = true
        defer { busy = false }
        do {
            try await store.completeLogin(challengeId: challengeId, code: code)
            message = "登录成功。"
        } catch {
            message = Self.describe(error)
        }
    }

    static func describe(_ error: Error) -> String {
        if let loginError = error as? XmlyLoginError { return loginError.message }
        if let accountError = error as? AccountException { return accountError.message }
        if let xmlyError = error as? XmlyException { return xmlyError.message }
        return "登录失败，请重试"
    }
}
