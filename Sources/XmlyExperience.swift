import Foundation

/// Home / library service ported from upstream `lib/api/xmly_experience.dart`
/// (juzinailao/XMGO @ 3a28338, AGPL-3.0-or-later), batch-5 scope:
///
/// Ported: `channels`, `home` (lite index modules: page tabs, default
/// ranking lists, feed stream, content pool — with the promoted-card
/// `adInfo` marker filtered out of sections, the same marker upstream
/// filters in `albumSimilar`), `subscriptions`, `favorites`,
/// `isFavorite` / `isSubscribed` (full/partial membership scans),
/// `setFavorite` / `setSubscribed` / `setLiked`, `trackCounts`, and
/// `albumSkipRecommendation` (the real implementation behind batch 4's
/// `SkipRecommendationProviding`; see the conformance at the bottom).
///
/// NOT ported (phase 2, per the porting checklist): `albumSimilar`,
/// `albumIntroduction`, and the subscription `updates` feed.
///
/// Simplifications vs upstream:
/// - The membership caches were `Expando`s keyed by the client; here they
///   are instance state, which is equivalent because one XmlyExperience
///   wraps exactly one XmlyClient. Concurrent in-flight scan sharing
///   (upstream's pending-Future juggling in `isSubscribed`) is dropped:
///   scans here are strictly sequential awaits.
/// - `_SubscriptionPagination`'s HMAC page-marker diagnostics are dropped
///   (they only fed upstream's log fingerprints); the pagination guards
///   themselves (duplicate IDs, no-progress, empty page with hasMore,
///   page limit) are kept with the same error codes and messages.
/// - Account endpoints throw `login_required` when logged out, exactly
///   like upstream `_requireAccount`; callers hide the library UI then.

// MARK: - File-private parsing helpers (upstream's `_text` etc.)

private let expInvalid = XmlyException(code: "invalid_experience",
                                       message: "喜马拉雅返回的列表格式无效")

/// Upstream `_text`: strings only, everything else -> "".
private func expText(_ value: JSONValue?) -> String {
    value?.stringValue ?? ""
}

/// Upstream `_integer`: string that parses (Dart `int.tryParse`, which
/// trims whitespace) or a finite integral num, both >= 0; else nil.
private func expInteger(_ value: JSONValue?) -> Int? {
    guard let value else { return nil }
    switch value {
    case .string(let text):
        guard let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              number >= 0 else { return nil }
        return number
    case .number:
        guard value.isIntLike, let number = value.intValue, number >= 0
        else { return nil }
        return number
    default:
        return nil
    }
}

/// Upstream `_list`: an array of at most `maximum` maps, else _invalid.
private func expList(_ value: JSONValue?, maximum: Int = 500) throws -> [[String: JSONValue]] {
    guard case .array(let rows)? = value, rows.count <= maximum else { throw expInvalid }
    return try rows.map { row in
        guard case .object(let map) = row else { throw expInvalid }
        return map
    }
}

/// Upstream `_more`: `hasMore` must be a bool.
private func expMore(_ data: [String: JSONValue]) throws -> Bool {
    guard case .bool(let flag)? = data["hasMore"] else { throw expInvalid }
    return flag
}

/// Upstream `_time`: a non-negative epoch-ms up to 2115354119000.
private func expTime(_ value: JSONValue?) throws -> Int {
    guard let time = expInteger(value), time <= 2_115_354_119_000 else { throw expInvalid }
    return time
}

/// Upstream `_paging`.
private func expPaging(page: Int, size: Int) throws {
    if page < 1 || page > 10000 || size < 1 || size > 50 {
        throw XmlyException(code: "invalid_page",
                            message: "页码范围为 1..10000，每页 1..50",
                            definitive: true)
    }
}

/// Upstream `_album`: the home/library row shape -> Album.
private func expAlbum(_ row: [String: JSONValue]) throws -> Album {
    try Album(fromApi: [
        "albumId": row["albumId"] ?? .null,
        "title": row["albumTitle"] ?? .null,
        "intro": row["albumIntro"] ?? .null,
        "nickname": row["nickname"] ?? .null,
        "coverLarge": row["coverLarge"] ?? .null,
        "coverMiddle": row["coverMiddle"] ?? .null,
        "coverSmall": row["coverSmall"] ?? .null,
        "cover_url": row["albumCover"] ?? .null,
        "tracks": .number(Double(expInteger(row["trackCount"]) ?? 0)),
    ])
}

/// Upstream's score parse inside `_section`: `double.tryParse` over the
/// value's string form, kept only when finite and within 0...10.
private func expScore(_ value: JSONValue?) -> Double? {
    let score: Double?
    switch value {
    case .number(let number): score = number
    case .string(let text): score = Double(text)
    default: score = nil
    }
    guard let score, score.isFinite, score >= 0, score <= 10 else { return nil }
    return score
}

// MARK: - Service

final class XmlyExperience {
    let client: XmlyClient

    init(client: XmlyClient) {
        self.client = client
    }

    private var stamp: String { String(Int(Date().timeIntervalSince1970 * 1000)) }

    private func requireAccount() throws {
        if !client.accountAvailable {
            throw XmlyException(code: "login_required",
                                message: "登录后使用订阅、收藏和更新",
                                definitive: true)
        }
    }

    /// Upstream `_get`: GET on the mobile origin, `data` must be a map.
    private func get(_ path: String, _ query: [(String, String)],
                     account: Bool = true) async throws -> [String: JSONValue] {
        let response = try await client.request(method: "GET", origin: XmlyClient.mobile,
                                                path: path, query: query, account: account)
        guard let data = response["data"]?.objectValue else { throw expInvalid }
        return data
    }

    // MARK: albumSkipRecommendation

    /// Upstream `albumSkipRecommendation`: the server's suggested
    /// intro/outro skip for an album, or nil when the server has none.
    func albumSkipRecommendation(albumId: String) async throws -> AlbumSkipRecommendation? {
        _ = try client.context()
        let response = try await client.request(
            method: "GET", origin: XmlyClient.mobile,
            path: "/mobile-settings/v1/skipsegment/get/\(stamp)",
            query: [("albumId", try xmlyIdentifier(albumId)),
                    ("isShowRecommend", "true")],
            account: true, signed: false)
        guard let data = response["data"]?.objectValue,
              data.keys.contains("recommendSkip") else {
            throw XmlyException(code: "invalid_skip_recommendation", message: "暂时无法获取建议")
        }
        guard let raw = data["recommendSkip"], !raw.isNull else { return nil }
        guard let recommendation = raw.objectValue else {
            throw XmlyException(code: "invalid_skip_recommendation", message: "暂时无法获取建议")
        }
        // Upstream `AlbumSkipRecommendation.fromApi`: milliseconds -> seconds
        // (rounded, half away from zero like Dart), each within 0...3600.
        func seconds(_ value: JSONValue?) throws -> Int {
            guard case .number(let number)? = value, number.isFinite, number >= 0
            else {
                throw XmlyException(code: "invalid_skip_recommendation", message: "暂时无法获取建议")
            }
            let rounded = (number / 1000).rounded()
            if rounded > 3600 {
                throw XmlyException(code: "invalid_skip_recommendation", message: "暂时无法获取建议")
            }
            return Int(rounded)
        }
        return try AlbumSkipRecommendation(
            skipIntroSeconds: seconds(recommendation["recommendHeadSkip"]),
            skipOutroSeconds: seconds(recommendation["recommendHeadTail"]))
    }

    // MARK: channels / home

    /// Upstream `channels`: the lite home sub-pages (their pageIds are the
    /// inputs to `home`).
    func channels() async throws -> [HomeChannel] {
        let data = try await get("/lite-mobile/index/v1/subPages/\(stamp)", [
            ("latestTheaterViewTimestamp", "0"),
            ("theaterDefaultMark", "0"),
        ])
        var result: [HomeChannel] = []
        var ids = Set<Int>()
        for row in try expList(data["subPages"], maximum: 100) {
            let id = expInteger(row["pageId"])
            let title = expText(row["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id, id > 0, !title.isEmpty, ids.insert(id).inserted
            else { throw expInvalid }
            result.append(HomeChannel(pageId: id,
                                      categoryId: expInteger(row["categoryId"]),
                                      title: title))
        }
        return result
    }

    /// Upstream `home`: one lite-index page as sections + tabs.
    func home(pageId: Int, tabId: Int? = nil) async throws -> HomeContent {
        if pageId <= 0 || pageId > 2_147_483_647
            || (tabId != nil && (tabId! <= 0 || tabId! > 2_147_483_647)) {
            throw XmlyException(code: "invalid_page", message: "频道无效", definitive: true)
        }
        var query: [(String, String)] = [("pageId", String(pageId))]
        if let tabId { query.append(("tabId", String(tabId))) }
        let data = try await get("/lite-mobile/index/v1/modules/\(stamp)", query)
        var sections: [HomeSection] = []
        var tabs: [HomeTab] = []
        var tabIds = Set<Int>()
        for module in try expList(xmlyMap(data["modules"])["list"], maximum: 100) {
            switch module["moduleCode"]?.stringValue {
            case "pageTab":
                for row in try expList(module["list"], maximum: 100) {
                    let id = expInteger(row["tabId"])
                    let title = expText(row["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let id, id > 0, !title.isEmpty, tabIds.insert(id).inserted
                    else { throw expInvalid }
                    tabs.append(HomeTab(tabId: id, title: title))
                }
            case "rankingLists":
                for ranking in try expList(module["list"], maximum: 100) {
                    // Non-default tabs have no supported endpoint in this
                    // surface; never expose them as dead controls.
                    if ranking["isDefault"] != .bool(true) { continue }
                    let rows = try expList(ranking["list"])
                    if !rows.isEmpty {
                        sections.append(try Self.section(
                            title: expText(ranking["rankingListName"]),
                            rows: rows, ranking: true))
                    }
                }
            case "feedStream":
                var rows: [[String: JSONValue]] = []
                for item in try expList(module["list"]) {
                    if item["itemType"]?.stringValue != "ALBUM" { continue }
                    guard let inner = item["item"]?.objectValue else { throw expInvalid }
                    rows.append(inner)
                }
                if !rows.isEmpty {
                    sections.append(try Self.section(
                        title: expText(module["title"]), rows: rows,
                        moreCategoryId: expInteger(xmlyMap(data["page"])["categoryId"]) ?? 0))
                }
            case "contentPool":
                let rows = try expList(module["list"])
                if !rows.isEmpty {
                    sections.append(try Self.section(title: expText(module["title"]), rows: rows))
                }
            default:
                continue
            }
        }
        return HomeContent(sections: sections, tabs: tabs)
    }

    /// Upstream `_section`. Rows carrying an `adInfo` marker are promoted
    /// cards, not albums, and are skipped (upstream applies the same
    /// marker check in `albumSimilar`; the batch brief asks for it here).
    private static func section(title: String, rows: [[String: JSONValue]],
                                ranking: Bool = false,
                                moreCategoryId: Int? = nil) throws -> HomeSection {
        var albums: [Album] = []
        var stats: [String: HomeAlbumStats] = [:]
        var ids = Set<String>()
        for row in rows {
            if let adInfo = row["adInfo"], !adInfo.isNull { continue }
            let album = try expAlbum(row)
            if !ids.insert(album.id).inserted { continue }
            albums.append(album)
            stats[album.id] = HomeAlbumStats(
                score: expScore(row["albumScore"]),
                playCount: expInteger(row["playCount"]),
                subscribeCount: expInteger(row["subscribeCount"]),
                finished: row["isFinished"] == .bool(true))
        }
        return HomeSection(
            title: title.isEmpty ? (ranking ? "排行榜" : "推荐专辑") : title,
            albums: albums, isRanking: ranking,
            moreCategoryId: moreCategoryId, stats: stats)
    }

    // MARK: subscriptions

    /// Loaded favourite-track IDs ("xmly:"-prefixed), upstream's
    /// `_favoriteMembership` cache.
    private var favoriteMembership: Set<String>? = nil

    /// Upstream's `_SubscriptionMembership` scan state.
    private final class SubscriptionScan {
        var ids = Set<String>()
        var page = 1
        var complete = false
    }
    private var subscriptionScan: SubscriptionScan? = nil

    /// Upstream `invalidateLibrary`.
    func invalidateLibrary() {
        favoriteMembership = nil
        subscriptionScan = nil
    }

    /// Upstream `subscriptions` (a page-1 call restarts the membership scan).
    func subscriptions(page: Int = 1, pageSize: Int = 30) async throws -> SubscriptionPage {
        if page == 1 { subscriptionScan = nil }
        return try await subscriptionsPage(page: page, pageSize: pageSize)
    }

    private func subscriptionsPage(page: Int, pageSize: Int) async throws -> SubscriptionPage {
        try requireAccount()
        try expPaging(page: page, size: pageSize)
        let response = try await client.request(
            method: "GET", origin: XmlyClient.mobile,
            path: "/fsubscribe-web/subscribe/comprehensive/rank/\(stamp)",
            // sign=2 refreshes the first page even when pageId > 1.
            query: [("pageId", String(page)),
                    ("sign", page == 1 ? "2" : "1"),
                    ("size", String(pageSize))])
        guard let data = response["data"]?.objectValue else { throw expInvalid }
        let rows = try expList(data["albumResults"], maximum: pageSize)
        var items: [SubscriptionItem] = []
        var ids = Set<String>()
        for row in rows {
            let album = try expAlbum(row)
            if !ids.insert(album.id).inserted {
                throw XmlyException(code: "repeated_page", message: "订阅列表重复，请刷新后重试")
            }
            guard let unread = expInteger(row["unreadNum"]) else { throw expInvalid }
            items.append(SubscriptionItem(
                album: album,
                latestTitle: expText(row["trackTitle"]),
                unreadCount: unread,
                updatedAt: try expTime(row["lastUpdateAt"] ?? .number(0))))
        }
        let more = try expMore(data)
        if more && items.isEmpty { throw expInvalid }
        return SubscriptionPage(items: items, hasMore: more)
    }

    private func loadSubscriptionPage(_ scan: SubscriptionScan) async throws {
        if scan.page > 10000 {
            throw XmlyException(code: "page_limit", message: "列表超出读取范围，无法确认状态")
        }
        let result = try await subscriptionsPage(page: scan.page, pageSize: 30)
        let before = scan.ids.count
        for item in result.items { scan.ids.insert(item.album.id) }
        if (!result.items.isEmpty || result.hasMore) && scan.ids.count == before {
            throw XmlyException(code: "repeated_page", message: "列表分页未前进，请刷新后重试")
        }
        scan.complete = !result.hasMore
        scan.page += 1
    }

    /// Upstream `isSubscribed`: a partial scan can confirm membership,
    /// never absence — pages are loaded until the ID appears or the list
    /// is complete.
    func isSubscribed(albumId: String) async throws -> Bool {
        let id = try xmlyIdentifier(albumId)
        while true {
            try requireAccount()
            let scan: SubscriptionScan
            if let existing = subscriptionScan {
                scan = existing
            } else {
                let fresh = SubscriptionScan()
                subscriptionScan = fresh
                scan = fresh
            }
            if scan.ids.contains(id) { return true }
            if scan.complete { return false }
            try await loadSubscriptionPage(scan)
        }
    }

    /// Upstream `setSubscribed`.
    func setSubscribed(albumId: String, subscribed: Bool) async throws {
        try requireAccount()
        let id = try xmlyIdentifier(albumId)
        do {
            _ = try await client.request(
                method: "POST", origin: XmlyClient.mobile,
                path: subscribed
                    ? "/subscribe/album-subscribe/and/ask-anchor-info"
                    : "/subscribe/album/subscribe/delete",
                data: ["albumId": .string(id)], form: true)
        } catch {
            subscriptionScan = nil
            throw error
        }
        subscriptionScan = nil
    }

    // MARK: favorites

    /// Upstream `favorites` (a page-1 call restarts the membership scan).
    func favorites(page: Int = 1, pageSize: Int = 30) async throws -> FavoritePage {
        if page == 1 { favoriteMembership = nil }
        return try await favoritesPage(page: page, pageSize: pageSize)
    }

    private func favoritesPage(page: Int, pageSize: Int) async throws -> FavoritePage {
        try requireAccount()
        try expPaging(page: page, size: pageSize)
        let data = try await get("/lite-mobile/like/v1/user-likes", [
            ("pageId", String(page)),
            ("pageSize", String(pageSize)),
        ])
        let maxPage = expInteger(data["maxPageId"])
        // Lite returns zeroed pagination for an empty favorite library,
        // including pageId/pageSize, regardless of the requested first page.
        if page == 1,
           expInteger(data["pageId"]) == 0,
           expInteger(data["pageSize"]) == 0,
           maxPage == 0,
           expInteger(data["totalCount"]) == 0,
           data["dataList"]?.arrayValue?.isEmpty == true {
            return FavoritePage(items: [], hasMore: false)
        }
        guard expInteger(data["pageId"]) == page,
              expInteger(data["pageSize"]) == pageSize,
              let maxPage else { throw expInvalid }
        var items: [Track] = []
        var ids = Set<String>()
        for row in try expList(data["dataList"], maximum: pageSize) {
            if expInteger(row["resourceType"]) != 1 { throw expInvalid }
            var merged = row
            merged["isPaid"] = row["paid"] ?? .null
            merged["isAuthorized"] = row["authorized"] ?? .null
            let track = try Track(fromApi: merged)
            if track.albumId.isEmpty { throw expInvalid }
            if !ids.insert(track.id).inserted {
                throw XmlyException(code: "repeated_page", message: "收藏列表重复，请刷新后重试")
            }
            items.append(track)
        }
        let more = page < maxPage
        if (more && items.isEmpty) || (!items.isEmpty && page > maxPage) {
            throw expInvalid
        }
        return FavoritePage(items: items, hasMore: more)
    }

    private func loadMembership() async throws -> Set<String> {
        var seen = Set<String>()
        for page in 1...10000 {
            let result = try await favoritesPage(page: page, pageSize: 30)
            let ids = result.items.map(\.id)
            let before = seen.count
            seen.formUnion(ids)
            if (!ids.isEmpty || result.hasMore) && seen.count == before {
                throw XmlyException(code: "repeated_page", message: "列表分页未前进，请刷新后重试")
            }
            if !result.hasMore { return seen }
        }
        throw XmlyException(code: "page_limit", message: "列表超出读取范围，无法确认状态")
    }

    private func membership() async throws -> Set<String> {
        try requireAccount()
        if let cached = favoriteMembership { return cached }
        let loaded = try await loadMembership()
        try requireAccount()
        favoriteMembership = loaded
        return loaded
    }

    /// Upstream `isFavorite`.
    func isFavorite(trackId: String) async throws -> Bool {
        try requireAccount()
        let id = "xmly:" + (try xmlyIdentifier(trackId))
        return try await membership().contains(id)
    }

    /// Upstream `setFavorite`: resolves the track's album first when the
    /// passed track does not carry one.
    func setFavorite(track: Track, favorite: Bool) async throws {
        try requireAccount()
        let trackId = try xmlyIdentifier(track.id)
        var album = track.albumId
        if album.isEmpty {
            let enriched = try await client.track(trackId: trackId, force: true)
            if enriched.number != trackId {
                throw XmlyException(code: "id_mismatch",
                                    message: "返回的声音 ID 不匹配", definitive: true)
            }
            album = enriched.albumId
            try requireAccount()
        }
        let albumId = try xmlyIdentifier(album)
        do {
            _ = try await client.request(
                method: "POST", origin: XmlyClient.mobile,
                path: favorite ? "/lite-mobile/like/v1/like" : "/lite-mobile/like/v1/dislike",
                data: ["resourceId": .string(trackId),
                       "albumId": .string(albumId),
                       "resourceType": .string("1")],
                form: true)
        } catch {
            favoriteMembership = nil
            throw error
        }
        favoriteMembership = nil
    }

    /// Upstream `setLiked` (the playpage favourite toggle; distinct from
    /// the library like above, as upstream keeps both).
    func setLiked(track: Track, liked: Bool) async throws {
        try requireAccount()
        _ = try await client.request(
            method: "POST", origin: XmlyClient.mobile,
            path: "/favourite-business/favorite/track",
            data: ["trackId": .string(try xmlyIdentifier(track.id)),
                   "playTime": .string("1"),
                   "favorite": .string(liked ? "true" : "false")],
            form: true)
    }

    /// Upstream `trackCounts`: like/favourite counts from the signed
    /// playpage payload.
    func trackCounts(trackId: String) async throws -> (likes: Int?, favorites: Int?) {
        try requireAccount()
        let number = try xmlyIdentifier(trackId)
        let response = try await client.request(
            method: "GET", origin: XmlyClient.mobile,
            path: "/fmobile-track/fmobile/track/playpage/\(number)/ts-\(stamp)",
            query: [("device", "android"), ("trackId", number)],
            signed: true)
        if expInteger(response["ret"]) != 0 { throw expInvalid }
        let info = xmlyMap(response["trackInfo"])
        if try xmlyIdentifier(xmlyText(info["trackId"])) != number {
            throw XmlyException(code: "id_mismatch", message: "返回的声音 ID 不匹配")
        }
        func count(_ value: JSONValue?) -> Int? {
            // Dart: `value is int && value >= 0`; see Models.swift for the
            // isIntLike approximation of Dart's int/double split.
            guard let value, value.isIntLike, let number = value.intValue,
                  number >= 0 else { return nil }
            return number
        }
        return (likes: count(info["likes"]), favorites: count(info["likeCount"]))
    }
}

// MARK: - SkipRecommendationProviding (batch 4 interface, wired here)

extension XmlyExperience: SkipRecommendationProviding {
    /// PlayerEngine-facing adapter: any failure (logged out, server has no
    /// usable suggestion) reads as "no recommendation", matching the
    /// provider contract batch 4 left.
    func recommendation(albumId: String) async -> AlbumSkipRecommendation? {
        try? await albumSkipRecommendation(albumId: albumId)
    }
}
