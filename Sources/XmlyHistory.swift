import Foundation

/// Listening-history service ported from upstream `lib/api/xmly_history.dart`
/// (juzinailao/XMGO @ 3a28338, AGPL-3.0-or-later), batch-5 scope:
///
/// - `records()` — the full cloud-history pull (nyx query endpoint on the
///   mobwsa origin, 100 rows/page, at most 50 pages), normalized through
///   upstream's `normalize`, de-duplicated per track keeping the newest
///   `updated_at`, returned newest-first. `list(page:pageSize:)` pages
///   over that result, and `progress(albumId:trackId:)` finds the newest
///   matching record (the cloud resume point).
/// - `sync(track:position:startedAtMs:endedAtMs:)` — upstream's explicit
///   write-back (merge endpoint on the collector origin, MD5-signed form).
///   Nothing calls it yet: PlayerEngine's ProgressSink wiring is a later
///   batch, same as upstream's official-progress layering.
/// - `locateTrack(albumId:trackId:sort:)` — upstream's track locator.
///   NOTE on provenance: upstream defines it in xmly_discovery.dart (the
///   PC `/play/v1/show` endpoint), not in xmly_catalogue.dart as the
///   batch brief said; xmly_catalogue.dart holds Chinese episode-number
///   parsing / selection helpers, which are NOT ported this batch.
///
/// Deviations from upstream, all noted inline where they occur:
/// - Dart throws `ArgumentError` for bad IDs/parameters in this file;
///   those become XmlyException(invalid_id / invalid_argument /
///   invalid_page) here, since this codebase has one error type.
/// - `progress` drops upstream's timeout/isActive plumbing (it scanned
///   page-by-page with an early snapshot); the result is identical — the
///   newest matching record over the full pull.
/// - Duplicate-page detection compares a canonical (sorted-key) JSON
///   rendering of each raw page, standing in for Dart's `jsonEncode` of
///   the insertion-ordered decoded page.

// MARK: - File-private helpers (upstream xmly_history.dart)

/// Upstream `_integer(value, fallback)`: ints pass through (any sign),
/// strings parse-or-fallback, everything else falls back. (Integral
/// doubles fall back too — Dart checks `is int`; see Models.swift's
/// isIntLike note.)
private func histInteger(_ value: JSONValue?, fallback: Int = 0) -> Int {
    guard let value else { return fallback }
    switch value {
    case .number:
        guard value.isIntLike, let number = value.intValue else { return fallback }
        return number
    case .string(let text):
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? fallback
    default:
        return fallback
    }
}

/// Upstream `_id`: strips an optional "xmly:" prefix and validates a bare
/// positive ID; failure is an ArgumentError upstream (see header note).
private func histId(_ value: String) throws -> String {
    let stripped = value.hasPrefix("xmly:") ? String(value.dropFirst(5)) : value
    guard xmlyFullMatch(stripped, pattern: #"^[1-9][0-9]{0,18}$"#) else {
        throw XmlyException(code: "invalid_id", message: "喜马拉雅 ID 无效",
                            definitive: true)
    }
    return stripped
}

/// Canonical JSON rendering for page-identity comparison (object keys
/// sorted; Dart compares `jsonEncode` of the decoded page).
private func histCanonical(_ value: JSONValue) -> String {
    switch value {
    case .null: return "null"
    case .bool(let flag): return flag ? "true" : "false"
    case .number(let number):
        if number.isFinite && number == number.rounded() && abs(number) < 9.0e15 {
            return String(Int64(number))
        }
        return String(number)
    case .string(let text):
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    case .array(let rows):
        return "[" + rows.map(histCanonical).joined(separator: ",") + "]"
    case .object(let map):
        return "{" + map.keys.sorted().map {
            "\(histCanonical(.string($0))):\(histCanonical(map[$0]!))"
        }.joined(separator: ",") + "}"
    }
}

// MARK: - Service

final class XmlyHistory {
    let client: XmlyClient
    private let clock: () -> Date

    init(client: XmlyClient, clock: @escaping () -> Date = Date.init) {
        self.client = client
        self.clock = clock
    }

    private static let signatureMaterial =
        "23627d1451047b8d257a96af5db359538f081d651df75b4aa169508547208159"

    /// Upstream `XmlyHistory.signature`: sorted `key=value&` pairs plus the
    /// material constant, ASCII-lowercased (not Unicode case-folded —
    /// Dart maps UTF-16 code units A-Z only), MD5 hex.
    static func signature(_ params: [String: String]) -> String {
        var text = params.keys.sorted().map { "\($0)=\(params[$0]!)&" }.joined()
        text += signatureMaterial
        var loweredScalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            loweredScalars.append(
                (scalar.value >= 65 && scalar.value <= 90)
                    ? UnicodeScalar(scalar.value + 32)! : scalar)
        }
        let lowered = String(loweredScalars)
        return XmlyCrypto.md5Hex(lowered)
    }

    /// Upstream `_context`: the client context, revalidated field by field.
    private func context() throws -> [String: String] {
        let context = try client.context()
        guard let uid = context["uid"],
              xmlyFullMatch(uid, pattern: #"^[1-9][0-9]*$"#),
              let token = context["token"], !token.isEmpty,
              context["device"] == "android",
              let deviceId = context["deviceId"], !deviceId.isEmpty,
              let version = context["version"], !version.isEmpty,
              let channel = context["channel"], !channel.isEmpty,
              context["impl"] == "com.ximalaya.ting.lite"
        else {
            throw XmlyException(code: "auth_required",
                                message: "历史同步需要有效的极速版登录态")
        }
        return context
    }

    /// Upstream `_data`: `data` may arrive as a JSON string.
    private static func data(_ response: [String: JSONValue]) throws -> [String: JSONValue] {
        var value = response["data"]
        if case .string(let text)? = value,
           let bytes = text.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(JSONValue.self, from: bytes) {
            value = decoded
        }
        guard let map = value?.objectValue else {
            throw XmlyException(code: "invalid_response", message: "历史记录格式无效")
        }
        return map
    }

    /// Upstream `normalize`: one raw row -> HistoryRecord, or nil for
    /// rows that are deleted, of an unknown type, or carry invalid IDs.
    static func normalize(_ raw: JSONValue?) -> HistoryRecord? {
        guard let row = raw?.objectValue,
              [1, 9].contains(histInteger(row["type"], fallback: -1)),
              histInteger(row["deleteTime"]) <= 0,
              let track = try? histId(xmlyText(row["childId"])),
              let album = try? histId(xmlyText(row["itemId"]))
        else { return nil }
        let duration = min(max(histInteger(row["length"]), 0), 2_147_483_647)
        var position = min(max(histInteger(row["breakSecond"]), 0), 2_147_483_647)
        if duration > 0 { position = min(position, duration) }
        let cover = (try? Album(fromApi: [
            "albumId": .string(album),
            "cover_url": row["itemCoverUrl"] ?? .null,
        ]))?.coverUrl
        return HistoryRecord(
            trackId: "xmly:\(track)",
            albumId: album,
            position: Double(position),
            duration: Double(duration),
            title: xmlyText(row["childTitle"]),
            albumTitle: xmlyText(row["itemTitle"]),
            coverUrl: cover,
            updatedAt: Double(min(max(histInteger(row["endedAt"]), 0),
                                  2_115_354_119_000)) / 1000.0)
    }

    /// Upstream `records` / `_records`: the full pull. `isActive` is
    /// consulted between pages (a false answer abandons the pull with an
    /// empty result, like upstream); `onPage` receives the accumulated
    /// records after each page.
    func records(isActive: (() -> Bool)? = nil,
                 onPage: (([HistoryRecord]) -> Void)? = nil) async throws -> [HistoryRecord] {
        let context = try context()
        let identity = client.cacheIdentity
        var items: [String: HistoryRecord] = [:]
        var pages = Set<String>()
        for page in 1...50 {
            if let isActive, !isActive() { return [] }
            let response = try await client.request(
                method: "GET", origin: XmlyClient.cachedAlbumOrigin,
                path: "/nyx/v1/history/query/android",
                query: [("pageId", String(page)),
                        ("pageSize", "100"),
                        ("syncPoint", "0"),
                        ("timeStamp", String(Int(clock().timeIntervalSince1970 * 1000))),
                        ("uid", context["uid"]!)])
            if let isActive, !isActive() { return [] }
            if identity != client.cacheIdentity {
                throw XmlyException(code: "account_changed",
                                    message: "查询期间账号已变更，请重试")
            }
            let data = try Self.data(response)
            guard case .array(let raw)? = data["listenModels"],
                  case .bool(let more)? = data["hasMore"],
                  raw.count <= 100
            else {
                throw XmlyException(code: "invalid_response", message: "历史分页格式无效")
            }
            if !raw.isEmpty && !pages.insert(histCanonical(.array(raw))).inserted {
                throw XmlyException(code: "repeated_page", message: "历史服务返回重复分页")
            }
            for row in raw {
                guard let item = Self.normalize(row) else { continue }
                if let existing = items[item.trackId],
                   existing.updatedAt >= item.updatedAt { continue }
                items[item.trackId] = item
            }
            onPage?(Array(items.values))
            if !more {
                return items.values.sorted { $0.updatedAt > $1.updatedAt }
            }
            if raw.isEmpty {
                throw XmlyException(code: "invalid_response", message: "历史分页未返回记录")
            }
        }
        throw XmlyException(code: "history_limit", message: "历史记录超过 5000 条上限")
    }

    /// Upstream `list`: a page over the full pull.
    func list(page: Int = 1, pageSize: Int = 50) async throws -> HistoryListPage {
        if page < 1 || page > 10000 || pageSize < 1 || pageSize > 50 {
            throw XmlyException(code: "invalid_page", message: "历史分页参数无效",
                                definitive: true)
        }
        let items = try await records()
        let start = (page - 1) * pageSize
        let slice = start < items.count
            ? Array(items[start..<min(start + pageSize, items.count)]) : []
        return HistoryListPage(items: slice, page: page, pageSize: pageSize,
                               total: items.count)
    }

    /// Upstream `progress`: the newest record matching an album and/or a
    /// track — the cloud resume point. (Timeout/early-snapshot plumbing
    /// dropped; see the file header.)
    func progress(albumId: String = "", trackId: String = "") async throws -> HistoryRecord? {
        let album = albumId.isEmpty ? "" : try histId(albumId)
        let track = trackId.isEmpty ? "" : "xmly:" + (try histId(trackId))
        if album.isEmpty && track.isEmpty {
            throw XmlyException(code: "invalid_argument", message: "请指定声音或专辑",
                                definitive: true)
        }
        let items = try await records()
        return items
            .filter { (album.isEmpty || $0.albumId == album)
                && (track.isEmpty || $0.trackId == track) }
            .max { $0.updatedAt < $1.updatedAt }
    }

    /// Upstream `sync`: explicit write-back of one track's progress as an
    /// absolute history snapshot. Retries (by the caller) must reuse the
    /// same snapshot values, as upstream documents.
    func sync(track: Track, position rawPosition: Double,
              startedAtMs: Int, endedAtMs rawEndedAtMs: Int) async throws {
        if !track.id.hasPrefix("xmly:") {
            throw XmlyException(code: "invalid_argument", message: "只能同步喜马拉雅声音",
                                definitive: true)
        }
        let id = try histId(track.id)
        let album = try histId(
            !track.albumId.isEmpty ? track.albumId
                : xmlyText(track.raw["album_id"] ?? track.raw["albumId"]))
        var position = rawPosition
        var endedAtMs = rawEndedAtMs
        if !position.isFinite || position < 0 || position > 2_147_483_647
            || startedAtMs <= 0 || startedAtMs > endedAtMs
            || endedAtMs > 2_115_354_119_000 {
            throw XmlyException(code: "invalid_argument",
                                message: "播放进度或收听起止时间无效", definitive: true)
        }
        if track.duration.isFinite && track.duration > 0 {
            position = min(position, track.duration)
        }
        if endedAtMs == startedAtMs {
            let nowMs = Int(clock().timeIntervalSince1970 * 1000)
            endedAtMs = min(max(nowMs, startedAtMs), 2_115_354_119_000)
        }
        // Upstream reads `direction` from the track's raw map (not in the
        // _publicRaw whitelist, so it is 0 in practice) and requires 0/1.
        var direction = 0
        if let raw = track.raw["direction"] {
            guard raw.isIntLike, let value = raw.intValue, value == 0 || value == 1
            else {
                throw XmlyException(code: "invalid_argument",
                                    message: "专辑播放顺序无效", definitive: true)
            }
            direction = value
        }
        // The mergeRecords JSON is built by hand to match Dart's
        // jsonEncode byte-for-byte (insertion-ordered keys, string values
        // except the trailing int `direction`).
        let mergeRecords = "[{\"endedAt\":\"\(endedAtMs)\",\"startedAt\":\"\(startedAtMs)\","
            + "\"type\":\"1\",\"itemId\":\"\(album)\",\"childId\":\"\(id)\","
            + "\"breakSecond\":\"\(Int(position))\",\"direction\":\(direction)}]"
        var params: [String: String] = ["mergeRecords": mergeRecords]
        let context = try context()
        for (key, value) in context { params[key] = value }
        params["signature"] = Self.signature(params)
        let identity = client.cacheIdentity
        let response = try await client.request(
            method: "POST", origin: XmlyClient.collector,
            path: "/nyx/v1/history/merge/android",
            data: params.mapValues { JSONValue.string($0) },
            form: true)
        if identity != client.cacheIdentity {
            throw XmlyException(code: "account_changed", message: "同步期间账号已变更")
        }
        if histInteger(try Self.data(response)["syncPoint"], fallback: -1) < 0 {
            throw XmlyException(code: "history_unconfirmed", message: "未能确认历史进度同步")
        }
    }

    // MARK: locateTrack (upstream xmly_discovery.dart)

    /// Upstream `XmlyDiscovery.locateTrack`: where a track sits in its
    /// album's catalogue under the given sort (0/1), for resume/deep-link
    /// positioning.
    func locateTrack(albumId: String, trackId: String, sort: Int = 0) async throws -> CatalogueLocationHint {
        let album = try xmlyIdentifier(albumId)
        let track = try xmlyIdentifier(trackId)
        if sort != 0 && sort != 1 {
            throw XmlyException(code: "invalid_sort", message: "排序方式无效",
                                definitive: true)
        }
        let response = try await client.request(
            method: "GET", origin: XmlyClient.pcOrigin,
            path: "/simple-revision-for-pc/play/v1/show",
            query: [("id", track), ("sort", String(sort)),
                    ("size", "30"), ("ptype", "1")],
            account: false, signed: false)
        return try Self.locationHint(response["data"], albumId: album,
                                     trackId: track, sort: sort)
    }

    /// Upstream `CatalogueLocationHint.fromApi` (error surface is
    /// xmly_discovery's, hence invalid_discovery).
    private static func locationHint(_ value: JSONValue?, albumId: String,
                                     trackId: String, sort: Int) throws -> CatalogueLocationHint {
        let invalid = XmlyException(code: "invalid_discovery",
                                    message: "喜马拉雅返回的内容格式无效")
        guard let data = value?.objectValue else { throw invalid }
        // Upstream `_positive` / `_integer` / `_id` / `_rows` (discovery).
        func positive(_ raw: JSONValue?) throws -> Int {
            let number: Int?
            switch raw {
            case .string(let text):
                number = xmlyFullMatch(text, pattern: #"^-?[0-9]+$"#) ? Int(text) : nil
            case .number where raw?.isIntLike == true:
                number = raw?.intValue
            default:
                number = nil
            }
            guard let number, number > 0 else { throw invalid }
            return number
        }
        func id(_ raw: JSONValue?) throws -> String {
            let text: String
            switch raw {
            case .number where raw?.isIntLike == true: text = String(raw?.intValue ?? 0)
            case .string(let string): text = string
            default: text = ""
            }
            guard xmlyFullMatch(text, pattern: #"^[1-9][0-9]{0,18}$"#) else { throw invalid }
            return text
        }
        let page = try positive(data["pageNum"])
        let size = try positive(data["pageSize"])
        let actualSort: Int?
        switch data["sort"] {
        case .string(let text):
            actualSort = xmlyFullMatch(text, pattern: #"^-?[0-9]+$"#) ? Int(text) : nil
        case .number where data["sort"]?.isIntLike == true:
            actualSort = data["sort"]?.intValue
        default:
            actualSort = nil
        }
        if try id(data["albumId"]) != albumId || actualSort != sort {
            throw invalid
        }
        guard case .array(let rows)? = data["tracksAudioPlay"], rows.count <= size
        else { throw invalid }
        var offset = -1
        for (index, raw) in rows.enumerated() {
            guard let row = raw.objectValue else { throw invalid }
            if try id(row["trackId"]) != trackId { continue }
            let rowAlbumId = try id(row["albumId"])
            if offset >= 0 || rowAlbumId != albumId { throw invalid }
            offset = index
        }
        if offset < 0 { throw invalid }
        return CatalogueLocationHint(albumId: albumId, trackId: trackId,
                                     page: page, pageSize: size, sort: sort,
                                     indexInList: offset)
    }
}
