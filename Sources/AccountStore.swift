import Foundation
import Security

/// Single-account session store: the single-account subset of upstream
/// `lib/services/account_service.dart` (1352 lines) plus its
/// `lib/storage/credential_store.dart` / `flutter_credential_store.dart`
/// adapters (juzinailao/XMGO @ 3a28338, AGPL-3.0-or-later).
///
/// What is ported:
/// - load(): restore the saved Credentials from the secret store, parse
///   them, and verify they still match the stored account record (identity
///   + uid) — upstream's corrupt/invalid/missing distinctions are kept.
/// - commit(): write the secret, read it back and compare byte-for-byte,
///   then record the non-secret account metadata and swap the live
///   credentials (upstream writes via a cleanup journal; with a single
///   fixed key the journal collapses to write + read-back verify).
/// - logout (upstream remove() minus quota settlement): clear the pending
///   SMS challenge, delete the secret, drop the account record.
/// - Profile refresh through XmlyClient.userProfile (upstream
///   AccountProfiles' optional public-profile load; failures are swallowed
///   there and here, except that an explicit login_expired is surfaced).
///
/// What is deliberately NOT ported (dropped systems / multi-account):
/// - queryQuota validation inside commit() — that was the free-quota
///   system this rewrite drops. A committed candidate is format-validated
///   by Credentials itself; the first profile refresh surfaces expiry.
/// - Upstream's primary/active switching, archive restore, the
///   credential-cleanup journal and the usage-settlement machinery.
///   Batch 31 adds a small local multi-account layer instead (a
///   Keychain list of saved accounts + a current-account pointer):
///   switching swaps the live credentials and re-fetches the profile
///   and library for the new account; the journal / archive / quota
///   machinery stays dropped.
///
/// Cookie handling: neither upstream nor this port keeps a separate
/// cookie jar. The persisted secret IS the Credentials JSON
/// ({"token","device_id"}, upstream Credentials.toJson shape), and
/// XmlyClient derives the Cookie header from it on every request
/// (Credentials.cookie). The Keychain store below is therefore the one
/// and only credential/Cookie storage, and this store is XmlyClient's
/// CredentialsProvider; logged out it returns nil and the client runs in
/// the retained anonymous mode.

// MARK: - Errors (upstream AccountException)

struct AccountException: Error, CustomStringConvertible {
    let code: String
    let message: String
    var description: String { message }
}

// MARK: - Profile (upstream PublicProfile + membership probe)

struct AccountProfile: Equatable {
    let uid: String
    var nickname: String?
    /// Batch 14: every usable avatar candidate from the homePage
    /// payload (middle → small → large, all upgraded to https by
    /// XmlyClient.profileAvatars); the account page walks the list
    /// until one loads. `avatarUrl` stays as the primary candidate
    /// for existing readers.
    var avatarCandidates: [URL] = []
    var avatarUrl: URL? { avatarCandidates.first }
    /// Membership flag probed from the homePage payload by
    /// XmlyClient.userProfile; upstream exposes no VIP-status endpoint,
    /// so this stays nil until a logged-in response proves a field name
    /// (UNCERTAIN — on-device verification item).
    var isVip: Bool?
}

// MARK: - Credential store (upstream CredentialStore)

protocol CredentialStore {
    func read(_ key: String) throws -> String?
    func write(_ key: String, _ value: String) throws
    func delete(_ key: String) throws
}

enum KeychainStoreError: Error {
    case status(OSStatus)
}

/// Keychain-backed CredentialStore: kSecClassGenericPassword, accessible
/// after first unlock on this device only — matching upstream's
/// flutter_secure_storage iOS option
/// (KeychainAccessibility.first_unlock_this_device).
struct KeychainCredentialStore: CredentialStore {
    var service: String = Bundle.main.bundleIdentifier ?? "com.karliang.xmgo"

    private func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    func read(_ key: String) throws -> String? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw KeychainStoreError.status(status)
        }
        return String(data: data, encoding: .utf8)
    }

    func write(_ key: String, _ value: String) throws {
        let data = Data(value.utf8)
        let query = baseQuery(key)
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            throw KeychainStoreError.status(updateStatus)
        }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainStoreError.status(addStatus)
        }
    }

    func delete(_ key: String) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainStoreError.status(status)
        }
    }
}

// MARK: - Account store

@MainActor
final class AccountStore: ObservableObject, CredentialsProvider {
    @Published private(set) var profile: AccountProfile?
    @Published private(set) var credentialMissing = false
    @Published private(set) var expired = false
    @Published private(set) var loaded = false

    /// The SMS login flow, owned for the app session (upstream
    /// AccountService.smsLogin).
    let login = LoginService()

    /// Batch 31: the saved accounts, shown in the switch sheet.
    /// Published so the sheet's list updates when an account is
    /// added, removed or renamed by a profile refresh.
    @Published private(set) var savedAccounts: [SavedAccount] = []

    private let secrets: CredentialStore
    private let defaults: UserDefaults
    private let credentialsBox = CredentialsBox()

    /// Batch 31: the whole account list lives in one Keychain item
    /// (JSON array of SavedAccount, each carrying its own Credentials
    /// JSON as `secret`) — one read/write instead of one item per
    /// account, and deleting an entry deletes its secret with it.
    /// The current account is a plain UserDefaults pointer (uid).
    private static let accountsKey = "xmgo.accounts.v1"
    private static let currentUidKey = "xmgo.account.currentUid.v1"
    /// Legacy single-account keys (pre-0.6.0): read once for
    /// migration, then deleted; see load().
    private static let legacySecretKey = "xmgo.account.credentials.v1"
    private static let legacyMetaKey = "xmgo.account.meta.v1"

    /// One saved account: its Credentials JSON (`secret`) plus the
    /// nickname last seen on its profile (nil until the first
    /// refresh for that account — the switch sheet falls back to
    /// showing the UID).
    struct SavedAccount: Codable, Equatable, Identifiable {
        var uid: String
        var nickname: String?
        var secret: String
        var id: String { uid }
    }

    /// Non-secret account record in UserDefaults: {uid, identity,
    /// deviceHint} — the single-account remnant of upstream's
    /// accounts map. Kept only to validate the legacy secret during
    /// the one-time migration in load().
    private struct Meta: Codable {
        let uid: String
        let identity: String
        let deviceHint: String
    }

    /// Lock-guarded credentials backing the nonisolated
    /// CredentialsProvider requirement (XmlyClient reads it off the main
    /// actor).
    private final class CredentialsBox {
        private let lock = NSLock()
        private var storage: Credentials?
        var value: Credentials? {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        func set(_ newValue: Credentials?) {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }

    init(secrets: CredentialStore = KeychainCredentialStore(),
         defaults: UserDefaults = .standard) {
        self.secrets = secrets
        self.defaults = defaults
    }

    // MARK: CredentialsProvider

    nonisolated func currentCredentials() -> Credentials? {
        credentialsBox.value
    }

    var credentials: Credentials? { credentialsBox.value }
    var isLoggedIn: Bool { credentials != nil }

    /// A client bound to this store: authenticated when logged in,
    /// anonymous otherwise (the retained logged-out browsing mode).
    func makeClient() throws -> XmlyClient {
        try XmlyClient(credentialsProvider: self)
    }

    // MARK: load (upstream AccountService.load, multi-account)

    /// Restores the saved accounts and activates the pointer's
    /// account. One-time migration: a pre-0.6.0 install has only the
    /// legacy single secret (+ meta); it is folded into the list as
    /// its first entry and the legacy keys are deleted, so the old
    /// login survives the upgrade untouched.
    func load() throws {
        if loaded { return }
        if let list = try readAccounts() {
            savedAccounts = list
            let currentUid = defaults.string(forKey: Self.currentUidKey)
            let entry = list.first { $0.uid == currentUid } ?? list.first
            guard let entry else {
                // Empty list: nothing saved (a previous logout left
                // the pointer behind, or a corrupt write was dropped).
                defaults.removeObject(forKey: Self.currentUidKey)
                loaded = true
                return
            }
            do {
                let restored = try Credentials.parse(.string(entry.secret))
                credentialsBox.set(restored)
                defaults.set(restored.uid, forKey: Self.currentUidKey)
                credentialMissing = false
            } catch {
                // The saved secret for the current account no longer
                // parses: keep the list (other accounts may be fine)
                // and surface the missing-credential state, exactly
                // like the old single-account path did.
                credentialMissing = true
            }
            loaded = true
            Task { await refreshProfile() }
            return
        }
        // No list yet: try the legacy single secret.
        let legacySecret: String?
        do {
            legacySecret = try secrets.read(Self.legacySecretKey)
        } catch {
            throw AccountException(code: "credential_read_failed",
                                   message: "无法读取安全凭据，原资料已保留")
        }
        let legacyMeta = readMeta()
        guard let legacySecret else {
            // Upstream: a referenced account whose secret is gone is
            // "missing credentials", not corruption.
            credentialMissing = legacyMeta != nil
            loaded = true
            return
        }
        let restored: Credentials
        do {
            restored = try Credentials.parse(.string(legacySecret))
        } catch {
            throw AccountException(code: "credential_invalid",
                                   message: "安全凭据无效，请重新登录")
        }
        if let legacyMeta {
            guard restored.identity == legacyMeta.identity,
                  restored.uid == legacyMeta.uid else {
                throw AccountException(code: "credential_invalid",
                                       message: "安全凭据与账号资料不一致")
            }
        }
        // Fold the legacy account into the new list and drop the old
        // keys; a failed list write keeps the legacy keys so the next
        // launch can retry the migration instead of losing the login.
        let migrated = SavedAccount(uid: restored.uid, nickname: nil,
                                    secret: legacySecret)
        do {
            try persistAccounts([migrated])
        } catch {
            throw AccountException(code: "credential_write_failed",
                                   message: "安全凭据未能保存，原账号已保留")
        }
        try? secrets.delete(Self.legacySecretKey)
        defaults.removeObject(forKey: Self.legacyMetaKey)
        savedAccounts = [migrated]
        defaults.set(restored.uid, forKey: Self.currentUidKey)
        credentialsBox.set(restored)
        credentialMissing = false
        loaded = true
        Task { await refreshProfile() }
    }

    // MARK: commit (upstream AccountService.commit, minus quota)

    /// Saves credentials returned by LoginService.verifySms (or a future
    /// import path). Batch 31: the credentials are *appended* to the
    /// saved list (or replace that uid's entry on re-login) and become
    /// the current account — the old single-account behaviour of
    /// overwriting the one stored account is gone. The list is written
    /// first and verified by read-back before any state changes, so a
    /// failed write leaves the previous account untouched (upstream's
    /// ordering).
    func commit(_ newCredentials: Credentials) throws {
        let encoded = String(
            data: try JSONEncoder().encode(newCredentials), encoding: .utf8) ?? ""
        var list = (try? readAccounts()) ?? []
        if let index = list.firstIndex(where: { $0.uid == newCredentials.uid }) {
            list[index].secret = encoded
        } else {
            list.append(SavedAccount(uid: newCredentials.uid, nickname: nil,
                                     secret: encoded))
        }
        do {
            try persistAccounts(list)
        } catch let error as AccountException {
            throw error
        } catch {
            throw AccountException(code: "credential_write_failed",
                                   message: "安全凭据未能保存，原账号已保留")
        }
        savedAccounts = list
        defaults.set(newCredentials.uid, forKey: Self.currentUidKey)
        credentialsBox.set(newCredentials)
        credentialMissing = false
        expired = false
        profile = nil
        Task { await refreshProfile() }
    }

    /// Batch 31: switches the live session to an already-saved
    /// account. Only the pointer and the live credentials change
    /// here; the caller re-fetches the library for the new identity
    /// (AccountView calls services.invalidateLibrary()). The playback
    /// queue and the player are untouched.
    func switchAccount(uid: String) throws {
        guard let entry = savedAccounts.first(where: { $0.uid == uid }) else {
            throw AccountException(code: "account_not_found",
                                   message: "该账号未保存，请重新登录")
        }
        guard uid != credentials?.uid else { return }
        let restored: Credentials
        do {
            restored = try Credentials.parse(.string(entry.secret))
        } catch {
            throw AccountException(code: "credential_invalid",
                                   message: "安全凭据无效，请重新登录")
        }
        defaults.set(uid, forKey: Self.currentUidKey)
        credentialsBox.set(restored)
        credentialMissing = false
        expired = false
        profile = nil
        Task { await refreshProfile() }
    }

    /// Batch 31: drops one saved account — its secret (the list entry
    /// itself) and its on-disk personal snapshots. When the removed
    /// account was current, the first remaining account becomes
    /// current; when none remain, the store lands in the logged-out
    /// state. Best-effort on the list write: a failed write leaves
    /// the entry for the next launch, but the live state is already
    /// moved on so the UI never shows a half-removed account.
    func removeAccount(uid: String) {
        guard let index = savedAccounts.firstIndex(where: { $0.uid == uid }) else { return }
        let entry = savedAccounts[index]
        let wasCurrent = credentials?.uid == uid
        var identity: String?
        if let parsed = try? Credentials.parse(.string(entry.secret)) {
            identity = parsed.identity
        }
        savedAccounts.remove(at: index)
        try? persistAccounts(savedAccounts)
        if let identity {
            DiskCache.deletePersonalSnapshots(identity: identity)
        }
        guard wasCurrent else { return }
        if let next = savedAccounts.first {
            defaults.set(next.uid, forKey: Self.currentUidKey)
            if let restored = try? Credentials.parse(.string(next.secret)) {
                credentialsBox.set(restored)
                credentialMissing = false
                expired = false
                profile = nil
                Task { await refreshProfile() }
                return
            }
            // The next account's secret is unusable: fall through to
            // the logged-out state rather than activating a broken one.
            credentialMissing = true
        } else {
            defaults.removeObject(forKey: Self.currentUidKey)
        }
        credentialsBox.set(nil)
        profile = nil
        expired = false
    }

    /// Full SMS login completion: verify the code, then commit.
    func completeLogin(challengeId: String, code: String) async throws {
        let credentials = try await login.verifySms(challengeId: challengeId, code: code)
        try commit(credentials)
    }

    // MARK: profile / membership

    /// Upstream AccountProfiles refresh: optional data — failures are
    /// swallowed, except login_expired which flips the expired flag.
    /// Batch 31: a fetched nickname is written back into the saved
    /// entry so the switch sheet can show names, not just UIDs.
    func refreshProfile() async {
        guard let credentials = credentialsBox.value else { return }
        do {
            let client = try XmlyClient(
                credentialsProvider: StaticCredentialsProvider(credentials: credentials))
            let fetched = try await client.userProfile(uid: credentials.uid)
            if credentialsBox.value?.identity == credentials.identity {
                profile = fetched
                if let nickname = fetched.nickname,
                   let index = savedAccounts.firstIndex(
                    where: { $0.uid == credentials.uid }),
                   savedAccounts[index].nickname != nickname {
                    savedAccounts[index].nickname = nickname
                    try? persistAccounts(savedAccounts)
                }
            }
        } catch let error as XmlyException where error.code == "login_expired" {
            if credentialsBox.value?.identity == credentials.identity {
                expired = true
            }
        } catch {
            // Optional public profile unavailable; keep any previous one.
        }
    }

    // MARK: logout (upstream remove, multi-account)

    /// Batch 31: removes the *current* account only (its secret and
    /// its personal snapshots). Other saved accounts stay, and the
    /// first of them becomes current; only when none remain does the
    /// store land in the logged-out state. The playback queue and the
    /// player are untouched.
    func logout() async {
        // Batch 25: drop this account's on-disk personal snapshots
        // (home feed + library segments) so nothing of it can be
        // read back by the logged-out state afterwards. Album
        // snapshots are public catalogue data and are kept.
        login.clear()
        guard let uid = credentials?.uid else { return }
        removeAccount(uid: uid)
    }

    // MARK: account record

    /// Reads the saved list; nil when nothing was ever stored.
    /// Throws when the stored item is present but undecodable, so a
    /// corrupt list is surfaced instead of silently falling back to
    /// the (already migrated-away) legacy keys.
    private func readAccounts() throws -> [SavedAccount]? {
        guard let raw = try secrets.read(Self.accountsKey) else { return nil }
        guard let data = raw.data(using: .utf8),
              let list = try? JSONDecoder().decode([SavedAccount].self, from: data) else {
            throw AccountException(code: "credential_invalid",
                                   message: "已保存的账号列表无效，请重新登录")
        }
        return list
    }

    /// Writes the list and verifies by read-back (upstream's
    /// write + verify ordering, applied to the whole list).
    private func persistAccounts(_ list: [SavedAccount]) throws {
        let data = try JSONEncoder().encode(list)
        guard let encoded = String(data: data, encoding: .utf8) else {
            throw AccountException(code: "credential_write_failed",
                                   message: "安全凭据未能保存，原账号已保留")
        }
        try secrets.write(Self.accountsKey, encoded)
        guard try secrets.read(Self.accountsKey) == encoded else {
            throw AccountException(code: "credential_write_failed",
                                   message: "安全凭据未能保存，原账号已保留")
        }
    }

    /// Legacy single-account meta (pre-0.6.0), read only for the
    /// one-time migration in load().
    private func readMeta() -> Meta? {
        guard let data = defaults.data(forKey: Self.legacyMetaKey) else { return nil }
        return try? JSONDecoder().decode(Meta.self, from: data)
    }
}
