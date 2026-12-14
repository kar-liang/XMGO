import Foundation

/// Network core ported from upstream `lib/api/xmly_client.dart`
/// (juzinailao/XMGO @ 3a28338, AGPL-3.0-or-later), core subset only:
///
/// Ported:
/// - `request` / `_attempt`: endpoint whitelist (subset below), request
///   headers (Cookie when authenticated, `x-tk` = XmlyCrypto.freshTicket on
///   signed requests, Lite UA on the album-overview endpoint), 2 MiB
///   response cap, no redirect following, HTTP/API error mapping, and the
///   read-only retry loop with rate-limit cooldowns and exponential backoff.
/// - `search` / `searchAlbum`, `albumOverview` / `album` (catalogue paging
///   including the sparse-page recursive resolution), `track()` (baseInfo
///   signed+encrypted when logged in, anonymous `/mobile/track` otherwise),
///   and a simplified `resolve()`.
///
/// Deliberately NOT ported (dropped with the free-quota system or deferred):
/// - `_activity` / `queryQuota` / `debitSeconds` / `cachedPrepaidAudio`,
///   the prepaid-lease URL disk cache (`attachUrlCache` and friends) and
///   all quota branches inside `_resolveOnce`. Consequence: a paid track
///   that is not yet authorized goes straight to the pay endpoint (the user
///   holds a membership), instead of consulting a listening-time balance.
/// - `withBalanceChange`, `withReadPolicy` zone machinery and
///   `externallyRetried` (no callers in this subset; read retries are
///   internal to `request`).
/// - `fetchManuscript` (ported in batch 7, dropped again in batch 11
///   by user decision), library mutations (favourite/like/
///   subscribe — phase 2), and the HttpLog diagnostics/fingerprint plumbing
///   (paid-authorization failures surface the original error, without the
///   diagnostic field dump).
/// - The audiopay media probe inside `_resolvedAudio` (Range-request
///   redirect chasing and audio-signature sniffing): resolved URLs are
///   returned directly and the in-memory cache marks them verified on
///   success. The cache is memory-only, keyed "trackId:quality", capped at
///   512 entries, with expiry derived from URL query parameters exactly
///   like upstream `_urlDeadline`.
///
/// Simplifications to be aware of:
/// - No resolve lock: upstream serialised `resolve` with a Lock; callers
///   here are expected to await resolves serially for now.
/// - The client is not thread-safe beyond that; use one client per account
///   context like upstream.
///
/// Credentials are injected through `CredentialsProvider`; batch 2 shipped
/// the anonymous/static providers, batch 3 added the Keychain-backed
/// AccountStore (AccountStore.swift) as the live provider, with the
/// anonymous provider retained for logged-out browsing. Batch 3 also added
/// `userProfile` (upstream XmlyProfile) and its whitelist entry.
///
/// Batch 5 (content services: XmlyExperience / XmlyDiscovery / XmlyHistory)
/// extended the whitelist with exactly the upstream `_endpoint` entries
/// those services use (lite index, subscription rank, user-likes, the five
/// library-mutation POSTs, skip-segment, the PC metadata/rank/play paths,
/// the web category/rank paths, and the two nyx history endpoints), taught
/// `attempt` the collector origin's `Accept: */*` + Lite UA headers, and
/// added upstream's library-mutation response-code semantics (a missing
/// `ret` is NOT defaulted to success for mutations, and the
/// already-applied codes 111/-1/791 count as success). No existing method
/// signature changed; no previously allowed endpoint was removed.
///
/// Phase 2 batch 1 (XmlyComments / XmlyAnchor) added ONLY new whitelist
/// entries, again exactly the upstream `_endpoint` rows those services
/// use: the comment list / album-review / review-reply stamped GETs, the
/// comment create + like POSTs and the stamped comment-delete POST, the
/// artist homepage/album stamped GETs, `/fans/follow` (POST whitelist +
/// signed-allowed set + library-mutation response semantics, all three
/// exactly as upstream), the web revision rows for track/album simple,
/// comment replies, user basic/pub/following, the PC user/pub row, and
/// the welfare anchor-tracks GET. No existing entry or check changed.

// MARK: - Credentials injection

protocol CredentialsProvider {
    func currentCredentials() -> Credentials?
}

/// No account: all requests run anonymously.
struct AnonymousCredentialsProvider: CredentialsProvider {
    func currentCredentials() -> Credentials? { nil }
}

/// Fixed credentials (tests / future Keychain provider shape).
struct StaticCredentialsProvider: CredentialsProvider {
    let credentials: Credentials
    func currentCredentials() -> Credentials? { credentials }
}

// MARK: - Client

final class XmlyClient {
    static let mobile = "https://mobile.ximalaya.com"
    static let cachedAlbumOrigin = "https://mobwsa.ximalaya.com"
    static let searchOrigin = "https://www.ximalaya.com"
    static let pcOrigin = "https://pc.ximalaya.com"
    static let hotWordsOrigin = "https://search.ximalaya.com"
    static let collector = "https://xdcs-collector.ximalaya.com"
    static let welfare = "https://m.ximalaya.com"
    static let paidOrigin = "https://mpaywsa.ximalaya.com"
    static let albumTracksPath = "/mobile/v1/album/track/v2"
    static let maxResponse = 2 * 1024 * 1024
    static let qualities = ["m4a_128", "m4a_64", "mp3_64", "mp3_32", "m4a_24"]
    static let maxUrlCacheEntries = 512

    private let provider: CredentialsProvider
    let quality: String
    private let session: URLSession
    private var expired = false
    private var closed = false
    private var cooldowns: [String: Date] = [:]
    private var metadata: [String: Track] = [:]
    private var metadataOrder: [String] = []
    private var albums: [String: Album] = [:]
    private var albumOrder: [String] = []
    private var urls: [String: CachedAudio] = [:]
    private var urlOrder: [String] = []
    /// Batch 14: the quality tiers the most recent resolve() collected
    /// for a track — the exact candidate set playback picked from,
    /// paid-endpoint fallback included. availableQualities() serves
    /// this cache first so the player's quality menu is same-source
    /// with actual playback (the batch-11 re-derivation missed the
    /// paid fallback's tier, leaving paid tracks with only 自动）.
    private var resolvedQualities: [String: [String]] = [:]

    private final class CachedAudio {
        let number: String
        let quality: String
        var uri: URL
        var deadline: Date?
        var verified: Bool
        var track: Track?
        init(number: String, quality: String, uri: URL, deadline: Date?,
             verified: Bool = false, track: Track? = nil) {
            self.number = number
            self.quality = quality
            self.uri = uri
            self.deadline = deadline
            self.verified = verified
            self.track = track
        }
    }

    private struct RetryableStatus: Error {}

    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            // Upstream: followRedirects false, every status is inspected.
            completionHandler(nil)
        }
    }

    init(credentialsProvider: CredentialsProvider = AnonymousCredentialsProvider(),
         quality: String = "auto") throws {
        if quality != "auto" && !Self.qualities.contains(quality) {
            throw XmlyException(code: "invalid_quality", message: "音质设置无效",
                                definitive: true)
        }
        self.provider = credentialsProvider
        self.quality = quality
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        // Session-wide default UA matching the Android device identity the
        // signed client context declares (and the login flow uses), so
        // requests without an explicit per-endpoint UA do not leak the iOS
        // CFNetwork default. Per-request UA overrides (collector / album
        // overview) still win over this header.
        configuration.httpAdditionalHeaders = [
            "User-Agent": "ting_9.5.1(M2102J2SC,Android31)"
        ]
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 25
        self.session = URLSession(configuration: configuration,
                                  delegate: RedirectBlocker(), delegateQueue: nil)
    }

    var credentials: Credentials? { provider.currentCredentials() }

    var identity: String { credentials?.identity ?? "anonymous" }
    var cacheIdentity: String { credentials?.cacheIdentity ?? "anonymous" }
    var accountAvailable: Bool { credentials != nil && !expired }

    /// Upstream `context()` (throws login_required without an account).
    func context() throws -> [String: String] {
        let value = try requireAccount()
        let tokenTail = value.token.split(separator: "&", omittingEmptySubsequences: false)
            .dropFirst().joined(separator: "&")
        return [
            "uid": value.uid,
            "token": tokenTail,
            "device": "android",
            "deviceId": value.deviceId,
            "version": "3.4.10",
            "channel": "and-f5",
            "impl": "com.ximalaya.ting.lite",
        ]
    }

    @discardableResult
    func requireAccount() throws -> Credentials {
        guard let credentials else {
            throw XmlyException(code: "login_required",
                                message: "请先导入极速版登录信息", definitive: true)
        }
        if expired {
            throw XmlyException(code: "login_expired",
                                message: "登录信息已失效，请重新登录", definitive: true)
        }
        return credentials
    }

    func close() {
        if closed { return }
        closed = true
        session.invalidateAndCancel()
        metadata.removeAll()
        albums.removeAll()
    }

    // MARK: Endpoint whitelist (subset of upstream `_endpoint`)

    private static func isPlaypage(_ method: String, _ origin: String, _ path: String) -> Bool {
        method == "GET" && origin == mobile
            && path.range(of: #"^/fmobile-track/fmobile/track/playpage/[1-9][0-9]{0,18}/ts-[0-9]+$"#,
                          options: .regularExpression) != nil
    }

    private static func isAlbumOverview(_ method: String, _ origin: String, _ path: String) -> Bool {
        method == "GET" && origin == mobile
            && path.range(of: #"^/mobile-album/album/plant/grass/ts-[0-9]+$"#,
                          options: .regularExpression) != nil
    }

    private static func isAlbumSearch(_ method: String, _ origin: String, _ path: String) -> Bool {
        method == "POST" && origin == hotWordsOrigin && path == "/front-vertical"
    }

    /// Batch-3 addition for the account profile (upstream XmlyProfile):
    /// GET mobile /fmobile-user/homePage/ts-<ms>.
    private static func isUserHomePage(_ method: String, _ origin: String, _ path: String) -> Bool {
        method == "GET" && origin == mobile
            && path.range(of: #"^/fmobile-user/homePage/ts-[0-9]+$"#,
                          options: .regularExpression) != nil
    }

    private static func isPaidTrack(_ method: String, _ origin: String, _ path: String) -> Bool {
        method == "GET" && origin == paidOrigin
            && path.range(of: #"^/mobile/track/pay/[1-9][0-9]{0,18}/ts-[0-9]+$"#,
                          options: .regularExpression) != nil
    }

    /// Upstream's library-mutation POST set: favourite/like/subscribe
    /// writes whose response codes get the special handling in `attempt`.
    static let libraryMutationPaths: Set<String> = [
        "/favourite-business/favorite/track",
        "/lite-mobile/like/v1/like",
        "/lite-mobile/like/v1/dislike",
        "/subscribe/album-subscribe/and/ask-anchor-info",
        "/subscribe/album/subscribe/delete",
        // Phase 2: upstream also classes the anchor follow POST as a
        // library mutation (explicit result code required).
        "/fans/follow",
    ]

    /// GET on the mobile origin whose path is a fixed prefix + a bare
    /// millisecond stamp (upstream writes `.../$_stamp`, no `ts-` prefix).
    private static func isStampedGet(_ path: String, pattern: String) -> Bool {
        path.range(of: pattern, options: .regularExpression) != nil
    }

    private static func endpointAllowed(_ method: String, _ origin: String, _ path: String) -> Bool {
        if isPaidTrack(method, origin, path) { return true }
        if origin == cachedAlbumOrigin {
            return method == "GET" && path == "/nyx/v1/history/query/android"
        }
        if origin == collector {
            return method == "POST" && path == "/nyx/v1/history/merge/android"
        }
        if origin == welfare {
            // Phase 2: the public anchor-tracks read (XmlyAnchor.tracks).
            return method == "GET"
                && path == "/m-revision/common/anchor/queryAnchorTracksByPage"
        }
        if origin == pcOrigin {
            // Subset of upstream's PC set: the entries batch 5 uses, plus
            // the phase-2 anchor album list row (XmlyAnchor.albums, PC
            // variant).
            return method == "GET" && [
                "/simple-revision-for-pc/metadata/v2/group/all",
                "/simple-revision-for-pc/metadata/v2/group/channels",
                "/simple-revision-for-pc/metadata/v2/channel/info",
                "/simple-revision-for-pc/metadata/v2/channel/albums",
                "/simple-revision-for-pc/rank/v4/rankTabs",
                "/simple-revision-for-pc/rank/v4/element",
                "/simple-revision-for-pc/play/v1/show",
                "/simple-revision-for-pc/user/pub",
            ].contains(path)
        }
        if origin == searchOrigin {
            return method == "GET" && [
                "/revision/search",
                "/revision/category/v2/allCategory",
                "/revision/category/v2/albums",
                "/revision/rank/v3/cluster",
                "/revision/rank/v3/element",
                // Phase 2 (XmlyComments replies + XmlyAnchor public reads).
                "/revision/track/simple",
                // Batch 44 (manuscript probe round 2): web-origin
                // subtitle candidate, probed raw only.
                "/revision/track/subtitle",
                "/revision/comment/queryReplies",
                "/revision/user/basic",
                "/revision/user/pub",
                "/revision/user/following",
                "/revision/album/v1/simple",
            ].contains(path)
        }
        if origin == hotWordsOrigin {
            return isAlbumSearch(method, origin, path)
        }
        guard origin == mobile else { return false }
        if method == "POST" {
            return path == "/fmobile-track/fmobile/track/v2/baseInfo"
                || libraryMutationPaths.contains(path)
                // Phase 2 (XmlyComments writes; /fans/follow arrives via
                // libraryMutationPaths above, as upstream classes it).
                || path == "/comment-mobile/like"
                || path == "/comment-mobile/v1/create"
                || isStampedGet(path, pattern: #"^/mobile/comment/delete/[0-9]+$"#)
                // Batch 43 (manuscript probe): candidate subtitle
                // endpoint, probed raw only — no production caller.
                || path == "/mobile/track/subtitle"
        }
        guard method == "GET" else { return false }
        if ["/mobile/v1/album/info", albumTracksPath,
            "/lite-mobile/like/v1/user-likes",
            // Batch 43 (manuscript probe): candidate subtitle
            // endpoints, probed raw only — no production caller.
            "/mobile/track/subtitle",
            "/mobile/v1/track/v2/subtitle",
            "/mobile/v1/track/subtitle",
            // Batch 44 (manuscript probe round 2): more raw-only
            // candidates — play info and manuscript spellings.
            "/mobile/v1/track/play",
            "/mobile/track/manuscript",
            "/mobile/v1/track/manuscript"].contains(path) { return true }
        if isPlaypage(method, origin, path) || isAlbumOverview(method, origin, path)
            || isUserHomePage(method, origin, path) {
            return true
        }
        if isStampedGet(path, pattern: #"^/mobile-settings/v1/skipsegment/get/[0-9]+$"#)
            || isStampedGet(path, pattern: #"^/lite-mobile/index/v1/(?:subPages|modules)/[0-9]+$"#)
            || isStampedGet(path, pattern: #"^/fsubscribe-web/subscribe/comprehensive/rank/[0-9]+$"#)
            // Phase 2 (XmlyComments reads + XmlyAnchor mobile reads).
            || isStampedGet(path, pattern: #"^/comment-mobile/v1/track/comment/[0-9]+$"#)
            || isStampedGet(path, pattern: #"^/album-comment-mobile/album/comment/list/query/[0-9]+$"#)
            || isStampedGet(path, pattern: #"^/album-comment-mobile/ipad/album/comment/reply/list/query/[0-9]+$"#)
            || isStampedGet(path, pattern: #"^/mobile-user/v3/artist/(?:homepage|album)/ts-[0-9]+$"#)
            // Batch 44 (manuscript probe round 2): path-style
            // subtitle candidate /mobile/track/subtitle/<trackId>.
            || isStampedGet(path, pattern: #"^/mobile/track/subtitle/[1-9][0-9]{0,18}$"#) {
            return true
        }
        return path.range(of: #"^/mobile/track/[1-9][0-9]{0,18}$"#,
                          options: .regularExpression) != nil
    }

    // MARK: request / _attempt

    /// Upstream `request`. `query` is an ordered pair list (Dart maps are
    /// insertion-ordered); `data` is the POST body map.
    func request(method rawMethod: String, origin: String, path: String,
                 query: [(String, String)] = [], data: [String: JSONValue]? = nil,
                 account: Bool = true, signed: Bool = false,
                 form: Bool = false) async throws -> [String: JSONValue] {
        if closed {
            throw XmlyException(code: "client_closed", message: "连接已关闭",
                                definitive: true)
        }
        let method = rawMethod.uppercased()
        if !Self.endpointAllowed(method, origin, path)
            || (account && origin == Self.pcOrigin)
            || (account && origin == Self.hotWordsOrigin
                && !Self.isAlbumSearch(method, origin, path))
            || (account && origin == Self.searchOrigin
                // Batch 43 (manuscript probe): the probe compares the
                // track/simple manuscript fields with and without the
                // account cookie, so this one web path may carry it
                // (attempt already adds Origin/Referer for it).
                // Batch 44 adds the web subtitle candidate the same way.
                && !["/revision/track/simple",
                     "/revision/track/subtitle"].contains(path)) {
            // Upstream additionally rejects account-carrying requests to the
            // web/pc/hotwords origins outside the account endpoints; in this
            // port the web/pc endpoints are always called with
            // account: false (upstream's one exception, account-carrying
            // /revision/user/basic, has no caller here).
            throw XmlyException(code: "invalid_endpoint",
                                message: "请求地址不受支持", definitive: true)
        }
        if signed
            && !((method == "POST" && origin == Self.mobile
                  && path == "/fmobile-track/fmobile/track/v2/baseInfo")
                 // Phase 2: upstream's signed set also contains the anchor
                 // follow POST (XmlyAnchor.setFollowing).
                 || (method == "POST" && origin == Self.mobile
                     && path == "/fans/follow")
                 || Self.isPlaypage(method, origin, path)
                 || Self.isAlbumOverview(method, origin, path)
                 // Batch 43 (manuscript probe): the official app's
                 // subtitle fetch is believed signed; the probe tries
                 // the candidate subtitle paths with x-tk attached.
                 // Batch 44 extends the signed set to the round-2
                 // candidates (path-style subtitle, play, manuscript).
                 || (origin == Self.mobile
                     && ["/mobile/track/subtitle",
                         "/mobile/v1/track/v2/subtitle",
                         "/mobile/v1/track/subtitle",
                         "/mobile/v1/track/play",
                         "/mobile/track/manuscript",
                         "/mobile/v1/track/manuscript"].contains(path))
                 || (origin == Self.mobile
                     && Self.isStampedGet(path, pattern: #"^/mobile/track/subtitle/[1-9][0-9]{0,18}$"#))) {
            throw XmlyException(code: "invalid_endpoint",
                                message: "签名请求地址不受支持", definitive: true)
        }
        let authenticated = account && credentials != nil
        if authenticated { _ = try requireAccount() }
        if signed && !authenticated {
            throw XmlyException(code: "login_required",
                                message: "签名请求需要登录", definitive: true)
        }
        let readOnly = method == "GET"
            || Self.isAlbumSearch(method, origin, path)
            || (origin == Self.mobile && method == "POST"
                && path == "/fmobile-track/fmobile/track/v2/baseInfo")

        var failures = 0
        var rateDelay: TimeInterval? = nil
        while true {
            if let until = cooldowns[origin], until > Date() {
                let delay = until.timeIntervalSinceNow
                if !readOnly {
                    throw XmlyException(code: "rate_limited",
                                        message: "请求过于频繁，请稍后重试",
                                        retryAfter: delay)
                }
                try await sleep(delay)
            }
            do {
                return try await attempt(method: method, origin: origin, path: path,
                                         query: query, data: data,
                                         authenticated: authenticated,
                                         signed: signed, form: form)
            } catch let status as RetryableStatus {
                if !readOnly || failures >= 4 {
                    throw XmlyException(
                        code: readOnly ? "network" : "uncertain",
                        message: readOnly ? "喜马拉雅服务暂时不可用" : "请求结果未知，请核对后重试")
                }
                failures += 1
            } catch let error as XmlyException {
                if !readOnly || error.code != "rate_limited" { throw error }
                if failures >= 4 { throw error }
                failures += 1
                rateDelay = error.retryAfter ?? 0
            } catch {
                // Transport errors (URLError & friends) mirror the Dart
                // DioException / IOException / TimeoutException branches.
                if !readOnly || failures >= 4 {
                    throw XmlyException(
                        code: readOnly ? "network" : "uncertain",
                        message: readOnly ? "请求失败或超时" : "请求结果未知，请核对后重试")
                }
                failures += 1
            }
            var delay = pow(2.0, Double(max(0, min(failures - 1, 4))))
            if let until = cooldowns[origin] {
                delay = max(delay, until.timeIntervalSinceNow)
            }
            if let rateDelay { delay = max(delay, rateDelay) }
            rateDelay = nil
            try await sleep(delay)
        }
    }

    private func sleep(_ seconds: TimeInterval) async throws {
        if seconds <= 0 { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Builds the URLRequest exactly as upstream's `_attempt` does:
    /// endpoint headers (collector / album-overview UA), Cookie +
    /// Origin/Referer when authenticated, `x-tk` freshTicket when
    /// signed, form or JSON body. Extracted in batch 43 so the
    /// manuscript probe's raw request shares this one construction
    /// path instead of duplicating the signing logic.
    private func makeURLRequest(method: String, origin: String, path: String,
                                query: [(String, String)], data: [String: JSONValue]?,
                                authenticated: Bool, signed: Bool,
                                form: Bool, userAgent: String? = nil) throws -> URLRequest {
        guard var components = URLComponents(string: origin + path) else {
            throw XmlyException(code: "invalid_endpoint",
                                message: "请求地址不受支持", definitive: true)
        }
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        guard let url = components.url else {
            throw XmlyException(code: "invalid_endpoint",
                                message: "请求地址不受支持", definitive: true)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        // Upstream: the collector origin takes `Accept: */*` and the Lite
        // UA; the album-overview endpoint takes the Lite UA as well.
        if origin == Self.collector {
            request.setValue("*/*", forHTTPHeaderField: "Accept")
            request.setValue("ting_3.4.10.3(Android,30)", forHTTPHeaderField: "User-Agent")
        } else {
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        if Self.isAlbumOverview(method, origin, path) {
            request.setValue("ting_3.4.10.3(Android,30)", forHTTPHeaderField: "User-Agent")
        }
        // Batch 44 (manuscript probe round 2): an explicit UA
        // override wins over the session default and the endpoint
        // UAs above, so the probe can rule out UA-based rejection.
        // Only probeRawRequest passes one; production calls keep nil.
        if let userAgent {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        if authenticated, let credentials {
            request.setValue(credentials.cookie, forHTTPHeaderField: "Cookie")
            if origin == Self.searchOrigin {
                request.setValue(Self.searchOrigin, forHTTPHeaderField: "Origin")
                request.setValue(Self.searchOrigin + "/", forHTTPHeaderField: "Referer")
            }
        }
        if signed, let credentials {
            let attributes = Self.isPlaypage(method, origin, path)
                ? "b=lite&s=play&u=\(credentials.uid)" : nil
            request.setValue(
                XmlyCrypto.freshTicket(uid: credentials.uid,
                                       deviceId: credentials.deviceId,
                                       attributes: attributes),
                forHTTPHeaderField: "x-tk")
        }
        if let data {
            if form {
                request.setValue("application/x-www-form-urlencoded",
                                 forHTTPHeaderField: "Content-Type")
                let body = data
                    .map { "\(Self.encodeQueryComponent($0.key))=\(Self.encodeQueryComponent(xmlyText($0.value)))" }
                    .joined(separator: "&")
                request.httpBody = body.data(using: .utf8)
            } else {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode(JSONValue.object(data))
            }
        }
        return request
    }

    /// Batch 43 (manuscript probe): one raw attempt that returns the
    /// HTTP status and body text instead of the parsed payload, so
    /// the probe can report what an unknown endpoint actually said
    /// (including non-200 bodies `request` would map to errors).
    /// Same whitelist, account/signed gates and request construction
    /// as `request`; deliberately no retry loop and no API-code
    /// mapping. Throws only for a disallowed endpoint, a missing
    /// login on a signed call, or a transport error. The body is
    /// capped at 64 KiB — enough to identify the response shape.
    func probeRawRequest(method rawMethod: String, origin: String, path: String,
                         query: [(String, String)] = [], data: [String: JSONValue]? = nil,
                         account: Bool = true, signed: Bool = false,
                         form: Bool = false,
                         userAgent: String? = nil) async throws -> (status: Int, body: String) {
        if closed {
            throw XmlyException(code: "client_closed", message: "连接已关闭",
                                definitive: true)
        }
        let method = rawMethod.uppercased()
        if !Self.endpointAllowed(method, origin, path) {
            throw XmlyException(code: "invalid_endpoint",
                                message: "请求地址不受支持", definitive: true)
        }
        let authenticated = account && credentials != nil
        if authenticated { _ = try requireAccount() }
        if signed && !authenticated {
            throw XmlyException(code: "login_required",
                                message: "签名请求需要登录", definitive: true)
        }
        let request = try makeURLRequest(method: method, origin: origin, path: path,
                                         query: query, data: data,
                                         authenticated: authenticated,
                                         signed: signed, form: form,
                                         userAgent: userAgent)
        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw XmlyException(code: "network", message: "请求失败或超时")
        }
        let capped = bytes.prefix(64 * 1024)
        return (http.statusCode, String(decoding: capped, as: UTF8.self))
    }

    /// Batch 44 (manuscript probe round 2): the signed, encrypted
    /// baseInfo exchange exactly as `trackInfo` performs it — same
    /// params JSON, same `encryptJSON` body, same signing — but the
    /// decrypted payload comes back as raw text for the probe's
    /// field scan instead of being folded into a Track. If the
    /// response carries no decryptable `data`, the raw body is
    /// returned so the probe still records what the server said.
    /// The payload may contain play URLs; callers must scrub before
    /// display or export (the probe does, via AppLog.scrubURLs).
    func probeBaseInfoDump(trackId: String) async throws -> (status: Int, body: String) {
        let paramsJSON = "{\"device\":\"android\",\"trackId\":\"\(trackId)\"}"
        let (status, body) = try await probeRawRequest(
            method: "POST", origin: Self.mobile,
            path: "/fmobile-track/fmobile/track/v2/baseInfo",
            data: ["data": .string(try XmlyCrypto.encryptJSON(paramsJSON, key: XmlyCrypto.playKey))],
            signed: true)
        guard status == 200,
              let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(body.utf8)),
              let encrypted = xmlyMap(decoded)["data"]?.stringValue,
              let plain = try? XmlyCrypto.decrypt(encrypted, key: XmlyCrypto.playKey)
        else {
            return (status, body)
        }
        return (status, plain)
    }

    /// Batch 46: the official AI manuscript file for a track.
    /// Probe round 2 (device, logged in) found the field: the
    /// decrypted baseInfo payload's trackInfo carries
    /// `playAIDocUrl` — a signed audiopay CDN .txt URL
    /// (sign/buy_key/timestamp/token parameters). This reuses
    /// `trackInfo`'s exact exchange (signed encrypted baseInfo
    /// with an account, anonymous fallback on login expiry) and
    /// only reads that one field out of the map; trackInfo and
    /// resolve are untouched. Returns nil when the field is
    /// missing or empty (no AI manuscript for this track, or an
    /// anonymous/expired session that never sees the field).
    /// The signed URL is short-lived by design — callers fetch
    /// it fresh per use and never cache it.
    func aiDocURL(trackId: String) async throws -> URL? {
        let info = try await trackInfo(trackId)
        guard let raw = info["playAIDocUrl"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return nil }
        // Batch 48: playAIDocUrl arrives as http:// (audiopay
        // CDN); iOS ATS blocks cleartext loads, so upgrade to
        // https here (the CDN serves the same signed path over
        // TLS). ManuscriptService keeps an http fallback behind
        // the xmcdn.com ATS exception in case TLS ever fails.
        var normalized = raw.hasPrefix("//") ? "https:" + raw : raw
        if normalized.hasPrefix("http://") {
            normalized = "https://" + normalized.dropFirst("http://".count)
        }
        return URL(string: normalized)
    }

    private func attempt(method: String, origin: String, path: String,
                         query: [(String, String)], data: [String: JSONValue]?,
                         authenticated: Bool, signed: Bool,
                         form: Bool) async throws -> [String: JSONValue] {
        let request = try makeURLRequest(method: method, origin: origin, path: path,
                                         query: query, data: data,
                                         authenticated: authenticated,
                                         signed: signed, form: form)

        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw XmlyException(code: "network", message: "请求失败或超时")
        }
        let status = http.statusCode
        if bytes.count > Self.maxResponse && status == 200 {
            throw XmlyException(code: "response_too_large",
                                message: "响应超过 \(Self.maxResponse / (1024 * 1024)) MiB 上限")
        }
        if status != 200 {
            if status == 429 {
                try rateLimit(origin: origin,
                              delay: Self.retryAfter(http.value(forHTTPHeaderField: "Retry-After")))
            }
            if status == 401 || (status == 403 && authenticated) {
                if authenticated { expire() }
                throw XmlyException(code: "login_expired",
                                    message: "登录信息已失效，请重新登录",
                                    definitive: true)
            }
            if (500...599).contains(status) { throw RetryableStatus() }
            throw XmlyException(code: (400..<500).contains(status) ? "rejected" : "protocol",
                                message: "接口返回 HTTP \(status)",
                                definitive: (400..<500).contains(status))
        }
        let payload: [String: JSONValue]
        do {
            let decoded = try JSONDecoder().decode(JSONValue.self, from: bytes)
            guard case .object(let map) = decoded else { throw XmlyException(code: "invalid_json", message: "接口返回无效 JSON") }
            payload = map
        } catch let error as XmlyException {
            throw error
        } catch {
            throw XmlyException(code: "invalid_json", message: "接口返回无效 JSON")
        }
        let structuredAlbumSearch = Self.isAlbumSearch(method, origin, path)
            && payload["response"]?.objectValue != nil
        // Upstream: library mutations must return an explicit result code —
        // a missing ret/status is NOT defaulted to 0 for them — and two
        // "already in the requested state" replies count as success:
        // favourite/track ret 111 (already favourited) / -1 (already not),
        // and album-subscribe ret 791 (already subscribed).
        let libraryMutation = method == "POST" && origin == Self.mobile
            && Self.libraryMutationPaths.contains(path)
        let codeValue = payload["ret"] ?? payload["status"]
            ?? (structuredAlbumSearch ? .number(200)
                : libraryMutation ? nil : .number(0))
        let code = codeValue.map { xmlyText($0) } ?? "null"
        let alreadyApplied = libraryMutation && (
            (path == "/favourite-business/favorite/track"
             && ((code == "111" && data?["favorite"] == .string("true"))
                 || (code == "-1" && data?["favorite"] == .string("false"))))
            || (path == "/subscribe/album-subscribe/and/ask-anchor-info" && code == "791"))
        let successCode = (origin == Self.searchOrigin || origin == Self.pcOrigin
                           || Self.isAlbumSearch(method, origin, path)) ? "200" : "0"
        if code != successCode && !alreadyApplied {
            if code == "429" { try rateLimit(origin: origin, delay: 30) }
            if code == "401" {
                if authenticated { expire() }
                throw XmlyException(code: "login_expired",
                                    message: "登录信息已失效，请重新登录",
                                    definitive: true)
            }
            if origin == Self.mobile && code == "924" {
                throw XmlyException(code: "content_removed",
                                    message: "该内容已下架", definitive: true)
            }
            if ["5", "403", "726"].contains(code) {
                throw XmlyException(code: "permission_denied",
                                    message: "未获得本次请求的完整权限，请检查账号、听时和版权限制",
                                    definitive: true)
            }
            throw XmlyException(code: "rejected", message: "喜马拉雅拒绝了请求",
                                definitive: true)
        }
        return payload
    }

    /// Dart's Uri.encodeQueryComponent equivalent (space -> `+`).
    static func encodeQueryComponent(_ value: String) -> String {
        XmlyCrypto.dartEncodeQueryComponent(value)
    }

    /// Dart's Uri.encodeComponent equivalent (space -> `%20`); used for the
    /// searchAlbum `kw` field, which upstream pre-encodes.
    static func encodeComponent(_ value: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()".utf8)
        var out = ""
        for byte in value.utf8 {
            if allowed.contains(byte) {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    static func retryAfter(_ value: String?) -> TimeInterval {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.isEmpty {
            if text.allSatisfy({ $0.isNumber && $0.isASCII }),
               let seconds = TimeInterval(text) {
                return seconds
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "GMT")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: text) {
                return max(0, date.timeIntervalSinceNow)
            }
        }
        return 30
    }

    private func rateLimit(origin: String, delay: TimeInterval) throws -> Never {
        cooldowns[origin] = Date().addingTimeInterval(delay)
        let seconds = Int(delay) + (delay.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1)
        throw XmlyException(code: "rate_limited",
                            message: "请求过于频繁，请在 \(seconds) 秒后重试",
                            retryAfter: delay, definitive: true)
    }

    private func expire() {
        if closed { return }
        expired = true
        urls.removeAll()
        urlOrder.removeAll()
    }

    // MARK: Paging helpers

    static func paging(page: Int, pageSize: Int, maxPageSize: Int = 50) throws {
        if page < 1 || page > xmlyMaxPage || pageSize < 1 || pageSize > maxPageSize {
            throw XmlyException(code: "invalid_page",
                                message: "页码范围为 1..\(xmlyMaxPage)，每页 1..\(maxPageSize)",
                                definitive: true)
        }
    }

    static func total(_ value: JSONValue?) throws -> Int {
        guard case .number(let number)? = value, number.isFinite, number >= 0,
              number == number.rounded()
        else {
            throw XmlyException(code: "invalid_page", message: "服务端分页总数无效")
        }
        return Int(number)
    }

    private func remember(_ track: Track) {
        if metadata[track.number] == nil { metadataOrder.append(track.number) }
        metadata[track.number] = track
        while metadata.count > 512 {
            metadata.removeValue(forKey: metadataOrder.removeFirst())
        }
    }

    private func rememberAlbum(_ album: Album) {
        if albums[album.id] == nil { albumOrder.append(album.id) }
        albums[album.id] = album
        while albums.count > 512 {
            albums.removeValue(forKey: albumOrder.removeFirst())
        }
    }

    // MARK: search

    func search(query rawQuery: String, kind: String = "track",
                page: Int = 1, pageSize: Int = 20) async throws -> SearchPage {
        if rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || rawQuery.count > 200
            || !["all", "track", "album", "user"].contains(kind) {
            throw XmlyException(code: "invalid_search",
                                message: "请输入 1..200 字的关键词", definitive: true)
        }
        try Self.paging(page: page, pageSize: pageSize)
        let response = try await request(
            method: "GET", origin: Self.searchOrigin, path: "/revision/search",
            query: [
                ("kw", rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)),
                ("core", kind),
                ("page", String(page)),
                ("rows", String(pageSize)),
                ("device", "iPhone"),
                ("condition", "relation"),
                ("spellchecker", "true"),
            ],
            account: false, signed: false)
        let result = xmlyMap(xmlyMap(response["data"])["result"])
        var tracks: [Track] = []
        var albumResults: [Album] = []
        var anchors: [AnchorSearchResult] = []
        var totals: [String: Int] = [:]
        let sections = kind == "all" ? ["album", "track", "user"] : [kind]
        for section in sections {
            let values = xmlyMap(result[kind == "all" ? section : "response"])
            guard let docs = values["docs"]?.arrayValue else {
                throw XmlyException(code: "invalid_catalogue", message: "搜索结果无效")
            }
            totals[section] = try Self.total(values["numFound"] ?? .number(0))
            var known = Set<String>()
            for raw in docs.prefix(pageSize) {
                guard case .object(let map) = raw else {
                    throw XmlyException(code: "invalid_catalogue", message: "搜索结果无效")
                }
                if section == "album" {
                    let item = try Album(fromApi: map)
                    if !known.insert(item.id).inserted { continue }
                    albumResults.append(item)
                    rememberAlbum(item)
                } else if section == "user" {
                    let item = try AnchorSearchResult(fromApi: map)
                    if known.insert(item.uid).inserted { anchors.append(item) }
                } else {
                    let item = try Track(fromApi: map)
                    if !known.insert(item.id).inserted { continue }
                    tracks.append(item)
                    remember(item)
                }
            }
        }
        return SearchPage(tracks: tracks, albums: albumResults, anchors: anchors,
                          totals: totals, page: page, pageSize: pageSize,
                          total: totals.values.reduce(0, +), kind: kind)
    }

    /// Upstream `searchAlbum` (in-album track search via search origin).
    func searchAlbum(albumId: String, query rawQuery: String,
                     page: Int = 1, pageSize: Int = 10) async throws -> SearchPage {
        let number = try xmlyIdentifier(albumId)
        if rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || rawQuery.count > 200 {
            throw XmlyException(code: "invalid_search",
                                message: "请输入 1..200 字的关键词", definitive: true)
        }
        try Self.paging(page: page, pageSize: pageSize)
        let response = try await request(
            method: "POST", origin: Self.hotWordsOrigin, path: "/front-vertical",
            data: [
                "core": .string("track"),
                "condition": .string("relation"),
                "paidFilter": .string("false"),
                "recall": .string("title"),
                "page": .string(String(page)),
                "rows": .string(String(pageSize)),
                "fq": .string("albumId:\(number)"),
                "kw": .string(Self.encodeComponent(rawQuery)),
                "device": .string("android"),
            ])
        guard let result = response["response"]?.objectValue else {
            throw XmlyException(code: "invalid_search", message: "专辑搜索结果无效")
        }
        let total = try Self.total(result["numFound"])
        let totalPages = try Self.total(result["totalPage"])
        let offset = (page - 1) * pageSize
        let docs = result["docs"]?.arrayValue
        guard try Self.total(result["start"]) == offset,
              let docs, docs.count <= pageSize
        else {
            throw XmlyException(code: "invalid_search", message: "专辑搜索分页无效")
        }
        var tracks: [Track] = []
        var identifiers = Set<String>()
        for raw in docs {
            guard case .object(let map) = raw else {
                throw XmlyException(code: "invalid_search", message: "专辑搜索声音无效")
            }
            for key in ["album_id", "albumId"] {
                if let value = map[key], !value.isNull,
                   try xmlyIdentifier(xmlyText(value)) != number {
                    throw XmlyException(code: "id_mismatch", message: "搜索结果包含其他专辑的声音")
                }
            }
            let track = try Track(fromApi: map)
            if track.albumId != number {
                throw XmlyException(code: "id_mismatch", message: "搜索结果缺少匹配的专辑信息")
            }
            if !identifiers.insert(track.id).inserted {
                throw XmlyException(code: "duplicate_page", message: "专辑搜索声音重复，请刷新重试")
            }
            tracks.append(track)
        }
        for track in tracks { remember(track) }
        return SearchPage(tracks: tracks, totals: ["track": total], page: page,
                          pageSize: pageSize, total: total, totalPages: totalPages,
                          kind: "track")
    }

    // MARK: albumOverview / album

    /// Upstream `albumOverview`: account-private overview map; requires an
    /// account and a signed request. Returns the raw `data` map like Dart.
    func albumOverview(albumId: String) async throws -> [String: JSONValue] {
        let number = try xmlyIdentifier(albumId)
        _ = try requireAccount()
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let response = try await request(
            method: "GET", origin: Self.mobile,
            path: "/mobile-album/album/plant/grass/ts-\(stamp)",
            query: [
                ("albumId", number),
                ("device", "android"),
                ("identity", "podcast"),
                ("isAsc", "true"),
                ("isVideoAsc", "true"),
                ("pageSize", "50"),
                ("supportWebp", "true"),
            ],
            account: true, signed: true)
        guard let data = response["data"]?.objectValue else {
            throw XmlyException(code: "invalid_album", message: "专辑概览无效")
        }
        let base = xmlyMap(xmlyMap(data["album"])["baseAlbum"])
        if try xmlyIdentifier(xmlyText(base["albumId"] ?? .string(""))) != number {
            throw XmlyException(code: "id_mismatch", message: "专辑概览不匹配")
        }
        if let tabs = data["tabs"], !tabs.isNull {
            guard case .array(let list) = tabs else {
                throw XmlyException(code: "invalid_album", message: "专辑概览标签无效")
            }
            for raw in list {
                guard case .object(let tab) = raw else {
                    throw XmlyException(code: "invalid_album", message: "专辑概览标签无效")
                }
                let autoTrack = xmlyMap(tab["data"])["autoTrack"]
                if autoTrack == nil || autoTrack!.isNull { continue }
                guard let auto = autoTrack?.objectValue else {
                    throw XmlyException(code: "invalid_album", message: "专辑续播信息无效")
                }
                _ = try xmlyIdentifier(xmlyText(auto["playTrackId"] ?? .string("")))
            }
        }
        return data
    }

    private func albumDefaultDescending(_ number: String) async throws -> Bool {
        if let cached = albums[number]?.raw["isRecordDesc"],
           case .bool(let flag) = cached {
            return flag
        }
        var info = try await request(
            method: "GET", origin: Self.mobile, path: "/mobile/v1/album/info",
            query: [("albumId", number), ("device", "android")],
            account: false)
        info["isRecordDesc"] = .bool(info["isRecordDesc"] == .bool(true))
        let album = try Album(fromApi: info)
        if album.id != number {
            throw XmlyException(code: "id_mismatch", message: "专辑信息不匹配")
        }
        rememberAlbum(album)
        return info["isRecordDesc"] == .bool(true)
    }

    func album(albumId: String, page: Int = 1, pageSize: Int = xmlyAlbumPageSize,
               ascending: Bool = true) async throws -> AlbumPage {
        let number = try xmlyIdentifier(albumId)
        try Self.paging(page: page, pageSize: pageSize, maxPageSize: xmlyAlbumPageSize)
        let defaultDescending = try await albumDefaultDescending(number)
        let query: [(String, String)] = [
            ("albumId", number),
            ("pageId", String(page)),
            ("pageSize", String(pageSize)),
            ("isAsc", (ascending != defaultDescending) ? "true" : "false"),
            ("device", "android"),
        ]
        var authenticated = accountAvailable
        var response: [String: JSONValue]
        do {
            response = try await request(method: "GET", origin: Self.mobile,
                                         path: Self.albumTracksPath,
                                         query: query, account: authenticated)
        } catch let error as XmlyException {
            // Expiry still allows public listening; permission/risk failures do not.
            if error.code != "login_expired" { throw error }
            authenticated = false
            response = try await request(method: "GET", origin: Self.mobile,
                                         path: Self.albumTracksPath,
                                         query: query, account: false)
        }
        return try await readAlbumPage(response, number: number, page: page,
                                       pageSize: pageSize, ascending: ascending,
                                       query: query, authenticated: authenticated)
    }

    private func albumPageData(_ response: [String: JSONValue], number: String,
                               page: Int, pageSize: Int) throws -> [String: JSONValue] {
        guard let data = response["data"]?.objectValue else {
            throw XmlyException(code: "invalid_catalogue", message: "专辑列表无效")
        }
        let total = try Self.total(data["totalCount"])
        let expectedMaxPage = total > 0 ? (total + pageSize - 1) / pageSize : 0
        guard try Self.total(data["pageId"]) == page,
              try Self.total(data["pageSize"]) == pageSize,
              total > 0 ? try Self.total(data["maxPageId"]) == expectedMaxPage
                        : try Self.total(data["maxPageId"]) <= 1
        else {
            throw XmlyException(code: "invalid_catalogue", message: "专辑分页无效")
        }
        guard let list = data["list"]?.arrayValue,
              list.count <= pageSize,
              list.count <= max(0, min(total - (page - 1) * pageSize, pageSize))
        else {
            throw XmlyException(code: "invalid_catalogue", message: "专辑列表无效")
        }
        for source in [xmlyMap(response["album"]), data] {
            for key in ["albumId", "id"] {
                if let value = source[key], !value.isNull,
                   try xmlyIdentifier(xmlyText(value)) != number {
                    throw XmlyException(code: "id_mismatch", message: "专辑信息不匹配")
                }
            }
        }
        var identifiers = Set<String>()
        for raw in list {
            guard case .object(let row) = raw else {
                throw XmlyException(code: "invalid_catalogue", message: "专辑声音信息无效")
            }
            for key in ["albumId", "album_id"] {
                if let value = row[key], !value.isNull,
                   try xmlyIdentifier(xmlyText(value)) != number {
                    throw XmlyException(code: "id_mismatch", message: "专辑包含其他专辑的声音")
                }
            }
            let id = try xmlyIdentifier(xmlyText(row["trackId"] ?? row["id"] ?? .string("")))
            if !identifiers.insert(id).inserted {
                throw XmlyException(code: "duplicate_page", message: "专辑声音重复，请刷新重试")
            }
        }
        return data
    }

    private func resolveAlbumPage(_ data: [String: JSONValue], number: String,
                                  page: Int, pageSize: Int, ascending: Bool,
                                  query: [(String, String)],
                                  authenticated: Bool) async throws -> [JSONValue] {
        let total = try Self.total(data["totalCount"])
        let first = (page - 1) * pageSize + 1
        let last = min(page * pageSize, total)
        guard let values = data["list"]?.arrayValue else { return [] }
        if values.count == max(0, last - first + 1) {
            return values.enumerated().map { index, raw in
                var row = xmlyMap(raw)
                row["officialPosition"] = .number(Double(ascending
                    ? first + index
                    : total - first - index + 1))
                return .object(row)
            }
        }
        if pageSize == 1 { return [] }
        var childSize = pageSize / 2
        while pageSize % childSize != 0 { childSize -= 1 }
        var resolved: [JSONValue] = []
        var offset = first
        while offset <= last {
            let childPage = (offset - 1) / childSize + 1
            var childQuery = query
            childQuery = childQuery.map {
                $0.0 == "pageId" ? ("pageId", String(childPage))
                    : $0.0 == "pageSize" ? ("pageSize", String(childSize)) : $0
            }
            let response = try await request(method: "GET", origin: Self.mobile,
                                             path: Self.albumTracksPath,
                                             query: childQuery, account: authenticated)
            let child = try albumPageData(response, number: number,
                                          page: childPage, pageSize: childSize)
            if try Self.total(child["totalCount"]) != total {
                throw XmlyException(code: "catalogue_changed", message: "专辑总数已变化，请刷新重试")
            }
            let rows = try await resolveAlbumPage(child, number: number,
                                                  page: childPage, pageSize: childSize,
                                                  ascending: ascending, query: query,
                                                  authenticated: authenticated)
            for row in rows {
                if resolved.count >= values.count {
                    throw XmlyException(code: "catalogue_changed", message: "专辑声音顺序已变化，请刷新重试")
                }
                let original = xmlyMap(values[resolved.count])
                if xmlyText(row["trackId"] ?? row["id"] ?? .string(""))
                    != xmlyText(original["trackId"] ?? original["id"] ?? .string("")) {
                    throw XmlyException(code: "catalogue_changed", message: "专辑声音顺序已变化，请刷新重试")
                }
                resolved.append(row)
            }
            offset += childSize
        }
        if resolved.count != values.count {
            throw XmlyException(code: "catalogue_changed", message: "专辑声音列表已变化，请刷新重试")
        }
        return resolved
    }

    private func readAlbumPage(_ response: [String: JSONValue], number: String,
                               page: Int, pageSize: Int, ascending: Bool,
                               query: [(String, String)],
                               authenticated: Bool) async throws -> AlbumPage {
        var data = try albumPageData(response, number: number, page: page, pageSize: pageSize)
        let total = try Self.total(data["totalCount"])
        guard let initialList = data["list"]?.arrayValue else {
            throw XmlyException(code: "invalid_catalogue", message: "专辑列表无效")
        }
        let sparse = initialList.count != max(0, min(total - (page - 1) * pageSize, pageSize))
        if sparse {
            data["list"] = .array(try await resolveAlbumPage(
                data, number: number, page: page, pageSize: pageSize,
                ascending: ascending, query: query, authenticated: authenticated))
        }
        guard let list = data["list"]?.arrayValue else {
            throw XmlyException(code: "invalid_catalogue", message: "专辑列表无效")
        }
        var merged: [String: JSONValue] = albums[number]?.raw ?? [:]
        for (key, value) in xmlyMap(response["album"]) { merged[key] = value }
        merged["albumId"] = .string(number)
        merged["tracks"] = .number(Double(total))
        merged["totalCount"] = .number(Double(total))
        merged["total"] = .number(Double(total))
        var album = try Album(fromApi: merged)
        if album.title.isEmpty, let firstRaw = list.first {
            let first = xmlyMap(firstRaw)
            if let title = (first["albumTitle"] ?? first["album_title"])?.stringValue,
               !title.isEmpty {
                var withTitle = album.raw
                withTitle["title"] = .string(title)
                album = try Album(fromApi: withTitle)
            }
        }
        if album.title.isEmpty, albums[number] == nil, let firstRaw = list.first {
            let first = xmlyMap(firstRaw)
            let firstId = try xmlyIdentifier(xmlyText(first["trackId"] ?? first["id"] ?? .string("")))
            let info = try await trackInfo(firstId)
            try Self.matchingId(info, number: firstId)
            let firstTrack = try Track(fromApi: info)
            if !firstTrack.albumId.isEmpty && firstTrack.albumId != number {
                throw XmlyException(code: "id_mismatch", message: "专辑与声音信息不匹配")
            }
            var raw = album.raw
            raw["title"] = .string(firstTrack.album)
            raw["nickname"] = .string(album.artist.isEmpty ? firstTrack.artist : album.artist)
            if let cover = (album.coverUrl ?? firstTrack.coverUrl)?.absoluteString {
                raw["cover_url"] = .string(cover)
            }
            album = try Album(id: number, title: firstTrack.album,
                              artist: album.artist.isEmpty ? firstTrack.artist : album.artist,
                              intro: album.intro,
                              coverUrl: album.coverUrl ?? firstTrack.coverUrl,
                              total: total, raw: raw)
        }
        var tracks: [Track] = []
        for raw in list {
            let row = xmlyMap(raw)
            let offset = (page - 1) * pageSize + tracks.count + 1
            let position = sparse
                ? xmlyPositive(row["officialPosition"])
                : (ascending ? offset : total - offset + 1)
            guard let position else {
                throw XmlyException(code: "invalid_catalogue", message: "专辑声音缺少已验证的序号")
            }
            var withTotal = row
            if total > 0 { withTotal["totalCount"] = .number(Double(total)) }
            tracks.append(try Track(fromApi: withTotal, album: album, position: position))
        }
        rememberAlbum(album)
        for track in tracks { remember(track) }
        return AlbumPage(album: album, tracks: tracks, page: page,
                         pageSize: pageSize, total: total, ascending: ascending)
    }

    // MARK: track() / _info

    /// Upstream `_info` without the quota-reward variant: signed+encrypted
    /// baseInfo when an account is available (falling back to the anonymous
    /// endpoint on login expiry), anonymous `/mobile/track` otherwise.
    private func trackInfo(_ number: String) async throws -> [String: JSONValue] {
        if accountAvailable {
            let paramsJSON = "{\"device\":\"android\",\"trackId\":\"\(number)\"}"
            let result: [String: JSONValue]
            do {
                result = try await request(
                    method: "POST", origin: Self.mobile,
                    path: "/fmobile-track/fmobile/track/v2/baseInfo",
                    data: ["data": .string(try XmlyCrypto.encryptJSON(paramsJSON, key: XmlyCrypto.playKey))],
                    signed: true)
            } catch let error as XmlyException {
                if error.code != "login_expired" { throw error }
                return try await request(
                    method: "GET", origin: Self.mobile, path: "/mobile/track/\(number)",
                    query: [("device", "android")], account: false)
            }
            do {
                guard let encrypted = result["data"]?.stringValue else {
                    throw XmlyException(code: "invalid_authorization", message: "授权声音信息无效")
                }
                let plain = try XmlyCrypto.decrypt(encrypted, key: XmlyCrypto.playKey)
                guard let data = plain.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode(JSONValue.self, from: data)
                else {
                    throw XmlyException(code: "invalid_authorization", message: "授权声音信息无效")
                }
                var info = xmlyMap(decoded)["trackInfo"]
                if let text = info?.stringValue,
                   let inner = text.data(using: .utf8),
                   let redecoded = try? JSONDecoder().decode(JSONValue.self, from: inner) {
                    info = redecoded
                }
                guard let map = info?.objectValue else {
                    throw XmlyException(code: "invalid_authorization", message: "授权声音信息无效")
                }
                return map
            } catch let error as XmlyException {
                throw error
            } catch {
                throw XmlyException(code: "invalid_authorization", message: "授权声音信息无效")
            }
        }
        return try await request(
            method: "GET", origin: Self.mobile, path: "/mobile/track/\(number)",
            query: [("device", "android")], account: false)
    }

    static func matchingId(_ info: [String: JSONValue], number: String) throws {
        if xmlyText(info["trackId"] ?? info["id"] ?? .string("")) != number {
            throw XmlyException(code: "id_mismatch", message: "返回的声音 ID 不匹配")
        }
    }

    private func withCatalogueMetadata(_ value: Track) -> Track {
        let previous = metadata[value.number]
        let sameAlbum = !value.albumId.isEmpty && previous?.albumId == value.albumId
        let total = xmlyPositive(value.raw["totalCount"])
            ?? (sameAlbum ? xmlyPositive(previous?.raw["totalCount"]) : nil)
        let position = value.officialPosition
            ?? (sameAlbum ? previous?.officialPosition : nil)
        var raw = value.raw
        if let total { raw["totalCount"] = .number(Double(total)) }
        if let position { raw["officialPosition"] = .number(Double(position)) }
        // Rebuild through the persisted shape like upstream (Track.fromJson
        // over toJson), which re-applies _publicRaw to the merged raw map.
        return (try? Track(id: value.id, title: value.title, artist: value.artist,
                           album: value.album, albumId: value.albumId,
                           duration: value.duration,
                           orderNo: position ?? value.orderNo,
                           episode: value.episode, isPaid: value.isPaid,
                           isAuthorized: value.isAuthorized,
                           coverUrl: value.coverUrl, intro: value.intro,
                           raw: raw)) ?? value
    }

    func track(trackId: String, force: Bool = false) async throws -> Track {
        let number = try xmlyIdentifier(trackId)
        if !force, let cached = metadata[number] { return cached }
        let info = try await trackInfo(number)
        try Self.matchingId(info, number: number)
        let value = withCatalogueMetadata(try Track(fromApi: info))
        remember(value)
        return value
    }

    // MARK: mediaUri / paidAudio

    /// Upstream `mediaUri`: only xmcdn hosts (forced https:443) and the
    /// official mobile redirect path are accepted as media sources.
    static func mediaUri(_ value: String) throws -> URL {
        if value.count > 16384
            || value.range(of: "[\\x00-\\x1f]", options: .regularExpression) != nil {
            throw XmlyException(code: "invalid_media", message: "音频地址无效")
        }
        guard var components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil, components.password == nil,
              components.fragment == nil,
              components.port == nil || components.port == 80 || components.port == 443,
              let host = components.host?.lowercased()
        else {
            throw XmlyException(code: "invalid_media", message: "不受支持的音频来源",
                                definitive: true)
        }
        if host == "xmcdn.com" || host.hasSuffix(".xmcdn.com") {
            components.scheme = "https"
            components.port = 443
            if let url = components.url { return url }
        }
        if host == "mobile.ximalaya.com", components.query == nil,
           components.path.range(of: #"^/mobile/redirect/free/play/[1-9][0-9]{0,18}(?:/[01])?$"#,
                                 options: .regularExpression) != nil {
            components.scheme = "https"
            components.port = 443
            if let url = components.url { return url }
        }
        throw XmlyException(code: "invalid_media", message: "不受支持的音频来源",
                            definitive: true)
    }

    /// Upstream `paidAudio`: validates a pay-endpoint payload end to end and
    /// returns the reconstructed paid-media URL and its implied quality.
    static func paidAudio(metadata: [String: JSONValue], trackId: String,
                          albumId: String, uid: String) throws -> (uri: URL, quality: String) {
        if xmlyText(metadata["ret"] ?? .string("")) != "0" {
            throw XmlyException(code: "permission_denied",
                                message: "未获得付费声音的完整权限", definitive: true)
        }
        try matchingId(metadata, number: xmlyIdentifier(trackId))
        if xmlyText(metadata["albumId"] ?? .string("")) != (try xmlyIdentifier(albumId)) {
            throw XmlyException(code: "id_mismatch", message: "返回的专辑 ID 不匹配")
        }
        if metadata["isAuthorized"] != .bool(true) {
            throw XmlyException(code: "permission_denied",
                                message: "未获得付费声音的完整权限", definitive: true)
        }
        if metadata["isPreview"] == .bool(true) || metadata["isTrial"] == .bool(true) {
            throw XmlyException(code: "preview_only",
                                message: "仅获得试听音频，不能下载完整声音", definitive: true)
        }
        guard let fileId = metadata["fileId"]?.stringValue,
              let ep = metadata["ep"]?.stringValue,
              let domain = metadata["domain"]?.stringValue,
              let version = metadata["apiVersion"]?.stringValue,
              let duration = metadata["duration"]?.doubleValue
        else {
            throw XmlyError.invalidPaidMedia
        }
        let url = try XmlyCrypto.paidMediaUrl(
            XmlyCrypto.PaidMediaMetadata(fileId: fileId, ep: ep, domain: domain,
                                         apiVersion: version, duration: Int(duration)),
            uid: uid)
        let uri = try mediaUri(url)
        if uri.path.lowercased().contains("_preview_") {
            throw XmlyException(code: "preview_only",
                                message: "仅获得试听音频，不能下载完整声音", definitive: true)
        }
        return (uri, uri.path.hasSuffix(".m4a") ? "m4a_64" : "mp3_64")
    }

    // MARK: resolve (simplified)

    static func urlDeadline(_ uri: URL, initial: Date? = nil) -> Date? {
        var deadline = initial
        guard let components = URLComponents(url: uri, resolvingAgainstBaseURL: false),
              let items = components.queryItems else { return deadline }
        for item in items {
            if !["expires", "expire", "expiration", "deadline", "e"]
                .contains(item.name.lowercased()) { continue }
            guard let raw = item.value, var expires = Double(raw), expires.isFinite
            else { continue }
            if expires > 1_000_000_000_000 { expires /= 1000 }
            if expires > 1_000_000_000 {
                let expiry = Date(timeIntervalSince1970: expires - 5)
                if deadline == nil || expiry < deadline! { deadline = expiry }
            }
        }
        return deadline
    }

    private func urlKey(_ number: String, _ quality: String) -> String {
        "\(number):\(quality)"
    }

    private func storeUrl(_ entry: CachedAudio) {
        let key = urlKey(entry.number, entry.quality)
        if urls[key] == nil { urlOrder.append(key) }
        urls[key] = entry
        while urls.count > Self.maxUrlCacheEntries {
            urls.removeValue(forKey: urlOrder.removeFirst())
        }
    }

    /// Simplified upstream `resolve`: direct play URLs first (playUrl64/32,
    /// then the encrypted playUrlList when logged in), paid endpoint as the
    /// fallback. No quota consultation (see file header).
    /// Batch 33: the wrapper logs resolve failures (one line, with the
    /// Xmly error code — which is also the failing step — and the HTTP
    /// status when the request layer raised one), then rethrows. The
    /// only callers are the player's loadCurrent and its prefetcher,
    /// so this is exactly the playback resolve path; the quality
    /// menu's availableQualities() does not go through here and
    /// stays unlogged.
    func resolve(trackId: String, force: Bool = false, preferCached: Bool = false,
                 quality requestedQuality: String? = nil) async throws -> ResolvedAudio {
        do {
            return try await resolveImpl(trackId: trackId, force: force,
                                         preferCached: preferCached,
                                         quality: requestedQuality)
        } catch {
            AppLog.error(.resolve, "解析失败 trackId=\(trackId) \(AppLog.errorDetail(error))")
            throw error
        }
    }

    private func resolveImpl(trackId: String, force: Bool = false, preferCached: Bool = false,
                             quality requestedQuality: String? = nil) async throws -> ResolvedAudio {
        if closed {
            throw XmlyException(code: "client_closed", message: "连接已关闭",
                                definitive: true)
        }
        let wanted = requestedQuality ?? quality
        if wanted != "auto" && !Self.qualities.contains(wanted) {
            throw XmlyException(code: "invalid_quality", message: "音质设置无效",
                                definitive: true)
        }
        let number = try xmlyIdentifier(trackId)
        if force {
            for key in urlOrder.filter({ urls[$0]?.number == number
                                          && (wanted == "auto" || urls[$0]?.quality == wanted) }) {
                urls.removeValue(forKey: key)
            }
            urlOrder.removeAll { urls[$0] == nil }
        }
        if preferCached && !force && !expired {
            for candidate in wanted == "auto" ? Self.qualities : [wanted] {
                guard let entry = urls[urlKey(number, candidate)],
                      entry.verified, let cachedTrack = entry.track,
                      entry.deadline == nil || entry.deadline! > Date()
                else { continue }
                if credentials == nil && entry.track?.isPaid == true
                    && entry.track?.isAuthorized != true { continue }
                // Batch 14: even on the cached-URL fast path, leave
                // the menu a tier list derived from what is cached
                // for this track (the full resolve below overwrites
                // it with the authoritative candidate set).
                if resolvedQualities[number] == nil {
                    let cachedTiers = Self.qualities.filter {
                        urls[urlKey(number, $0)] != nil
                    }
                    if !cachedTiers.isEmpty {
                        resolvedQualities[number] = cachedTiers
                    }
                }
                remember(cachedTrack)
                // Batch 41: provenance for the playback log — a
                // cached-URL play that later 404s reads very
                // differently from a fresh resolve that 404s.
                AppLog.info(.resolve, "解析走缓存 trackId=\(trackId) quality=\(candidate) url=\(AppLog.redactURL(entry.uri))")
                return makeResolvedAudio(entry: entry, track: cachedTrack)
            }
        }
        let info = try await trackInfo(number)
        try Self.matchingId(info, number: number)
        // Upstream re-fetches baseInfo with a quota reward at this point when
        // the track is paid and unauthorized; dropped with the quota system —
        // membership authorization is expected to be present already, and
        // the pay endpoint below is the remaining fallback.
        if info["isPreview"] == .bool(true) || info["isTrial"] == .bool(true) {
            throw XmlyException(code: "preview_only",
                                message: "仅获得试听音频，不能下载完整声音",
                                definitive: true)
        }
        let track = withCatalogueMetadata(try Track(fromApi: info))
        let candidates = try await collectCandidates(
            number: number, info: info, track: track)
        // Batch 14: cache the exact candidate set for the quality
        // menu (availableQualities reads it back, same-source).
        resolvedQualities[number] = Self.qualities.filter { name in
            candidates.contains { $0.0 == name }
        }
        if candidates.isEmpty {
            throw XmlyException(code: "permission_denied",
                                message: "当前没有获得完整音频地址，请检查听时与版权权限",
                                definitive: true)
        }
        let chosen = (wanted != "auto" && candidates.contains { $0.0 == wanted })
            ? wanted
            : Self.qualities.first { qualityName in candidates.contains { $0.0 == qualityName } }!
        let uri = candidates.first { $0.0 == chosen }!.1
        // Batch 41: provenance for the playback log — which
        // source produced the chosen URL (direct playUrl64/32,
        // encrypted playUrlList, or the paid-endpoint fallback)
        // and what else was on offer.
        let chosenSource = candidates.first { $0.0 == chosen }!.2
        let offered = candidates.map { "\($0.0)/\($0.2)" }.joined(separator: ",")
        AppLog.info(.resolve, "解析新取 trackId=\(trackId) quality=\(chosen) source=\(chosenSource) candidates=\(offered) url=\(AppLog.redactURL(uri))")
        if uri.path.lowercased().contains("_preview_") {
            throw XmlyException(code: "preview_only",
                                message: "服务器仅提供试听音频", definitive: true)
        }
        let entry = CachedAudio(number: number, quality: chosen, uri: uri,
                                deadline: Self.urlDeadline(uri),
                                verified: true, track: track)
        if !closed && !expired { storeUrl(entry) }
        remember(track)
        return makeResolvedAudio(entry: entry, track: track)
    }

    /// The candidate collection resolve() picks from, extracted
    /// verbatim in batch 14 so availableQualities() can run the very
    /// same path: playUrl64 / playUrl32 direct links first, then the
    /// encrypted playUrlList that only logged-in (signed baseInfo)
    /// responses carry, then — when nothing else yielded a candidate
    /// and the track is paid — the paid endpoint fallback, whose tier
    /// (m4a_64 / mp3_64) only exists behind that separate pay request.
    /// Batch 11's availableQualities skipped the fallback, which is
    /// why paid tracks showed no selectable tier at all.
    private func collectCandidates(number: String, info: [String: JSONValue],
                                   track: Track) async throws -> [(String, URL, String)] {
        var candidates: [(String, URL, String)] = []
        var seen = Set<String>()
        func add(_ type: String, _ value: JSONValue?, encrypted: Bool = false,
                 source: String = "direct") throws {
            guard let raw = value?.stringValue, !raw.isEmpty, !seen.contains(type)
            else { return }
            let decoded = encrypted && !raw.hasPrefix("https://") && !raw.hasPrefix("http://")
                ? try XmlyCrypto.decrypt(raw, key: XmlyCrypto.playKey) : raw
            seen.insert(type)
            candidates.append((type, try Self.mediaUri(decoded), source))
        }
        let authorized = track.isPaid == false || track.isAuthorized == true
        if authorized {
            try add("mp3_64", info["playUrl64"])
            try add("mp3_32", info["playUrl32"])
        }
        if authorized && credentials != nil {
            var urlsValue = info["playUrlList"]
            if let text = urlsValue?.stringValue,
               let data = text.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(JSONValue.self, from: data) {
                urlsValue = decoded
            }
            if let value = urlsValue, !value.isNull {
                guard case .array(let list) = value else {
                    throw XmlyException(code: "invalid_media", message: "音频列表格式无效")
                }
                for item in list {
                    guard let entry = item.objectValue,
                          let type = entry["type"]?.stringValue,
                          Self.qualities.contains(type.lowercased())
                    else { continue }
                    try add(type.lowercased(), entry["url"], encrypted: true,
                            source: "playUrlList")
                }
            }
        }
        if candidates.isEmpty && accountAvailable
            && (info["isPaid"] ?? info["is_paid"]) != .bool(false) {
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            let metadata = try await request(
                method: "GET", origin: Self.paidOrigin,
                path: "/mobile/track/pay/\(number)/ts-\(stamp)",
                query: [("device", "android")])
            let paid = try Self.paidAudio(metadata: metadata, trackId: number,
                                          albumId: track.albumId,
                                          uid: requireAccount().uid)
            if !seen.contains(paid.quality) {
                candidates.append((paid.quality, paid.uri, "paid"))
            }
        }
        return candidates
    }

    /// The quality tiers a track actually offers, best first, as raw
    /// quality names — the data behind the player's quality switcher.
    /// Batch 14 made this same-source with playback: resolve() caches
    /// the exact candidate set it picked from (paid fallback included)
    /// and that cache is served first; only a track that has not been
    /// resolved yet goes through the identical collection path here
    /// (signed baseInfo via trackInfo + collectCandidates).
    func availableQualities(trackId: String) async throws -> [String] {
        if closed {
            throw XmlyException(code: "client_closed", message: "连接已关闭",
                                definitive: true)
        }
        let number = try xmlyIdentifier(trackId)
        if let cached = resolvedQualities[number], !cached.isEmpty {
            return cached
        }
        let info = try await trackInfo(number)
        try Self.matchingId(info, number: number)
        // Same gate as resolve(): preview/trial audio has no real
        // tiers to offer.
        if info["isPreview"] == .bool(true) || info["isTrial"] == .bool(true) {
            throw XmlyException(code: "preview_only",
                                message: "仅获得试听音频，不能下载完整声音",
                                definitive: true)
        }
        let track = withCatalogueMetadata(try Track(fromApi: info))
        let candidates = try await collectCandidates(
            number: number, info: info, track: track)
        let tiers = Self.qualities.filter { name in
            candidates.contains { $0.0 == name }
        }
        if !tiers.isEmpty { resolvedQualities[number] = tiers }
        return tiers
    }

    private func makeResolvedAudio(entry: CachedAudio, track: Track) -> ResolvedAudio {
        ResolvedAudio(
            uri: entry.uri, requiresReward: false, track: track,
            actualQuality: entry.quality, accountIdentity: identity,
            expiresAt: entry.deadline,
            cacheFinalUri: { [weak self, weak entry] finalUri in
                guard let self, let entry,
                      let validated = try? Self.mediaUri(finalUri.absoluteString)
                else { return nil }
                let deadline = Self.urlDeadline(validated, initial: entry.deadline)
                if !self.closed && !self.expired
                    && self.urls[self.urlKey(entry.number, entry.quality)] === entry {
                    if let deadline, deadline <= Date() {
                        self.urls.removeValue(forKey: self.urlKey(entry.number, entry.quality))
                    } else {
                        entry.uri = validated
                        entry.deadline = deadline
                        entry.verified = true
                    }
                }
                return deadline
            },
            invalidateCachedUri: { [weak self, weak entry] in
                guard let self, let entry else { return }
                if self.urls[self.urlKey(entry.number, entry.quality)] === entry {
                    self.urls.removeValue(forKey: self.urlKey(entry.number, entry.quality))
                }
            })
    }

    // MARK: userProfile (upstream XmlyProfile, batch 3)

    /// Upstream `XmlyProfile.load`: the public home-page profile for a uid
    /// (nickname + avatar). This is the only account-info endpoint upstream
    /// uses — upstream never fetches a membership/VIP status, so `isVip`
    /// below is a conservative probe of the homePage payload and stays nil
    /// unless the payload actually carries such a flag (UNCERTAIN: confirm
    /// the real field name from a logged-in response on device).
    func userProfile(uid rawUid: String) async throws -> AccountProfile {
        guard xmlyFullMatch(rawUid, pattern: #"^[1-9][0-9]{0,19}$"#) else {
            throw XmlyException(code: "invalid_id", message: "账号 UID 必须是正整数",
                                definitive: true)
        }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let response = try await request(
            method: "GET", origin: Self.mobile,
            path: "/fmobile-user/homePage/ts-\(stamp)",
            query: [("device", "android"), ("uid", rawUid)])
        // request() already enforced ret == "0" for the mobile origin;
        // upstream additionally pins the echoed uid.
        guard xmlyText(response["uid"]) == rawUid else {
            throw XmlyException(code: "invalid_profile",
                                message: "公开账号资料格式或 UID 不匹配")
        }
        let nicknameRaw = response["nickname"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return AccountProfile(
            uid: rawUid,
            nickname: (nicknameRaw?.isEmpty == false) ? nicknameRaw : nil,
            avatarCandidates: Self.profileAvatars(response),
            isVip: Self.profileVipFlag(response))
    }

    /// Upstream XmlyProfile._avatar, batch-14 widened: ALL usable of
    /// mobileMiddleLogo / mobileSmallLogo / mobileLargeLogo, in that
    /// priority order, so the account page can fall back middle →
    /// small → large when one CDN variant fails to load. Validation is
    /// upstream's (no whitespace/control chars, http(s) with a host
    /// and no userinfo); batch 14 additionally upgrades every accepted
    /// URL to https — the CDN historically serves these logos over
    /// plain http, which iOS refuses to load into AsyncImage, which is
    /// why the avatar silently never appeared while the nickname
    /// (same response) rendered fine.
    private static func profileAvatars(_ response: [String: JSONValue]) -> [URL] {
        var urls: [URL] = []
        for key in ["mobileMiddleLogo", "mobileSmallLogo", "mobileLargeLogo"] {
            guard case .string(let raw)? = response[key], raw.count <= 16384,
                  !raw.unicodeScalars.contains(where: { $0.value <= 0x20 })
            else { continue }
            let text = raw.hasPrefix("//") ? "https:" + raw : raw
            guard var components = URLComponents(string: text),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil
            else { continue }
            components.scheme = "https"
            if let url = components.url { urls.append(url) }
        }
        return urls
    }

    private static func profileVipFlag(_ response: [String: JSONValue]) -> Bool? {
        for key in ["isVip", "vip", "is_vip"] {
            if case .bool(let flag)? = response[key] { return flag }
            if case .number(let number)? = response[key] { return number != 0 }
        }
        return nil
    }

    /// Upstream `invalidate`: drop cached URLs for one track, or all.
    /// Batch 14: the per-track quality-tier cache follows the URLs.
    func invalidate(trackId: String? = nil) {
        if closed { return }
        guard let trackId, !trackId.isEmpty else {
            urls.removeAll()
            urlOrder.removeAll()
            resolvedQualities.removeAll()
            return
        }
        guard let number = try? xmlyIdentifier(trackId) else { return }
        for key in urlOrder.filter({ urls[$0]?.number == number }) {
            urls.removeValue(forKey: key)
        }
        urlOrder.removeAll { urls[$0] == nil }
        resolvedQualities.removeValue(forKey: number)
    }
}
