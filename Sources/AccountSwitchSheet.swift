import SwiftUI

// MARK: - Account switcher (batch 31, 0.6.0)
//
// Lists the accounts saved in the Keychain (AccountStore's list),
// marks the current one, switches on tap, and adds new ones through
// the existing SMS login flow (LoginView in force-login-form mode,
// so it shows the form even while another account is current).
// Deleting an account drops its secret and its personal disk
// snapshots (AccountStore.removeAccount); removing the current one
// falls through to the next saved account, or to logged-out when
// none remain. The playback queue and the player are untouched by
// any of this — only the live credentials, the profile and the
// library segments change.

struct AccountSwitchSheet: View {
    @Environment(AppServices.self) private var services
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss

    @State private var showAddAccount = false
    @State private var savedCountBeforeAdd = 0
    @State private var currentUidBeforeAdd: String?
    @State private var accountPendingDelete: AccountStore.SavedAccount?
    @State private var switchingUid: String?
    @State private var errorText: String?

    private var currentUid: String? { accountStore.credentials?.uid }

    var body: some View {
        NavigationStack {
            List {
                Section("已保存账号") {
                    ForEach(accountStore.savedAccounts) { account in
                        Button {
                            switchTo(account)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(account.nickname ?? "喜马拉雅账号")
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Text("UID \(account.uid)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if account.uid == currentUid {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                } else if switchingUid == account.uid {
                                    ProgressView()
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(switchingUid != nil)
                    }
                    .onDelete { indexSet in
                        if let index = indexSet.first {
                            accountPendingDelete = accountStore.savedAccounts[index]
                        }
                    }
                }
                Section {
                    Button {
                        savedCountBeforeAdd = accountStore.savedAccounts.count
                        currentUidBeforeAdd = currentUid
                        showAddAccount = true
                    } label: {
                        Label("添加账号", systemImage: "plus.circle")
                    }
                } footer: {
                    Text("左滑可删除已保存的账号；删除当前账号时会切换到下一个已保存的账号，删完没有账号时回到未登录。")
                }
                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("切换账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showAddAccount) {
                LoginView(store: accountStore, forceLoginForm: true)
            }
            // A successful add grows the saved list (commit appends);
            // close the login sheet so the new account shows here.
            .onChange(of: accountStore.savedAccounts.count) { _, newCount in
                if showAddAccount, newCount > savedCountBeforeAdd {
                    showAddAccount = false
                }
            }
            // Re-logging an already-saved account grows nothing, but
            // it does switch the current uid — close on that too.
            .onChange(of: currentUid) { _, newUid in
                if showAddAccount, newUid != currentUidBeforeAdd {
                    showAddAccount = false
                }
            }
            .confirmationDialog(
                "删除该账号？",
                isPresented: Binding(
                    get: { accountPendingDelete != nil },
                    set: { if !$0 { accountPendingDelete = nil } }),
                presenting: accountPendingDelete
            ) { account in
                Button("删除", role: .destructive) {
                    accountStore.removeAccount(uid: account.uid)
                    services.invalidateLibrary()
                    accountPendingDelete = nil
                }
                Button("取消", role: .cancel) {
                    accountPendingDelete = nil
                }
            } message: { account in
                Text("将删除 UID \(account.uid) 的登录凭据与本机个人缓存，此操作不可恢复。")
            }
        }
    }

    private func switchTo(_ account: AccountStore.SavedAccount) {
        guard account.uid != currentUid else {
            dismiss()
            return
        }
        errorText = nil
        switchingUid = account.uid
        Task {
            do {
                try accountStore.switchAccount(uid: account.uid)
                services.invalidateLibrary()
                dismiss()
            } catch {
                errorText = LoginView.describe(error)
            }
            switchingUid = nil
        }
    }
}
