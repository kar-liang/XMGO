import Foundation

/// Anchor service ported from upstream `lib/api/xmly_anchor.dart`
/// (juzinailao/XMGO @ 3a28338, AGPL-3.0-or-later), phase 2 batch 1:
///
/// Ported in full: `albumAnchor` / `trackAnchor` (album/track -> anchor
/// uid), `profile` (mobile artist homepage when logged in, web
/// `/revision/user/basic` anonymously — upstream's split), `isFollowing`
/// / `setFollowing` (signed `/fans/follow` POST), `albums` (mobile
/// artist album cards when logged in, web/PC pub lists anonymously),
/// `tracks` (public welfare endpoint), `following` (the web followings
/// list), and the `allAlbums` / `allTracks` full-catalogue walkers on
/// top of the shared `_all` / `_content` helpers with upstream's
/// paging validation (offset/stride checks, repeated-page and
/// catalogue-changed guards).
///
/// Simplifications vs upstream:
/// - `_withAlbumDates` enriches sequentially instead of with 4
///   concurrent workers; the result (and its failure behaviour) is the
///   same, only slower on very large catalogues.
/// - Public reads stay anonymous (account: false) exactly like
///   upstream; the mobile relations use the account.

// MARK: - File-private parsing helpers (upstream's statics)

private let anchorInvalid = XmlyException(code: "invalid_anchor",
                                          message: "主播资料暂时无法读取，请重试")

/// JSON null and a missing key are the same thing in Dart maps.
private func present(_ value: JSONValue?) -> JSONValue? {
    guard let value, !value.isNull else { return nil }
    return value
}

/// Upstream `_text`: strings only, trimmed.
private func anchorText(_ value: JSONValue?) -> String {
    present(value)?.stringValue?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

/// Upstream `_count`: an all-digits string or a finite integral num,
/// both >= 0; anything else -> nil (unlike the defaulting `_count`s).
private func anchorCount(_ value: JSONValue?) -> Int? {
    guard let value = present(value) else { return nil }
    switch value {
    case .string(let text):
        guard !text.isEmpty,
              text.allSatisfy({ $0.isNumber && $0.isASCII }) else { return nil }
        return Int(text)
    case .number:
        guard value.isIntLike, let number = value.intValue, number >= 0
        else { return nil }
        return number
    default:
        return nil
    }
}

/// Upstream `_image` (string form): protocol-relative and xmcdn
/// storage-relative paths are normalised to https://imagev2.xmcdn.com,
/// plain http on xmcdn hosts is upgraded to https.
private func anchorImageString(_ text: String) -> URL? {
    if text.isEmpty || text.count > 16384
        || text.range(of: "[\\x00-\\x20]", options: .regularExpression) != nil {
        return nil
    }
    var normalized = text
    if text.hasPrefix("//") {
        normalized = "https:" + text
    } else if text.hasPrefix("storages/")
                || text.range(of: "^group[0-9]+/", options: .regularExpression) != nil {
        normalized = "https://imagev2.xmcdn.com/" + text
    }
    guard var components = URLComponents(string: normalized),
          let scheme = components.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = components.host, !host.isEmpty,
          components.user == nil, components.password == nil
    else { return nil }
    if scheme == "http" && (host == "xmcdn.com" || host.hasSuffix(".xmcdn.com")) {
        components.scheme = "https"
    }
    return components.url
}

/// Upstream `_image`.
private func anchorImage(_ value: JSONValue?) -> URL? {
    anchorImageString(anchorText(value))
}

/// Upstream `_mobileImage`: full URLs delegate to `_image`; bare
/// group/storages paths are joined onto the image CDN after strict
/// shape checks.
private func mobileImage(_ value: JSONValue?) -> URL? {
    let text = anchorText(value)
    if text.isEmpty { return nil }
    if text.hasPrefix("https://") || text.hasPrefix("http://")
        || text.hasPrefix("//") {
        return anchorImageString(text)
    }
    guard text.range(of: "^(?:group[0-9]+|storages)/", options: .regularExpression) != nil,
          !text.contains("\\"),
          !text.split(separator: "/").contains(".."),
          text.range(of: "[\\x00-\\x20?#]", options: .regularExpression) == nil
    else { return nil }
    return anchorImageString("https://imagev2.xmcdn.com/" + text)
}

/// Dart `a ?? b ?? c` over JSON-nullable fields.
private func firstPresent(_ map: [String: JSONValue],
                          _ keys: [String]) -> JSONValue? {
    for key in keys {
        if let value = present(map[key]) { return value }
    }
    return nil
}

/// Upstream's province/city join: non-empty parts, de-duplicated,
/// joined with " · ".
private func anchorLocation(_ province: JSONValue?,
                            _ city: JSONValue?) -> String {
    var parts: [String] = []
    for part in [anchorText(province), anchorText(city)] {
        if !part.isEmpty && !parts.contains(part) { parts.append(part) }
    }
    return parts.joined(separator: " · ")
}

// MARK: - Service

final class XmlyAnchor {
    let client: XmlyClient

    init(client: XmlyClient) {
        self.client = client
    }

    static let pageSize = 20

    /// Upstream `_albumDates` cache (per service instance here).
    private var albumDates: [String: Date] = [:]

    private var stamp: String { String(Int(Date().timeIntervalSince1970 * 1000)) }

    /// Upstream `_get`: anonymous GET on the web (or PC) origin; `data`
    /// must be a map.
    private func get(_ path: String, _ query: [(String, String)],
                     pc: Bool = false) async throws -> [String: JSONValue] {
        let response = try await client.request(
            method: "GET",
            origin: pc ? XmlyClient.pcOrigin : XmlyClient.searchOrigin,
            path: path, query: query, account: false, signed: false)
        guard let data = response["data"]?.objectValue else {
            throw anchorInvalid
        }
        return data
    }

    /// Upstream `albumAnchor`: the anchor uid behind an album.
    func albumAnchor(albumId: String) async throws -> String {
        let id = try xmlyIdentifier(albumId)
        let data = try await get("/revision/album/v1/simple",
                                 [("albumId", id)])
        if xmlyText(data["albumId"]) != id { throw anchorInvalid }
        let main = xmlyMap(data["albumPageMainInfo"])
        guard let uid = xmlyPositive(main["anchorUid"]) else {
            throw anchorInvalid
        }
        return try xmlyIdentifier(String(uid))
    }

    /// Upstream `trackAnchor`: the anchor uid behind a track.
    func trackAnchor(trackId: String) async throws -> String {
        let id = try xmlyIdentifier(trackId)
        let data = try await get("/revision/track/simple",
                                 [("trackId", id)])
        let track = xmlyMap(data["trackInfo"])
        if xmlyText(track["trackId"]) != id { throw anchorInvalid }
        guard let uid = xmlyPositive(track["anchorUid"]) else {
            throw anchorInvalid
        }
        return try xmlyIdentifier(String(uid))
    }

    /// Upstream `_mobileAnchorInfo`: the ArtistPageAnchorInfoModule
    /// card row from the mobile artist homepage.
    private func mobileAnchorInfo(_ uid: String) async throws -> [String: JSONValue] {
        let response = try await client.request(
            method: "GET", origin: XmlyClient.mobile,
            path: "/mobile-user/v3/artist/homepage/ts-\(stamp)",
            query: [("toUid", uid)])
        guard case .array(let cards)? = present(xmlyMap(response["data"])["cards"])
        else { throw anchorInvalid }
        for card in cards {
            let module = xmlyMap(card)
            if module["cardType"] != .string("ArtistPageAnchorInfoModule") {
                continue
            }
            guard case .array(let body)? = present(module["body"]),
                  body.count == 1 else { throw anchorInvalid }
            let row = xmlyMap(body[0])
            if xmlyText(row["id"]) != uid
                || xmlyText(xmlyMap(row["anchorExt"])["anchorUid"]) != uid {
                throw anchorInvalid
            }
            return row
        }
        throw anchorInvalid
    }

    /// Upstream `profile`: the rich mobile homepage when logged in,
    /// the public web basic record otherwise.
    func profile(uid: String) async throws -> AnchorProfile {
        let id = try xmlyIdentifier(uid)
        if client.credentials != nil {
            let row = try await mobileAnchorInfo(id)
            let ext = xmlyMap(row["anchorExt"])
            let counts = xmlyMap(row["count"])
            let verify = xmlyMap(ext["verify"])
            let nickname = anchorText(row["title"])
            if nickname.isEmpty { throw anchorInvalid }
            return AnchorProfile(
                uid: id,
                nickname: nickname,
                avatar: mobileImage(row["cover"]),
                intro: anchorText(row["summary"]),
                verification: anchorText(verify["ptitle"]),
                verified: verify["isVerified"] == .bool(true),
                level: xmlyPositive(ext["anchorGrade"]),
                location: anchorLocation(ext["province"], ext["city"]),
                fans: anchorCount(counts["anchorFansCount"]),
                following: anchorCount(counts["anchorFolloweeCount"]),
                albums: anchorCount(counts["anchorAlbumCount"]),
                tracks: anchorCount(counts["anchorTrackCount"]))
        }
        let data = try await get("/revision/user/basic", [("uid", id)])
        if xmlyText(data["uid"]) != id { throw anchorInvalid }
        let nickname = anchorText(data["nickName"])
        if nickname.isEmpty { throw anchorInvalid }
        return AnchorProfile(
            uid: id,
            nickname: nickname,
            avatar: anchorImage(data["cover"]),
            background: anchorImage(data["background"]),
            intro: anchorText(firstPresent(
                data, ["description", "personalSignature", "intro"])),
            verification: anchorText(data["personalDescription"]),
            verified: (anchorCount(data["logoType"]) ?? 0) > 0,
            level: xmlyPositive(data["mvpGrade"]),
            location: anchorLocation(data["province"], data["city"]),
            fans: anchorCount(data["fansCount"]),
            following: anchorCount(data["followingCount"]),
            albums: anchorCount(data["albumsCount"]),
            tracks: anchorCount(data["tracksCount"]))
    }

    /// Upstream `isFollowing` (login required; the status only exists
    /// on the mobile homepage payload).
    func isFollowing(uid: String) async throws -> Bool {
        if client.credentials == nil {
            throw XmlyException(code: "login_required",
                                message: "请先登录后关注主播")
        }
        let id = try xmlyIdentifier(uid)
        let data = try await mobileAnchorInfo(id)
        guard case .bool(let followed)? = present(xmlyMap(data["interact"])["isFollowed"])
        else {
            throw XmlyException(code: "follow_status_unavailable",
                                message: "移动端未返回关注状态，请重试")
        }
        return followed
    }

    /// Upstream `setFollowing`: signed follow/unfollow POST.
    func setFollowing(uid: String, following: Bool) async throws {
        guard let credentials = client.credentials else {
            throw XmlyException(code: "login_required",
                                message: "请先登录后关注主播")
        }
        let id = try xmlyIdentifier(uid)
        if id == credentials.uid {
            throw XmlyException(code: "invalid_anchor",
                                message: "不能关注自己")
        }
        _ = try await client.request(
            method: "POST", origin: XmlyClient.mobile,
            path: "/fans/follow",
            data: [
                "isFollow": .bool(following),
                "subBizType": .number(1),
                "toUid": .string(id),
                "bizType": .number(11),
            ],
            signed: true, form: true)
    }

    /// Upstream `albums`: mobile artist album cards (12-slot stride)
    /// when logged in; the web pub list (or its PC variant at the
    /// default page size) anonymously.
    func albums(uid: String, page: Int = 1,
                pageSize: Int = 10) async throws -> AnchorContentPage<AnchorAlbum> {
        if client.credentials != nil {
            if page < 1 || page > 10000 || pageSize < 1 || pageSize > 100 {
                throw XmlyException(code: "invalid_page",
                                    message: "无法继续翻页，请刷新后重试")
            }
            let id = try xmlyIdentifier(uid)
            let response = try await client.request(
                method: "GET", origin: XmlyClient.mobile,
                path: "/mobile-user/v3/artist/album/ts-\(stamp)",
                query: [("toUid", id),
                        ("pageId", String(page)),
                        ("orderBy", "0"),
                        ("finishStatus", "0"),
                        ("paidType", "0")])
            let data = xmlyMap(response["data"])
            let card = xmlyMap(data["card"])
            // Mobile pages always advance twelve slots, even on the
            // short last page (upstream comment).
            let stride = 12
            if anchorCount(data["offset"]) != page * stride {
                throw XmlyException(code: "repeated_page",
                                    message: "列表分页未前进，请刷新后重试")
            }
            if card["cardType"] != .string("ArtistPageAllAlbumListModule") {
                throw anchorInvalid
            }
            var rows: [JSONValue] = []
            if let rawBody = present(card["body"]) {
                guard case .array(let list) = rawBody else {
                    throw anchorInvalid
                }
                rows = list
            }
            let hasMore = card["hasMore"]
            var hasMoreIsBool = false
            if case .some(.bool) = present(hasMore) { hasMoreIsBool = true }
            let total = anchorCount(
                xmlyMap(xmlyMap(card["header"])["count"])["anchorAlbumCount"])
            if rows.count > stride
                || (present(card["body"]) != nil
                    && (!hasMoreIsBool || total == nil)) {
                throw anchorInvalid
            }
            var items: [AnchorAlbum] = []
            for value in rows {
                let row = xmlyMap(value)
                let ext = xmlyMap(row["albumExt"])
                let number = xmlyPositive(row["id"])
                guard let number,
                      xmlyText(ext["albumId"]) == String(number),
                      !anchorText(row["title"]).isEmpty else {
                    throw anchorInvalid
                }
                let counts = xmlyMap(row["count"])
                let album = try Album(fromApi: [
                    "albumId": .string(String(number)),
                    "uid": .string(id),
                    "title": row["title"] ?? .null,
                    "cover_url": mobileImage(row["cover"])
                        .map { JSONValue.string($0.absoluteString) } ?? .null,
                    "intro": row["summary"] ?? .null,
                    "isPaid": ext["isPaid"] ?? .null,
                    "isFinished": ext["isFinished"] ?? .null,
                    "tracks": counts["albumTrackCount"] ?? .null,
                ])
                items.append(AnchorAlbum(
                    album: album,
                    playCount: anchorCount(counts["albumPlayTimesCount"])))
            }
            return AnchorContentPage(
                items: items,
                page: page,
                // The server can leave hasMore true on a three-item
                // final page (upstream comment).
                hasMore: hasMore == .bool(true)
                    && (total == nil || page * stride < total!),
                pageSize: stride,
                total: total,
                reportedTotal: total)
        }

        let pc = pageSize == 10
        return try await content(
            uid: uid, page: page,
            path: pc ? "/simple-revision-for-pc/user/pub" : "/revision/user/pub",
            key: "albumList",
            requestedSize: pageSize,
            filters: [("orderType", "2")],
            pc: pc
        ) { row in
            var amended = row
            let rawId = present(row["id"]) ?? present(row["albumId"])
            amended["albumId"] = .string(try xmlyIdentifier(xmlyText(rawId)))
            amended["uid"] = present(row["anchorUid"]) ?? present(row["uid"]) ?? .null
            amended["nickname"] = row["anchorNickName"] ?? .null
            amended["cover_url"] = anchorImage(row["coverPath"])
                .map { JSONValue.string($0.absoluteString) } ?? .null
            amended["intro"] = row["description"] ?? .null
            amended["tracks"] = .number(
                Double(anchorCount(row["trackCount"]) ?? 0))
            return AnchorAlbum(
                album: try Album(fromApi: amended),
                playCount: anchorCount(row["playCount"]))
        }
    }

    /// Upstream `tracks`: the public welfare anchor-tracks list
    /// (anonymous; the total is capped at 5000 like upstream).
    func tracks(uid: String, page: Int = 1,
                pageSize: Int = XmlyAnchor.pageSize) async throws -> AnchorContentPage<Track> {
        if page < 1 || page > 10000 || pageSize < 1 || pageSize > 100 {
            throw XmlyException(code: "invalid_page",
                                message: "无法继续翻页，请刷新后重试")
        }
        let id = try xmlyIdentifier(uid)
        let response = try await client.request(
            method: "GET", origin: XmlyClient.welfare,
            path: "/m-revision/common/anchor/queryAnchorTracksByPage",
            query: [("anchorId", id),
                    ("page", String(page)),
                    ("pageSize", String(pageSize)),
                    ("asc", "false")],
            account: false)
        let data = xmlyMap(response["data"])
        let returnedSize = anchorCount(data["pageSize"])
        if anchorCount(data["page"]) != page
            || returnedSize == nil || returnedSize! > pageSize {
            throw XmlyException(code: "repeated_page",
                                message: "列表分页未前进，请刷新后重试")
        }
        let reportedTotal = anchorCount(data["totalCount"])
        guard case .array(let rows)? = present(data["trackDetailInfos"]),
              rows.count <= pageSize,
              returnedSize == pageSize || returnedSize == rows.count,
              let reportedTotal else {
            throw anchorInvalid
        }
        let total = min(reportedTotal, 5000)
        var items: [Track] = []
        for raw in rows {
            guard case .object(let row) = raw else { throw anchorInvalid }
            let info = xmlyMap(row["trackInfo"])
            let stats = xmlyMap(row["statCountInfo"])
            let number = xmlyPositive(info["id"])
            let createdTime = xmlyPositive(info["createdTime"])
            guard let number, let createdTime,
                  xmlyText(row["id"]) == String(number),
                  xmlyText(info["anchorId"]) == id,
                  createdTime <= 8_640_000_000_000_000,
                  !anchorText(info["title"]).isEmpty else {
                throw anchorInvalid
            }
            var amended = info
            amended["trackId"] = .number(Double(number))
            amended["uid"] = .string(id)
            amended["cover_url"] = mobileImage(info["cover"])
                .map { JSONValue.string($0.absoluteString) } ?? .null
            // These public raw fields already survive Track
            // serialization (upstream comment).
            amended["date"] = .number(Double(createdTime))
            amended["play"] = .number(
                Double(anchorCount(stats["playCount"]) ?? 0))
            items.append(try Track(fromApi: amended))
        }
        return AnchorContentPage(
            items: items,
            page: page,
            hasMore: page * pageSize < total,
            pageSize: pageSize,
            total: total,
            reportedTotal: reportedTotal)
    }

    /// Upstream `allAlbums`: walk every album page (optionally with
    /// creation dates enriched via the album simple endpoint).
    func allAlbums(
        uid: String, withDates: Bool = false,
        onProgress: ((Int, Int?) -> Void)? = nil
    ) async throws -> AnchorContentPage<AnchorAlbum> {
        let source = try await allPages(
            fetch: { page in try await self.albums(uid: uid, page: page, pageSize: 100) },
            id: { $0.album.id },
            allowFilteredItems: true,
            onProgress: onProgress)
        return withDates
            ? try await withAlbumDates(uid: uid, source: source, onProgress: onProgress)
            : source
    }

    /// Upstream `_withAlbumDates`, sequential (see header note).
    private func withAlbumDates(
        uid: String, source: AnchorContentPage<AnchorAlbum>,
        onProgress: ((Int, Int?) -> Void)?
    ) async throws -> AnchorContentPage<AnchorAlbum> {
        let id = try xmlyIdentifier(uid)
        var enriched: [AnchorAlbum] = []
        onProgress?(0, source.items.count)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        for (index, item) in source.items.enumerated() {
            let key = "\(id):\(item.album.id)"
            var date = item.createdAt ?? albumDates[key]
            if date == nil {
                let data = try await get("/revision/album/v1/simple",
                                         [("albumId", item.album.id)])
                let main = xmlyMap(data["albumPageMainInfo"])
                if xmlyText(data["albumId"]) != item.album.id
                    || xmlyText(main["anchorUid"]) != id {
                    throw anchorInvalid
                }
                let value = anchorText(main["createDate"])
                guard xmlyFullMatch(value, pattern: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$"),
                      let parsed = formatter.date(from: value),
                      formatter.string(from: parsed) == value else {
                    throw anchorInvalid
                }
                date = parsed
                albumDates[key] = parsed
            }
            enriched.append(AnchorAlbum(album: item.album,
                                        playCount: item.playCount,
                                        createdAt: date))
            onProgress?(index + 1, source.items.count)
        }
        return AnchorContentPage(
            items: enriched,
            page: source.page,
            hasMore: false,
            pageSize: source.pageSize,
            total: source.total,
            reportedTotal: source.reportedTotal)
    }

    /// Upstream `allTracks`: walk every track page.
    func allTracks(
        uid: String, onProgress: ((Int, Int?) -> Void)? = nil
    ) async throws -> AnchorContentPage<Track> {
        try await allPages(
            fetch: { page in try await self.tracks(uid: uid, page: page, pageSize: 100) },
            id: { $0.id },
            onProgress: onProgress)
    }

    /// Upstream `_all`: sequential full-catalogue walker with
    /// total-consistency and duplicate guards.
    private func allPages<Item>(
        fetch: (Int) async throws -> AnchorContentPage<Item>,
        id: (Item) -> String,
        allowFilteredItems: Bool = false,
        onProgress: ((Int, Int?) -> Void)?
    ) async throws -> AnchorContentPage<Item> {
        var items: [Item] = []
        var seen: Set<String> = []
        var expectedTotal: Int? = nil
        var reportedTotal: Int? = nil
        for page in 1...10000 {
            let result = try await fetch(page)
            if expectedTotal == nil { expectedTotal = result.total }
            if reportedTotal == nil { reportedTotal = result.reportedTotal }
            if result.total != expectedTotal
                || result.reportedTotal != reportedTotal {
                throw XmlyException(code: "catalogue_changed",
                                    message: "列表已更新，请重新排序")
            }
            for item in result.items {
                if !seen.insert(id(item)).inserted {
                    throw XmlyException(code: "repeated_page",
                                        message: "列表分页重复，请刷新后重试")
                }
                items.append(item)
            }
            onProgress?(items.count, expectedTotal)
            if !result.hasMore {
                // Public album pages can omit unavailable entries
                // after calculating their total and offsets; keep
                // those holes, other endpoints must be complete
                // (upstream comment).
                if let expectedTotal,
                   items.count > expectedTotal
                    || (!allowFilteredItems && items.count != expectedTotal) {
                    throw XmlyException(code: "incomplete_catalogue",
                                        message: "列表尚未加载完整，请重试")
                }
                return AnchorContentPage(
                    items: items,
                    page: page,
                    hasMore: false,
                    pageSize: result.pageSize,
                    total: items.count,
                    reportedTotal: reportedTotal)
            }
            if result.items.isEmpty
                && (!allowFilteredItems || expectedTotal == nil) {
                throw XmlyException(code: "repeated_page",
                                    message: "列表分页未前进，请刷新后重试")
            }
        }
        throw XmlyException(code: "invalid_page",
                            message: "无法继续翻页，请刷新后重试")
    }

    /// Upstream `following`: who `uid` follows (web list, page size 10).
    func following(uid: String,
                   page: Int = 1) async throws -> AnchorContentPage<AnchorProfile> {
        try await content(
            uid: uid, page: page,
            path: "/revision/user/following",
            key: "followingsPageInfo",
            requestedSize: 10,
            filters: [("keyWord", "")]
        ) { row in
            let number = xmlyPositive(row["uid"])
            let nickname = anchorText(row["anchorNickName"])
            guard let number, !nickname.isEmpty else { throw anchorInvalid }
            return AnchorProfile(
                uid: try xmlyIdentifier(String(number)),
                nickname: nickname,
                avatar: anchorImage(row["coverPath"]),
                intro: anchorText(row["description"]),
                verification: anchorText(row["ptitle"]),
                verified: (anchorCount(row["logoType"]) ?? 0) > 0,
                fans: anchorCount(row["followerCount"]),
                following: anchorCount(row["followingCount"]),
                albums: anchorCount(row["albumCount"]),
                tracks: anchorCount(row["trackCount"]))
        }
    }

    /// Upstream `_content`: the shared web/PC list reader with its
    /// paging validation (see the header of xmly_anchor.dart).
    private func content<Item>(
        uid: String, page: Int, path: String, key: String,
        requestedSize: Int = XmlyAnchor.pageSize,
        maximumTotal: Int? = nil,
        filters: [(String, String)] = [],
        pc: Bool = false,
        decode: ([String: JSONValue]) throws -> Item
    ) async throws -> AnchorContentPage<Item> {
        if page < 1 || page > 10000 || requestedSize < 1 || requestedSize > 100 {
            throw XmlyException(code: "invalid_page",
                                message: "无法继续翻页，请刷新后重试")
        }
        let identifier = try xmlyIdentifier(uid)
        let data = try await get(
            path,
            filters + [("uid", identifier),
                       ("page", String(page)),
                       ("pageSize", String(requestedSize))],
            pc: pc)
        if let uidValue = present(data["uid"]),
           xmlyText(uidValue) != identifier {
            throw anchorInvalid
        }
        let returnedPage = anchorCount(data["page"])
        if (pc || present(data["page"]) != nil) && returnedPage != page {
            throw XmlyException(code: "repeated_page",
                                message: "列表分页未前进，请刷新后重试")
        }
        guard case .array(let rows)? = present(data[key]), rows.count <= 100
        else { throw anchorInvalid }
        var total = anchorCount(data["filterTotalCount"])
            ?? anchorCount(data["totalCount"])
        let maximum = anchorCount(data["maxCount"])
        if let maximum, total == nil || maximum < total! {
            total = maximum
        }
        let size = anchorCount(data["pageSize"])
        let filteredAlbum = !pc && path == "/revision/user/pub"
        if (pc && (total == nil || size == nil))
            || (present(data["pageSize"]) != nil && size == nil)
            || (size != nil && size! > 100)
            || (size == 0 && (!rows.isEmpty
                              || ((total == nil || total! != 0) && !filteredAlbum)))
            || (size != nil && rows.count > size!)
            || (total != nil && rows.count > total!) {
            throw anchorInvalid
        }
        // PC endpoints report their actual fixed page stride; the
        // website album endpoint shrinks pageSize on partial/filtered
        // pages while its offsets keep the requested size (upstream).
        let effectiveSize = pc && size != nil && size! > 0 ? size! : requestedSize
        var items: [Item] = []
        for raw in rows {
            guard case .object(let row) = raw else { throw anchorInvalid }
            items.append(try decode(row))
        }
        let reportedTotal = total
        if let maximumTotal, let current = total, current > maximumTotal {
            total = maximumTotal
        }
        return AnchorContentPage(
            items: items,
            page: page,
            hasMore: total != nil
                ? page * effectiveSize < total!
                : items.count >= effectiveSize,
            pageSize: effectiveSize,
            total: total,
            reportedTotal: reportedTotal)
    }
}
