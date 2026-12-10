import Foundation

// MARK: - Disk cache (batch 25)
//
// Tiny shared JSON snapshot cache under Caches, so killing the app no
// longer forces every page to re-fetch from the network on the next
// cold start. Each snapshot is an envelope with a write time; reads
// check age against the caller's TTL and silently return nil when the
// file is missing, corrupt, undecodable or expired — the caller then
// falls through to its normal network load, so a bad disk file can
// never crash the app or surface an error.
//
// Keys are per-account where the data is personal (home feed,
// library segments) because Credentials.identity is already a
// sha256 hex string; album snapshots are public catalogue data and
// are keyed by album id only. Nothing sensitive lives here:
// credentials, playback state, queue and playback settings are
// never written through this helper.

enum DiskCache {
    /// One file per snapshot: <key>.json. Values are wrapped in an
    /// envelope carrying the write time; the TTL is enforced at read
    /// time by the caller.
    private struct Entry<Value: Codable>: Codable {
        var writtenAt: Date
        var value: Value
    }

    private static var directory: URL? {
        guard let caches = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("xmgo-disk-cache", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func fileURL(forKey key: String) -> URL? {
        guard let dir = directory else { return nil }
        return dir.appendingPathComponent(sanitized(key) + ".json")
    }

    /// Keys are built from identities (hex) and album ids (numeric),
    /// but sanitise anyway so a future key can never escape the
    /// directory via "/" or "..".
    private static func sanitized(_ key: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return String(key.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
    }

    /// Returns nil when the file is missing, corrupt, undecodable or
    /// older than maxAge. An expired file is removed opportunistically.
    static func read<Value: Codable>(
        _ type: Value.Type, key: String, maxAge: TimeInterval
    ) -> Value? {
        guard let url = fileURL(forKey: key),
              let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(Entry<Value>.self, from: data) else {
            return nil
        }
        guard Date().timeIntervalSince(entry.writtenAt) <= maxAge else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return entry.value
    }

    /// Best-effort atomic write; failures are swallowed — the
    /// in-memory state is always authoritative.
    static func write<Value: Codable>(_ value: Value, key: String) {
        guard let url = fileURL(forKey: key),
              let data = try? JSONEncoder().encode(Entry(writtenAt: Date(), value: value)) else {
            return
        }
        try? data.write(to: url, options: [.atomic])
    }

    static func delete(key: String) {
        guard let url = fileURL(forKey: key) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Batch 31: total bytes of the snapshot files (0 when the
    /// directory is missing), for the account page's storage rows.
    static func totalSize() -> Int64 {
        guard let dir = directory,
              let names = try? FileManager.default.contentsOfDirectory(
                atPath: dir.path) else { return 0 }
        var total: Int64 = 0
        for name in names {
            let file = dir.appendingPathComponent(name)
            if let size = try? FileManager.default.attributesOfItem(
                atPath: file.path)[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    /// Batch 31: drops every snapshot file (the directory itself
    /// stays). Only touches this cache's own directory — never the
    /// Keychain and never UserDefaults settings.
    static func clearAll() {
        guard let dir = directory,
              let names = try? FileManager.default.contentsOfDirectory(
                atPath: dir.path) else { return }
        for name in names {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Deletes every snapshot whose key starts with the prefix
    /// (used to drop one account's personal snapshots on logout /
    /// account switch; album snapshots carry no identity and are
    /// never matched by these prefixes).
    static func deleteAll(withPrefix prefix: String) {
        guard let dir = directory,
              let names = try? FileManager.default.contentsOfDirectory(
                atPath: dir.path) else { return }
        for name in names where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Drops the personal snapshots of one account: its home feed
    /// and its three library segments. Album snapshots are public
    /// catalogue data (their account-bound `subscribed` field is
    /// gated by snapshot identity at apply time) and are kept.
    static func deletePersonalSnapshots(identity: String) {
        deleteAll(withPrefix: "home-\(identity)")
        deleteAll(withPrefix: "library-\(identity)")
    }
}
