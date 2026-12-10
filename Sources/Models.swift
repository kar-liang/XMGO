import Foundation

/// Model layer ported from upstream `lib/models/xmly_models.dart`
/// (juzinailao/XMGO @ 3a28338, AGPL-3.0-or-later), subset for this rewrite:
/// Album, Track, SearchPage, AlbumPage, Credentials, ResolvedAudio and
/// AnchorSearchResult. `Quota` is deliberately NOT ported (free-quota system
/// dropped; the user listens with a paid membership account).
///
/// Phase 2 batch 1 appended the comment/anchor data shapes (upstream
/// `xmly_comments.dart` / `xmly_anchor.dart` keep their models in the API
/// files; the shapes live here, their parsing in the service files).
///
/// Dart parses JSON by hand from `Map<String, dynamic>`, with very specific
/// coercions (`_text`, `_count`, `_flag`, `xmlyPositive`, `_publicRaw`,
/// `_cover`). Those coercions are reproduced here on top of a small
/// `JSONValue` dynamic layer so behaviour matches field by field instead of
/// relying on synthesized Codable decoding of the API payloads. The Codable
/// conformances encode/decode the *persisted* format (Dart `toJson` /
/// `fromJson`), while API payloads go through the `fromApi` factories.
///
/// Fields whose Dart semantics cannot be reproduced exactly are marked
/// `// UNCERTAIN:` inline and summarised at the bottom of this file.

// MARK: - Constants (upstream xmly_models.dart)

let xmlyAlbumPageSize = 200
let xmlyMaxPage = 10000
let xmlyMaxQueueTracks = 15000

// MARK: - Error model (XmlyException equivalent)

/// Equivalent of upstream `XmlyException` (same file). `XmlyError` in
/// XmlyCrypto.swift predates this type and covers the crypto codes only;
/// new code should throw `XmlyException`.
struct XmlyException: Error, CustomStringConvertible {
    let code: String
    let message: String
    /// Seconds, mirroring Dart `Duration? retryAfter`.
    var retryAfter: TimeInterval? = nil
    var definitive: Bool = false
    var description: String { message }
}

// MARK: - JSONValue dynamic layer

/// Minimal dynamic JSON value, standing in for Dart's decoded JSON values
/// (`Map<String, dynamic>`, `List`, `String`, `num`, `bool`, `null`).
enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // Dart jsonEncode writes integral nums without a fraction.
            if value.isFinite && value == value.rounded() && abs(value) < 9.0e15 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let map) = self { return map[key] }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let map) = self { return map }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let list) = self { return list }
        return nil
    }

    var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    /// Dart `value is int`: true only for JSON numbers with no fraction.
    /// UNCERTAIN: Dart's jsonDecode distinguishes int from double; JSONValue
    /// stores Double, so an API sending `1.0` is treated as int here while
    /// Dart would see a double. No known field in the ported subset depends
    /// on that distinction except `count_comment` (see _publicRaw).
    var isIntLike: Bool {
        if case .number(let value) = self {
            return value.isFinite && value == value.rounded()
        }
        return false
    }

    var intValue: Int? {
        if case .number(let value) = self, value.isFinite,
           value >= -9.0e15, value <= 9.0e15 {
            return Int(value)
        }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}

/// True when the regex matches the entire string (Dart RegExp anchored
/// with ^...$ behaves the same for the patterns used here).
func xmlyFullMatch(_ value: String, pattern: String) -> Bool {
    guard let range = value.range(of: pattern, options: .regularExpression) else {
        return false
    }
    return range == value.startIndex..<value.endIndex
}

/// Upstream `xmlyMap`: non-map values become an empty map.
func xmlyMap(_ value: JSONValue?) -> [String: JSONValue] {
    if case .object(let map)? = value { return map }
    return [:]
}

/// Upstream `_text`: null -> "", anything else -> Dart `toString()`.
func xmlyText(_ value: JSONValue?) -> String {
    guard let value else { return "" }
    switch value {
    case .null: return ""
    case .string(let text): return text
    case .bool(let flag): return flag ? "true" : "false"
    case .number(let number):
        // Dart: int prints bare ("3"); double prints like "3.0" / "3.14".
        // JSONValue cannot tell the two apart (see UNCERTAIN note 2), so
        // integral values print bare like Dart ints.
        if number.isFinite && number == number.rounded() && abs(number) < 9.0e15 {
            return String(Int64(number))
        }
        return String(number)
    case .array, .object:
        // Dart Map/List toString is not JSON; no ported field relies on it.
        return ""
    }
}

/// Upstream `_count`: finite num >= 0 -> toInt() (truncation), else 0.
func xmlyCount(_ value: JSONValue?) -> Int {
    if case .number(let number)? = value, number.isFinite, number >= 0 {
        return Int(number)
    }
    return 0
}

/// Upstream `_flag`: bool -> itself, anything else -> nil.
func xmlyFlag(_ value: JSONValue?) -> Bool? {
    if case .bool(let flag)? = value { return flag }
    return nil
}

/// Upstream `xmlyPositive`: int > 0, or an all-digits string that parses
/// to an int > 0; anything else -> nil.
func xmlyPositive(_ value: JSONValue?) -> Int? {
    guard let value else { return nil }
    switch value {
    case .number:
        // Dart checks `value is int` first; a double like 3.0 falls through
        // to the string check and fails, yielding nil.
        // UNCERTAIN: JSONValue cannot tell 3 from 3.0 (see isIntLike note).
        guard value.isIntLike, let number = value.intValue, number > 0
        else { return nil }
        return number
    case .string(let text):
        guard !text.isEmpty,
              text.allSatisfy({ $0.isNumber && $0.isASCII }),
              let number = Int(text), number > 0
        else { return nil }
        return number
    default:
        return nil
    }
}

// MARK: - Cover URL selection (upstream `_cover`)

/// Upstream `_cover`: first usable cover URL among the known keys.
/// Strings with control/space characters or > 16384 chars are skipped,
/// protocol-relative URLs gain `https:`, only http/https with a non-empty
/// host and no userInfo qualify, and http on xmcdn.com is upgraded to https.
func xmlyCoverURL(_ raw: [String: JSONValue]) -> URL? {
    for key in ["coverLarge", "coverMiddle", "coverSmall", "cover_path",
                "album_cover_path", "cover_url", "albumImage"] {
        guard case .string(let value)? = raw[key],
              value.count <= 16384,
              value.range(of: "[\\x00-\\x20]", options: .regularExpression) == nil
        else { continue }
        let text = value.hasPrefix("//") ? "https:" + value : value
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil
        else { continue }
        if scheme == "http" && (host == "xmcdn.com" || host.hasSuffix(".xmcdn.com")) {
            components.scheme = "https"
        }
        if let url = components.url { return url }
    }
    return nil
}

// MARK: - _publicRaw

/// Upstream `_publicRaw`: the whitelisted, credential-free view of a raw API
/// map that Album/Track keep in `raw`. Only String / bool / finite num
/// values survive, plus the special-cased uid / count_comment / avatarPath /
/// userInfo.nickname entries.
func xmlyPublicRaw(_ raw: [String: JSONValue]) -> [String: JSONValue] {
    let keys = [
        "id", "trackId", "albumId", "album_id", "title", "nickname",
        "albumTitle", "album_title", "duration", "orderNo", "orderNum",
        "order_no", "episode", "sequence", "index", "officialPosition",
        "isPaid", "is_paid", "isAuthorized", "is_authorized", "canDownload",
        "isDownloadable", "is_free", "sample_duration", "isNoCopyright",
        "intro", "coverLarge", "coverMiddle", "coverSmall", "cover_path",
        "album_cover_path", "cover_url", "albumImage", "tracks", "totalCount",
        "isRecordDesc", "likes", "play", "vipType", "total", "year", "date",
    ]
    var result: [String: JSONValue] = [:]
    for key in keys {
        guard let value = raw[key] else { continue }
        switch value {
        case .string, .bool:
            result[key] = value
        case .number(let number) where number.isFinite:
            result[key] = value
        default:
            break
        }
    }
    if let uid = xmlyPositive(raw["uid"]) {
        result["uid"] = .number(Double(uid))
    }
    // Dart requires `count_comment is int`; see the isIntLike uncertainty.
    if case .number(let comments)? = raw["count_comment"],
       comments >= 0, comments == comments.rounded() {
        result["count_comment"] = raw["count_comment"]
    }
    if case .string = raw["avatarPath"], let avatarPath = raw["avatarPath"] {
        // Dart validates avatarPath through _cover and additionally rejects
        // query/fragment and non-standard ports.
        if let avatar = xmlyCoverURL(["coverSmall": avatarPath]),
           let components = URLComponents(url: avatar, resolvingAgainstBaseURL: false),
           components.query == nil, components.fragment == nil,
           components.port == nil || components.port == 80 || components.port == 443 {
            result["avatarPath"] = .string(avatar.absoluteString)
        }
    }
    if case .string(let nickname)? = xmlyMap(raw["userInfo"])["nickname"] {
        result["userInfo"] = .object(["nickname": .string(nickname)])
    }
    return result
}

// MARK: - Credentials

/// Upstream `Credentials`: a validated `uid&token` pair plus the device ID
/// of the original (Lite) app installation.
struct Credentials: Codable, Equatable {
    let token: String
    let deviceId: String

    /// Validating initializer, equivalent to the Dart constructor: the token
    /// is trimmed and a leading "1&_token=" prefix is stripped; deviceId is
    /// trimmed. Throws XmlyException(invalid_credentials) like upstream.
    init(token: String, deviceId: String) throws {
        var cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("1&_token=") {
            cleaned = String(cleaned.dropFirst("1&_token=".count))
        }
        let cleanedDevice = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard xmlyFullMatch(cleaned, pattern: #"^[1-9][0-9]{0,19}&[A-Za-z0-9._~+/=\-]{1,8192}$"#)
        else {
            throw XmlyException(code: "invalid_credentials",
                                message: "账号凭据必须是数字 UID 与登录令牌",
                                definitive: true)
        }
        guard xmlyFullMatch(cleanedDevice, pattern: #"^[A-Za-z0-9_.:\-]{1,128}$"#)
        else {
            throw XmlyException(code: "invalid_credentials",
                                message: "请填写原设备 ID",
                                definitive: true)
        }
        self.token = cleaned
        self.deviceId = cleanedDevice
    }

    var uid: String { token.split(separator: "&", maxSplits: 1).first.map(String.init) ?? "" }

    /// sha256("uid|deviceId") hex (upstream `identity`).
    var identity: String { XmlyCrypto.sha256Hex("\(uid)|\(deviceId)") }

    /// sha256("token|android&deviceId&3.4.10") hex (upstream `cacheIdentity`).
    var cacheIdentity: String {
        XmlyCrypto.sha256Hex("\(token)|android&\(deviceId)&3.4.10")
    }

    var cookie: String {
        "1&_token=\(token); 1&_device=android&\(deviceId)&3.4.10; "
            + "channel=and-f5; impl=com.ximalaya.ting.lite; appid=1463"
    }

    /// Upstream `Credentials.parse`: accepts a JSON string / raw cookie
    /// string / map, unwraps `xmly` then `config` sub-maps, reads
    /// headers.cookie, and extracts `1&_token` / `1&_device` from cookie
    /// text with the upstream regex (conflicting duplicates are an error).
    static func parse(_ input: JSONValue) throws -> Credentials {
        var value = input
        if case .string(let text) = value {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") {
                guard let data = trimmed.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode(JSONValue.self, from: data)
                else {
                    throw XmlyException(code: "invalid_credentials",
                                        message: "登录信息 JSON 格式错误",
                                        definitive: true)
                }
                value = decoded
            } else {
                value = .object(["cookie": .string(text)])
            }
        }
        guard case .object(var map) = value else {
            throw XmlyException(code: "invalid_credentials",
                                message: "登录信息格式错误",
                                definitive: true)
        }
        if let nested = map["xmly"]?.objectValue { map = nested }
        if let nested = map["config"]?.objectValue { map = nested }
        let headers = xmlyMap(map["headers"])
        let cookieValue = headers["cookie"] ?? headers["Cookie"] ?? map["cookie"]
        var token = map["token"]
        var device = map["device_id"] ?? map["deviceId"]
        if let cookie = cookieValue?.stringValue {
            var parts: [String: String] = [:]
            let pattern = #"(?:^|[;:\s"'`])1&_(token|device)\s*=\s*([^;\s"'`\\,]+)"#
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(cookie.startIndex..., in: cookie)
                for match in regex.matches(in: cookie, range: range) {
                    guard let keyRange = Range(match.range(at: 1), in: cookie),
                          let valueRange = Range(match.range(at: 2), in: cookie)
                    else { continue }
                    let key = "1&_" + String(cookie[keyRange])
                    let field = String(cookie[valueRange])
                    if let existing = parts[key], existing != field {
                        throw XmlyException(
                            code: "invalid_credentials",
                            message: "包含多组登录信息，请只保留一个账号的 Cookie",
                            definitive: true)
                    }
                    parts[key] = field
                }
            }
            if token == nil, let found = parts["1&_token"] { token = .string(found) }
            let fields = (parts["1&_device"] ?? "").split(separator: "&", omittingEmptySubsequences: false)
            if device == nil, fields.count > 1 { device = .string(String(fields[1])) }
        }
        guard let tokenText = token?.stringValue,
              let deviceText = device?.stringValue
        else {
            throw XmlyException(code: "invalid_credentials",
                                message: "缺少账号令牌或原设备 ID",
                                definitive: true)
        }
        return try Credentials(token: tokenText, deviceId: deviceText)
    }

    // Codable == upstream toJson()/parse shape: {"token", "device_id"}.
    private enum CodingKeys: String, CodingKey { case token, device_id }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let token = try container.decode(String.self, forKey: .token)
        let device = try container.decode(String.self, forKey: .device_id)
        do {
            self = try Credentials(token: token, deviceId: device)
        } catch {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath,
                                      debugDescription: String(describing: error)))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(token, forKey: .token)
        try container.encode(deviceId, forKey: .device_id)
    }
}

// MARK: - Album

struct Album: Codable, Identifiable, Equatable {
    let id: String
    var title: String
    var artist: String
    var intro: String
    var coverUrl: URL?
    var total: Int
    /// Whitelisted raw fields (upstream `_publicRaw` output).
    var raw: [String: JSONValue]

    init(id: String, title: String = "", artist: String = "", intro: String = "",
         coverUrl: URL? = nil, total: Int = 0, raw: [String: JSONValue] = [:]) throws {
        self.id = try xmlyIdentifier(id)
        self.title = title
        self.artist = artist
        self.intro = intro
        self.coverUrl = coverUrl
        self.total = total
        self.raw = xmlyPublicRaw(raw)
    }

    var anchorUid: String? { xmlyPositive(raw["uid"]).map(String.init) }

    var anchorAvatarUrl: URL? {
        if case .string(let avatar)? = raw["avatarPath"] { return URL(string: avatar) }
        return nil
    }

    /// Upstream `Album.fromApi`.
    init(fromApi value: [String: JSONValue]) throws {
        try self.init(
            id: xmlyText(value["albumId"] ?? value["id"]),
            title: xmlyText(value["title"]),
            artist: xmlyText(value["nickname"] ?? xmlyMap(value["userInfo"])["nickname"]),
            intro: xmlyText(value["intro"]),
            coverUrl: xmlyCoverURL(value),
            total: xmlyCount(value["tracks"] ?? value["totalCount"] ?? value["total"]),
            raw: value)
    }

    // Codable == upstream toJson()/fromJson() shape:
    // {id, title, artist, intro, cover_url, total, raw}; fromJson re-runs the
    // cover selection over the persisted map (which carries cover_url, not
    // one of the _cover keys — upstream behaves the same way, so a persisted
    // album only regains a cover if `raw` still holds a cover key).
    private enum CodingKeys: String, CodingKey {
        case id, title, artist, intro, cover_url, total, raw
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let raw = try container.decodeIfPresent([String: JSONValue].self, forKey: .raw) ?? [:]
        var persisted: [String: JSONValue] = raw
        if let cover = try container.decodeIfPresent(String.self, forKey: .cover_url) {
            persisted["cover_url"] = .string(cover)
        }
        do {
            try self.init(
                id: id,
                title: try container.decodeIfPresent(String.self, forKey: .title) ?? "",
                artist: try container.decodeIfPresent(String.self, forKey: .artist) ?? "",
                intro: try container.decodeIfPresent(String.self, forKey: .intro) ?? "",
                coverUrl: xmlyCoverURL(persisted),
                total: xmlyCount(try container.decodeIfPresent(JSONValue.self, forKey: .total)),
                raw: raw)
        } catch {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath,
                                      debugDescription: String(describing: error)))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(artist, forKey: .artist)
        try container.encode(intro, forKey: .intro)
        try container.encodeIfPresent(coverUrl?.absoluteString, forKey: .cover_url)
        try container.encode(total, forKey: .total)
        try container.encode(raw, forKey: .raw)
    }
}

// MARK: - Track

struct Track: Codable, Identifiable, Equatable {
    /// Stored with the "xmly:" prefix, exactly like upstream.
    let id: String
    var title: String
    var artist: String
    var album: String
    var albumId: String
    var duration: Double
    var orderNo: Int?
    var episode: Int?
    var isPaid: Bool?
    var isAuthorized: Bool?
    var coverUrl: URL?
    var intro: String
    var raw: [String: JSONValue]

    init(id: String, title: String = "", artist: String = "", album: String = "",
         albumId: String = "", duration: Double = 0, orderNo: Int? = nil,
         episode: Int? = nil, isPaid: Bool? = nil, isAuthorized: Bool? = nil,
         coverUrl: URL? = nil, intro: String = "",
         raw: [String: JSONValue] = [:]) throws {
        self.id = "xmly:" + (try xmlyIdentifier(id))
        self.title = title
        self.artist = artist
        self.album = album
        self.albumId = albumId.isEmpty ? "" : try xmlyIdentifier(albumId)
        self.duration = duration.isFinite && duration >= 0 ? duration : 0
        self.orderNo = orderNo
        self.episode = episode
        self.isPaid = isPaid
        self.isAuthorized = isAuthorized
        self.coverUrl = coverUrl
        self.intro = intro
        self.raw = xmlyPublicRaw(raw)
    }

    /// Bare numeric ID (upstream `number`).
    var number: String { String(id.dropFirst("xmly:".count)) }

    var likes: Int? {
        // Dart: `value is int && value >= 0`; see isIntLike uncertainty.
        if case .number(let value)? = raw["likes"], value >= 0, value == value.rounded() {
            return Int(value)
        }
        return nil
    }

    var officialPosition: Int? { xmlyPositive(raw["officialPosition"]) }

    /// Upstream `Track.fromApi`, including its raw-map amendments:
    /// playtimes -> play, createdAt -> date, position -> officialPosition,
    /// and the is_authorized fallback mirrored into raw as isAuthorized.
    init(fromApi value: [String: JSONValue], album: Album? = nil, position: Int? = nil) throws {
        let durationValue = value["duration"]
        let playtimes = value["playtimes"] ?? value["count_play"]
        let createdAt = value["createdAt"] ?? value["created_at"]
        let authorized = xmlyFlag(value["isAuthorized"] ?? value["is_authorized"])
        var raw = value
        if value["isAuthorized"] == nil, let authorized {
            raw["isAuthorized"] = .bool(authorized)
        }
        if value["play"] == nil, let playtimes, playtimes.isIntLike,
           let play = playtimes.intValue, play >= 0 {
            raw["play"] = playtimes
        }
        if value["date"] == nil, let createdAt, createdAt.isIntLike,
           let stamp = createdAt.intValue, stamp > 0 {
            raw["date"] = createdAt
        }
        if let position { raw["officialPosition"] = .number(Double(position)) }
        try self.init(
            id: xmlyText(value["trackId"] ?? value["id"]),
            title: xmlyText(value["title"]),
            artist: xmlyText(value["nickname"]
                             ?? xmlyMap(value["userInfo"])["nickname"]
                             ?? album.map { JSONValue.string($0.artist) }),
            album: xmlyText(value["album_title"] ?? value["albumTitle"]
                            ?? album.map { JSONValue.string($0.title) }),
            albumId: xmlyText(value["album_id"] ?? value["albumId"]
                              ?? album.map { JSONValue.string($0.id) }),
            duration: durationValue?.doubleValue ?? 0,
            orderNo: position
                ?? xmlyPositive(value["orderNo"])
                ?? xmlyPositive(value["orderNum"]),
            episode: xmlyPositive(value["episode"]),
            isPaid: xmlyFlag(value["is_paid"] ?? value["isPaid"]),
            isAuthorized: authorized,
            coverUrl: xmlyCoverURL(value) ?? album?.coverUrl,
            intro: xmlyText(value["intro"]),
            raw: raw)
    }

    // Codable == upstream toJson()/fromJson() shape:
    // {id, title, artist, album, album_id, duration, order_no, episode,
    //  is_paid, is_authorized, cover_url, intro, raw}.
    private enum CodingKeys: String, CodingKey {
        case id, title, artist, album, album_id, duration, order_no, episode
        case is_paid, is_authorized, cover_url, intro, raw
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent([String: JSONValue].self, forKey: .raw) ?? [:]
        var persisted: [String: JSONValue] = raw
        if let cover = try container.decodeIfPresent(String.self, forKey: .cover_url) {
            persisted["cover_url"] = .string(cover)
        }
        do {
            try self.init(
                id: try container.decode(String.self, forKey: .id),
                title: try container.decodeIfPresent(String.self, forKey: .title) ?? "",
                artist: try container.decodeIfPresent(String.self, forKey: .artist) ?? "",
                album: try container.decodeIfPresent(String.self, forKey: .album) ?? "",
                albumId: try container.decodeIfPresent(String.self, forKey: .album_id) ?? "",
                duration: try container.decodeIfPresent(Double.self, forKey: .duration) ?? 0,
                orderNo: xmlyPositive(try container.decodeIfPresent(JSONValue.self, forKey: .order_no)),
                episode: xmlyPositive(try container.decodeIfPresent(JSONValue.self, forKey: .episode)),
                isPaid: xmlyFlag(try container.decodeIfPresent(JSONValue.self, forKey: .is_paid)),
                isAuthorized: xmlyFlag(try container.decodeIfPresent(JSONValue.self, forKey: .is_authorized)),
                coverUrl: xmlyCoverURL(persisted),
                intro: try container.decodeIfPresent(String.self, forKey: .intro) ?? "",
                raw: raw)
        } catch {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath,
                                      debugDescription: String(describing: error)))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(artist, forKey: .artist)
        try container.encode(album, forKey: .album)
        try container.encode(albumId, forKey: .album_id)
        try container.encode(duration, forKey: .duration)
        try container.encodeIfPresent(orderNo, forKey: .order_no)
        try container.encodeIfPresent(episode, forKey: .episode)
        try container.encodeIfPresent(isPaid, forKey: .is_paid)
        try container.encodeIfPresent(isAuthorized, forKey: .is_authorized)
        try container.encodeIfPresent(coverUrl?.absoluteString, forKey: .cover_url)
        try container.encode(intro, forKey: .intro)
        try container.encode(raw, forKey: .raw)
    }
}

// MARK: - AnchorSearchResult

struct AnchorSearchResult: Codable, Identifiable, Equatable {
    let uid: String
    var nickname: String
    var avatarUrl: URL?
    var tracksCount: Int?
    var followersCount: Int?
    var albumsCount: Int?
    var description: String
    var isVerified: Bool

    var id: String { uid }

    init(uid: String, nickname: String, avatarUrl: URL? = nil,
         tracksCount: Int? = nil, followersCount: Int? = nil,
         albumsCount: Int? = nil, description: String = "",
         isVerified: Bool = false) throws {
        self.uid = try xmlyIdentifier(uid)
        self.nickname = nickname
        self.avatarUrl = avatarUrl
        self.tracksCount = tracksCount
        self.followersCount = followersCount
        self.albumsCount = albumsCount
        self.description = description
        self.isVerified = isVerified
    }

    /// Upstream `AnchorSearchResult.fromApi`. Its local `count` helper maps
    /// finite num >= 0 to an int and everything else to nil (unlike _count,
    /// which defaults to 0).
    init(fromApi value: [String: JSONValue]) throws {
        func count(_ raw: JSONValue?) -> Int? {
            if case .number(let number)? = raw, number.isFinite, number >= 0 {
                return Int(number)
            }
            return nil
        }
        try self.init(
            uid: xmlyText(value["uid"]),
            nickname: xmlyText(value["nickname"]),
            avatarUrl: xmlyCoverURL(["coverSmall": value["smallPic"] ?? .null]),
            tracksCount: count(value["tracks_counts"]),
            followersCount: count(value["followers_counts"]),
            albumsCount: count(value["album_counts"]),
            description: xmlyText(value["description"] ?? value["personDescribe"]),
            isVerified: value["isVerified"] == .bool(true))
    }
}

// MARK: - SearchPage / AlbumPage

/// Upstream `SearchPage` (plain value type; totals are per-section counts).
struct SearchPage: Codable, Equatable {
    var tracks: [Track] = []
    var albums: [Album] = []
    var anchors: [AnchorSearchResult] = []
    var totals: [String: Int] = [:]
    var page: Int
    var pageSize: Int
    var total: Int
    var totalPages: Int? = nil
    var kind: String
}

/// Upstream `AlbumPage`.
struct AlbumPage: Codable, Equatable {
    var album: Album
    var tracks: [Track]
    var page: Int
    var pageSize: Int
    var total: Int
    var ascending: Bool
}

// MARK: - ResolvedAudio

/// Upstream `ResolvedAudio`. In Dart this is a mutable holder whose
/// `rememberFinalUri` lets the verified final (post-redirect) URI tighten
/// the expiry deadline; the disk-cache lease machinery around it is dropped
/// in this rewrite, so the two callbacks are optional closures.
final class ResolvedAudio {
    private(set) var uri: URL
    var headers: [String: String]
    var requiresReward: Bool
    var track: Track
    var actualQuality: String
    var accountIdentity: String
    private(set) var expiresAt: Date?
    /// Returns the (possibly tightened) deadline for a validated final URI.
    var cacheFinalUri: (URL) -> Date?
    var invalidateCachedUri: () -> Void

    init(uri: URL, headers: [String: String] = [:], requiresReward: Bool,
         track: Track, actualQuality: String, accountIdentity: String,
         expiresAt: Date?,
         cacheFinalUri: @escaping (URL) -> Date? = { _ in nil },
         invalidateCachedUri: @escaping () -> Void = {}) {
        self.uri = uri
        self.headers = headers
        self.requiresReward = requiresReward
        self.track = track
        self.actualQuality = actualQuality
        self.accountIdentity = accountIdentity
        self.expiresAt = expiresAt
        self.cacheFinalUri = cacheFinalUri
        self.invalidateCachedUri = invalidateCachedUri
    }

    /// Upstream `rememberFinalUri`: adopt the final URI and keep whichever
    /// deadline (existing or cache-derived) is earlier.
    func rememberFinalUri(_ finalUri: URL) {
        let deadline = cacheFinalUri(finalUri)
        uri = finalUri
        if let deadline, expiresAt == nil || deadline < expiresAt! {
            expiresAt = deadline
        }
    }
}

// MARK: - Home / library models (batch 5, upstream xmly_experience.dart)
//
// Plain value types mirroring the Dart classes in xmly_experience.dart.
// API parsing lives in XmlyExperience.swift, like upstream (the Dart
// classes are dumb holders; parsing happens in the service).

/// Upstream `HomeChannel` (a lite-app home sub-page).
struct HomeChannel: Codable, Equatable {
    let pageId: Int
    let categoryId: Int?
    let title: String
}

/// Upstream `HomeTab`.
struct HomeTab: Codable, Equatable {
    let tabId: Int
    let title: String
}

/// Upstream `HomeAlbumStats`.
struct HomeAlbumStats: Codable, Equatable {
    var score: Double? = nil
    var playCount: Int? = nil
    var subscribeCount: Int? = nil
    var finished: Bool = false
}

/// Upstream `HomeSection`.
struct HomeSection: Codable, Equatable {
    var title: String
    var albums: [Album]
    var isRanking: Bool = false
    var moreCategoryId: Int? = nil
    var stats: [String: HomeAlbumStats] = [:]
}

/// Upstream `HomeContent`.
struct HomeContent: Codable, Equatable {
    var sections: [HomeSection]
    var tabs: [HomeTab] = []
}

/// Upstream `SubscriptionItem`.
struct SubscriptionItem: Codable, Equatable {
    let album: Album
    let latestTitle: String
    let unreadCount: Int
    /// Milliseconds since epoch (upstream `_time` output).
    let updatedAt: Int
}

/// Upstream `SubscriptionPage`.
struct SubscriptionPage: Equatable {
    var items: [SubscriptionItem]
    var hasMore: Bool
}

/// Upstream `FavoritePage`.
struct FavoritePage: Equatable {
    var items: [Track]
    var hasMore: Bool
}

// MARK: - Discovery models (batch 5, upstream xmly_discovery.dart)
//
// Value types from xmly_discovery.dart; their `fromApi` factories and the
// selection-graph helpers live in XmlyDiscovery.swift next to the parsing
// helpers they use (upstream keeps them in the same file as the service).

/// Upstream `DiscoveryPageResult<T>`.
struct DiscoveryPageResult<Item> {
    var items: [Item]
    var page: Int
    var pageSize: Int
    var total: Int
    var maxPage: Int { total == 0 ? 1 : (total + pageSize - 1) / pageSize }
    var hasMore: Bool { page < maxPage }
}

/// Upstream `CategoryChannel`.
struct CategoryChannel: Equatable {
    let channelId: Int
    let title: String
    let relationMetadataValueId: Int
    var coverUrl: URL? = nil
}

/// Upstream `CategoryGroup`.
struct CategoryGroup: Equatable {
    let id: Int
    let title: String
    var channels: [CategoryChannel]
}

/// Upstream `CategoryDimension`.
struct CategoryDimension: Equatable {
    let id: Int
    let title: String
    var values: [CategoryValue]
}

/// Upstream `CategoryValue`.
struct CategoryValue: Equatable {
    let id: Int
    let title: String
    var dimensions: [CategoryDimension]
}

/// Upstream `CategoryChannelInfo` (selection helpers in XmlyDiscovery.swift).
struct CategoryChannelInfo: Equatable {
    let channel: CategoryChannel
    var dimensions: [CategoryDimension]
}

// MARK: - Rank models (batch 29, upstream xmly_discovery.dart)
//
// Value types from xmly_discovery.dart; their `fromApi` factories live
// in XmlyDiscovery.swift next to the other discovery factories.

/// Upstream `RankTab`: one tab inside a ranking category.
struct RankTab: Equatable {
    let id: Int
    let rankingId: Int
    let title: String
}

/// Upstream `RankCategory`: one ranking category with its tabs,
/// ordered by `position` (upstream `_positioned`).
struct RankCategory: Equatable {
    let id: Int
    let title: String
    var tabs: [RankTab]
}

/// Upstream `RankBlock`: one ranked block inside a ranking.
/// `contentType` 2 = albums, 3 = anchors; any other type carries no
/// rows. `positions` maps album/anchor id -> rank (1-based).
struct RankBlock: Equatable {
    let rankingId: Int
    let title: String
    let contentType: Int
    var albums: [Album]
    var anchors: [AnchorProfile]
    var stats: [String: HomeAlbumStats]
    var positions: [String: Int]
}

// MARK: - Browse models (batch 5, upstream xmly_browse.dart)

/// Upstream `BrowseCategory`.
struct BrowseCategory: Equatable {
    let id: Int
    let title: String
}

/// Upstream `BrowseAlbumPage`.
struct BrowseAlbumPage: Equatable {
    var section: HomeSection
    var page: Int
    var total: Int
    var hasMore: Bool
}

// MARK: - History models (batch 5, upstream xmly_history.dart)

/// One normalized history entry: the Swift shape of the map upstream
/// `XmlyHistory.normalize` returns (`track_id` is "xmly:"-prefixed,
/// `position`/`duration` are seconds, `updated_at` is epoch seconds).
struct HistoryRecord: Codable, Equatable {
    let trackId: String
    let albumId: String
    var position: Double
    var duration: Double
    var title: String
    var albumTitle: String
    var coverUrl: URL? = nil
    var updatedAt: Double

    /// Bare numeric track ID (drops the "xmly:" prefix).
    var trackNumber: String { String(trackId.dropFirst("xmly:".count)) }
}

/// Upstream `XmlyHistory.list` result map, as a value type.
struct HistoryListPage: Equatable {
    var items: [HistoryRecord]
    var page: Int
    var pageSize: Int
    var total: Int
}

// MARK: - Catalogue location hint (batch 5, upstream xmly_discovery.dart)
//
// Upstream defines `CatalogueLocationHint` in xmly_discovery.dart (the
// batch brief attributed it to xmly_catalogue.dart, which actually holds
// episode-number selection helpers — deferred). The factory lives in
// XmlyHistory.swift alongside `locateTrack`, per the batch layout.

/// Upstream `CatalogueLocationHint`.
struct CatalogueLocationHint: Equatable {
    let albumId: String
    let trackId: String
    let page: Int
    let pageSize: Int
    let sort: Int
    let indexInList: Int
    var absoluteOffset: Int { (page - 1) * pageSize + indexInList }
}

// MARK: - Comments (phase 2, upstream xmly_comments.dart)
//
// Plain data shapes only; the strict API validation/parsing lives in
// XmlyComments.swift, mirroring upstream (whose fromApi factories sit in
// the API file, not the models file). `createdAt` is the upstream
// pre-formatted "yyyy-MM-dd HH:mm" string, exactly as upstream stores it.

struct TrackComment: Identifiable, Equatable {
    let id: String
    var uid: String = ""
    var author: String
    var content: String
    var createdAt: String
    var likes: Int
    var replyCount: Int
    var parentAuthor: String = ""
    var avatarUrl: URL? = nil
    var liked: Bool = false

    /// Upstream `withLike`: flips the flag and adjusts the counter by the
    /// delta, clamped to 0...Int32.max.
    func withLiked(_ value: Bool) -> TrackComment {
        var copy = self
        copy.likes = min(Int(Int32.max),
                         max(0, likes + (value == liked ? 0 : value ? 1 : -1)))
        copy.liked = value
        return copy
    }
}

struct TrackCommentPage {
    let comments: [TrackComment]
    let total: Int
    let hasMore: Bool
}

struct AlbumReviewBadge: Equatable {
    let icon: URL
    var darkIcon: URL? = nil
    let label: String
    let aspectRatio: Double
}

struct AlbumReviewReply: Identifiable, Equatable {
    let id: String
    let commentId: String
    var uid: String = ""
    var author: String
    var content: String
    var createdAt: String
    var avatarUrl: URL? = nil
    var parentReplyId: String = ""
    var parentReplyNickName: String = ""
    var likes: Int? = nil
    var region: String = ""
    var badges: [AlbumReviewBadge] = []
}

struct AlbumReview: Identifiable, Equatable {
    let id: String
    var uid: String = ""
    var author: String
    var content: String
    var createdAt: String
    var replyCount: Int
    var avatarUrl: URL? = nil
    var likes: Int? = nil
    var region: String = ""
    var highQuality: Bool = false
    var badges: [AlbumReviewBadge] = []
    var previewReply: AlbumReviewReply? = nil
}

struct AlbumReviewPage {
    let comments: [AlbumReview]
    let page: Int
    let pageSize: Int
    let maxPageId: Int
    let total: Int
    var albumScore: Double? = nil
    var allCommentsCount: Int? = nil
    var albumValidScoreNum: Int? = nil
    var recommendationScore: Double? = nil
    var recommendationLabel: String = ""
    var recommendationCount: Int? = nil
    var recommendedRatio: Double? = nil
    var neutralRatio: Double? = nil
    var notRecommendedRatio: Double? = nil

    var hasMore: Bool { page < maxPageId }
}

struct AlbumReviewRepliesPage {
    let root: AlbumReview?
    let replies: [AlbumReviewReply]
    let page: Int
    let pageSize: Int
    let maxPageId: Int
    let total: Int

    var hasMore: Bool { page < maxPageId }
}

// MARK: - Anchor (phase 2, upstream xmly_anchor.dart)
//
// Same split as comments: data shapes here, parsing/validation in
// XmlyAnchor.swift (upstream keeps both in the API file too).

struct AnchorProfile: Identifiable, Codable, Equatable {
    let uid: String
    var nickname: String
    var avatar: URL? = nil
    var background: URL? = nil
    var intro: String = ""
    var verification: String = ""
    var verified: Bool = false
    var level: Int? = nil
    var location: String = ""
    var fans: Int? = nil
    var following: Int? = nil
    var albums: Int? = nil
    var tracks: Int? = nil

    var id: String { uid }
}

struct AnchorAlbum {
    let album: Album
    var playCount: Int? = nil
    var createdAt: Date? = nil
}

struct AnchorContentPage<Item> {
    let items: [Item]
    let page: Int
    let hasMore: Bool
    var pageSize: Int = 20
    var total: Int? = nil
    var reportedTotal: Int? = nil
}

// MARK: - UNCERTAIN fields summary
//
// 1. int-vs-double distinction: Dart's jsonDecode yields `int` for integral
//    JSON numbers and `double` otherwise, and several helpers branch on
//    `is int` (xmlyPositive, _publicRaw's count_comment, Track.likes,
//    Track.fromApi's play/date amendments). JSONValue stores Double, so
//    `isIntLike` (integral value) is used as the approximation; a payload
//    that literally sends `3.0` for one of those fields would diverge.
// 2. xmlyText for numbers: Dart int/double toString ("3", "3.0", "3.14") is
//    approximated; exotic doubles (scientific notation thresholds) may print
//    differently. Only used for IDs/titles in practice, which arrive as
//    strings or ints.
// 3. Credentials.parse cookie regex: NSRegularExpression (ICU) vs Dart's
//    ECMAScript-style RegExp — character-class semantics for the negated
//    value class should match for real cookie text, but pathological quotes /
//    backticks could tokenise differently.
// 4. Album/Track persisted decoding: upstream fromJson re-runs `_cover` over
//    the persisted map, whose cover lives under `cover_url` (not a _cover
//    key), so a reloaded album/track typically loses its cover unless `raw`
//    kept one. Reproduced as-is (cover_url is fed into the same selection);
//    if upstream intended otherwise this matches the bug, not the intent.
