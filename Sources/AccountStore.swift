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
/// - Multiple accounts, primary/active switching, archive restore, the
///   credential-cleanup journal and the usage-settlement machinery.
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

    private let secrets: CredentialStore
    private let defaults: UserDefaults
    private let credentialsBox = CredentialsBox()

    /// Single fixed secret key (upstream used a per-write UUID ref under a
    /// per-install prefix; a single account needs only one slot).
    private static let secretKey = "xmgo.account.credentials.v1"
    /// Non-secret account record in UserDefaults: {uid, identity,
    /// deviceHint} — the single-account remnant of upstream's accounts map.
    private static let metaKey = "xmgo.account.meta.v1"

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

    // MARK: load (upstream AccountService.load, single account)

    func load() throws {
        if loaded { return }
        let secret: String?
        do {
            secret = try secrets.read(Self.secretKey)
        } catch {
            throw AccountException(code: "credential_read_failed",
                                   message: "无法读取安全凭据，原资料已保留")
        }
        let meta = readMeta()
        guard let secret else {
            // Upstream: a referenced account whose secret is gone is
            // "missing credentials", not corruption.
            credentialMissing = meta != nil
            loaded = true
            return
        }
        let restored: Credentials
        do {
            restored = try Credentials.parse(.string(secret))
        } catch {
            throw AccountException(code: "credential_invalid",
                                   message: "安全凭据无效，请重新登录")
        }
        if let meta {
            guard restored.identity == meta.identity, restored.uid == meta.uid else {
                throw AccountException(code: "credential_invalid",
                                       message: "安全凭据与账号资料不一致")
            }
        } else {
            writeMeta(for: restored)
        }
        credentialsBox.set(restored)
        credentialMissing = false
        loaded = true
        Task { await refreshProfile() }
    }

    // MARK: commit (upstream AccountService.commit, minus quota)

    /// Saves credentials returned by LoginService.verifySms (or a future
    /// import path) as the one account. The secret is written first and
    /// verified by read-back before any state changes, so a failed write
    /// leaves the previous account untouched (upstream's ordering).
    func commit(_ newCredentials: Credentials) throws {
        let encoded = String(
            data: try JSONEncoder().encode(newCredentials), encoding: .utf8) ?? ""
        do {
            try secrets.write(Self.secretKey, encoded)
            guard try secrets.read(Self.secretKey) == encoded else {
                throw AccountException(code: "credential_write_failed",
                                       message: "安全凭据未能保存，原账号已保留")
            }
        } catch let error as AccountException {
            throw error
        } catch {
            throw AccountException(code: "credential_write_failed",
                                   message: "安全凭据未能保存，原账号已保留")
        }
        writeMeta(for: newCredentials)
        credentialsBox.set(newCredentials)
        credentialMissing = false
        expired = false
        profile = nil
        Task { await refreshProfile() }
    }

    /// Full SMS login completion: verify the code, then commit.
    func completeLogin(challengeId: String, code: String) async throws {
        let credentials = try await login.verifySms(challengeId: challengeId, code: code)
        try commit(credentials)
    }

    // MARK: profile / membership

    /// Upstream AccountProfiles refresh: optional data — failures are
    /// swallowed, except login_expired which flips the expired flag.
    func refreshProfile() async {
        guard let credentials = credentialsBox.value else { return }
        do {
            let client = try XmlyClient(
                credentialsProvider: StaticCredentialsProvider(credentials: credentials))
            let fetched = try await client.userProfile(uid: credentials.uid)
            if credentialsBox.value?.identity == credentials.identity {
                profile = fetched
            }
        } catch let error as XmlyException where error.code == "login_expired" {
            if credentialsBox.value?.identity == credentials.identity {
                expired = true
            }
        } catch {
            // Optional public profile unavailable; keep any previous one.
        }
    }

    // MARK: logout (upstream remove, single account)

    func logout() async {
        // Batch 25: drop this account's on-disk personal snapshots
        // (home feed + library segments) so nothing of it can be
        // read back by the logged-out state afterwards. Album
        // snapshots are public catalogue data and are kept.
        let identity = credentials?.identity
        login.clear()
        try? secrets.delete(Self.secretKey)
        defaults.removeObject(forKey: Self.metaKey)
        credentialsBox.set(nil)
        profile = nil
        credentialMissing = false
        expired = false
        if let identity {
            DiskCache.deletePersonalSnapshots(identity: identity)
        }
    }

    // MARK: account record

    private func readMeta() -> Meta? {
        guard let data = defaults.data(forKey: Self.metaKey) else { return nil }
        return try? JSONDecoder().decode(Meta.self, from: data)
    }

    private func writeMeta(for credentials: Credentials) {
        let deviceId = credentials.deviceId
        let hint = deviceId.count <= 4
            ? "****"
            : "…" + String(deviceId.suffix(4))
        let meta = Meta(uid: credentials.uid, identity: credentials.identity,
                        deviceHint: hint)
        if let data = try? JSONEncoder().encode(meta) {
            defaults.set(data, forKey: Self.metaKey)
        }
    }
}
