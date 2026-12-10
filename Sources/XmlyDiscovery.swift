import Foundation

/// Discovery service ported from upstream `lib/api/xmly_discovery.dart`,
/// `lib/api/xmly_browse.dart` and `lib/api/xmly_ranking.dart`
/// (juzinailao/XMGO @ 3a28338, AGPL-3.0-or-later), batch-5 scope:
///
/// - `XmlyDiscovery`: `categoryGroups` / `categoryChannels` /
///   `categoryInfo` / `categoryAlbums` — the PC metadata channel flow
///   that feeds the Discover tab (channel list -> channel info with its
///   filter dimensions -> paged album list). The category models'
///   `fromApi` factories and `CategoryChannelInfo`'s selection-graph
///   helpers (`reachableDimensions` / `pruneSelections` / `selectValue`)
///   are ported alongside, as upstream keeps them in the same file.
/// - `XmlyBrowse`: `categories` / `albums` — the web category album list.
/// - `XmlyRanking`: `hot` — the site-wide hot chart as a `HomeSection`.
///
/// `rankTabs` / `rankElements` (with the `RankTab` / `RankCategory` /
/// `RankBlock` models) were ported in batch 29; they feed the
/// Discover ranking browser upstream, and HomeExtraSections reuses
/// the already-ported `XmlyRanking.hot` for home ranking rows
/// instead (see that file for why). Still NOT ported: `hotWords`
/// (search hot words, not a home row). `locateTrack` also lives in
/// xmly_discovery.dart upstream;
/// per this batch's layout it is implemented in XmlyHistory.swift with
/// the `CatalogueLocationHint` model from Models.swift.
///
/// All three services are anonymous (`account: false`), exactly like
/// upstream; the PC/web origins' success code is 200, which
/// XmlyClient.request already enforces.

// MARK: - Discovery parsing helpers (upstream xmly_discovery.dart)

private let discInvalid = XmlyException(code: "invalid_discovery",
                                        message: "喜马拉雅返回的内容格式无效")

private func discObject(_ value: JSONValue?) throws -> [String: JSONValue] {
    guard let map = value?.objectValue else { throw discInvalid }
    return map
}

private func discRows(_ value: JSONValue?, maximum: Int = 1000) throws -> [[String: JSONValue]] {
    guard case .array(let rows)? = value, rows.count <= maximum else { throw discInvalid }
    return try rows.map { row in
        guard case .object(let map) = row else { throw discInvalid }
        return map
    }
}

/// Upstream `_text`: strings only.
private func discText(_ value: JSONValue?) -> String {
    value?.stringValue ?? ""
}

/// Upstream discovery `_integer`: a `^-?[0-9]+$` string or an integral
/// num (either sign); else nil.
private func discInteger(_ value: JSONValue?) -> Int? {
    guard let value else { return nil }
    switch value {
    case .string(let text):
        guard xmlyFullMatch(text, pattern: #"^-?[0-9]+$"#) else { return nil }
        return Int(text)
    case .number:
        guard value.isIntLike else { return nil }
        return value.intValue
    default:
        return nil
    }
}

/// Upstream `_count`: `_integer` restricted to >= 0.
private func discCount(_ value: JSONValue?) -> Int? {
    guard let number = discInteger(value), number >= 0 else { return nil }
    return number
}

/// Upstream `_positive`: `_integer` restricted to > 0, else _invalid.
private func discPositive(_ value: JSONValue?) throws -> Int {
    guard let number = discInteger(value), number > 0 else { throw discInvalid }
    return number
}

/// Upstream `_score`: a num or a string that parses to a finite
/// double; else nil.
private func discScore(_ value: JSONValue?) -> Double? {
    guard let value else { return nil }
    switch value {
    case .number(let number):
        return number.isFinite ? number : nil
    case .string(let text):
        guard let number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              number.isFinite else { return nil }
        return number
    default:
        return nil
    }
}

/// Upstream `_positioned`: rows sorted by their `position` count,
/// falling back to the original index; ties keep the original
/// order. Throws exactly like `_rows` on a non-list.
private func discPositioned(_ value: JSONValue?) throws -> [[String: JSONValue]] {
    let rows = try discRows(value)
    return rows.enumerated().sorted { a, b in
        let pa = discCount(a.element["position"]) ?? a.offset
        let pb = discCount(b.element["position"]) ?? b.offset
        if pa != pb { return pa < pb }
        return a.offset < b.offset
    }.map(\.element)
}

/// Upstream `_id`: an int or string holding a bare positive ID.
private func discId(_ value: JSONValue?) throws -> String {
    let text: String
    switch value {
    case .number where value?.isIntLike == true:
        text = String(value?.intValue ?? 0)
    case .string(let string):
        text = string
    default:
        text = ""
    }
    guard xmlyFullMatch(text, pattern: #"^[1-9][0-9]{0,18}$"#) else { throw discInvalid }
    return text
}

/// Upstream `_coverPath`: relative CDN paths are absolutised against
/// imagev2.xmcdn.com; anything with control/space characters is dropped.
private func discCoverPath(_ value: JSONValue?) -> String? {
    guard case .string(let text)? = value, text.count <= 16384,
          text.range(of: "[\\x00-\\x20]", options: .regularExpression) == nil
    else { return nil }
    if text.hasPrefix("//") { return "https:" + text }
    if text.hasPrefix("storages/")
        || text.range(of: #"^group[0-9]+/"#, options: .regularExpression) != nil {
        return "https://imagev2.xmcdn.com/" + text
    }
    return text
}

/// Upstream `_avatar`: `_coverPath` + http(s)/host/userinfo validation,
/// with http on xmcdn upgraded to https.
private func discAvatar(_ value: JSONValue?) -> URL? {
    guard let normalized = discCoverPath(value),
          let url = URL(string: normalized),
          let scheme = url.scheme, scheme == "http" || scheme == "https",
          let host = url.host, !host.isEmpty, url.user == nil
    else { return nil }
    if scheme == "http" && (host == "xmcdn.com" || host.hasSuffix(".xmcdn.com")),
       var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
        components.scheme = "https"
        return components.url ?? url
    }
    return url
}

private func discPageInput(_ page: Int) throws {
    if page < 1 || page > 10000 {
        throw XmlyException(code: "invalid_page", message: "页码范围为 1..10000",
                            definitive: true)
    }
}

/// Upstream `_positiveInput` (delegates to xmlyIdentifier).
private func discPositiveInput(_ value: Int) throws {
    _ = try xmlyIdentifier(String(value))
}

/// Upstream `_page`: validates the echoed page/size/total and row counts.
private func discPage<Item>(_ data: [String: JSONValue], listKey: String,
                            pageKey: String = "page", totalKey: String = "totalCount",
                            expectedPage: Int,
                            parse: ([String: JSONValue]) throws -> Item) throws -> DiscoveryPageResult<Item> {
    let page = try discPositive(data[pageKey])
    let size = discCount(data["pageSize"])
    let total = discCount(data[totalKey])
    guard let total, let size, !(size == 0 && total != 0), page == expectedPage
    else { throw discInvalid }
    let rows = try discRows(data[listKey])
    if rows.count > size || rows.count > total { throw discInvalid }
    return DiscoveryPageResult(
        items: try rows.map(parse),
        page: page,
        // Empty PC album pages report zero; paging controls need a
        // positive divisor.
        pageSize: size == 0 ? 1 : size,
        total: total)
}

// MARK: - Category model factories (upstream xmly_discovery.dart)

extension CategoryChannel {
    /// Upstream `CategoryChannel.fromApi`.
    static func fromApi(_ data: [String: JSONValue]) throws -> CategoryChannel {
        CategoryChannel(
            channelId: try discPositive(data["channelId"]),
            title: discText(data["channelName"]),
            relationMetadataValueId: try discPositive(data["relationMetadataValueId"]),
            coverUrl: discAvatar(data["coverPath"]))
    }
}

extension CategoryGroup {
    /// Upstream `CategoryGroup.fromApi`.
    static func fromApi(_ data: [String: JSONValue]) throws -> CategoryGroup {
        CategoryGroup(
            id: try discPositive(data["id"]),
            title: discText(data["name"]),
            channels: try discRows(data["channels"]).map(CategoryChannel.fromApi))
    }
}

private func discMetadataTitle(_ data: [String: JSONValue]) -> String {
    let display = discText(data["displayName"])
    return display.isEmpty ? discText(data["name"]) : display
}

/// Upstream `_dimension` (recursive, depth-capped at 32).
private func discDimension(_ data: [String: JSONValue], depth: Int) throws -> CategoryDimension {
    let id = discInteger(data["id"])
    guard depth <= 32, let id, id == -1 || id > 0 else { throw discInvalid }
    var values: [CategoryValue] = []
    var seen = Set<Int>()
    for row in try discRows(data["metadataValues"]) {
        let valueId = try discPositive(row["id"])
        guard seen.insert(valueId).inserted else { throw discInvalid }
        var dimensions: [CategoryDimension] = []
        if row["metadataValues"] != nil {
            var dimensionIds = Set<Int>()
            for child in try discRows(row["metadataValues"]) {
                let dimension = try discDimension(child, depth: depth + 1)
                guard dimensionIds.insert(dimension.id).inserted else { throw discInvalid }
                dimensions.append(dimension)
            }
        }
        values.append(CategoryValue(id: valueId,
                                    title: discMetadataTitle(row),
                                    dimensions: dimensions))
    }
    return CategoryDimension(id: id, title: discMetadataTitle(data), values: values)
}

extension CategoryDimension {
    /// Upstream `CategoryDimension.fromApi`.
    static func fromApi(_ data: [String: JSONValue]) throws -> CategoryDimension {
        try discDimension(data, depth: 0)
    }
}

extension CategoryChannelInfo {
    /// Upstream `CategoryChannelInfo.fromApi`.
    static func fromApi(_ data: [String: JSONValue]) throws -> CategoryChannelInfo {
        CategoryChannelInfo(
            channel: try CategoryChannel.fromApi(discObject(data["topInfo"])),
            dimensions: try discRows(data["metadata"]).map(CategoryDimension.fromApi))
    }

    /// Upstream `reachableDimensions`: dimensions visible under the
    /// current selections, depth-first.
    func reachableDimensions(_ selections: [Int: Int]) -> [CategoryDimension] {
        var result: [CategoryDimension] = []
        func visit(_ nodes: [CategoryDimension]) {
            for dimension in nodes {
                result.append(dimension)
                for value in dimension.values where selections[dimension.id] == value.id {
                    visit(value.dimensions)
                }
            }
        }
        visit(dimensions)
        return result
    }

    /// Upstream `pruneSelections`.
    func pruneSelections(_ selections: [Int: Int]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        for dimension in reachableDimensions(selections) {
            guard let selected = selections[dimension.id] else { continue }
            if dimension.values.contains(where: { $0.id == selected }) {
                result[dimension.id] = selected
            }
        }
        return result
    }

    /// Upstream `selectValue`: set/clear one dimension's selection,
    /// clearing descendants of the previously selected value.
    func selectValue(_ selections: [Int: Int], dimensionId: Int,
                     valueId: Int?) throws -> [Int: Int] {
        var target: CategoryDimension? = nil
        for dimension in reachableDimensions(selections) where dimension.id == dimensionId {
            target = dimension
        }
        guard let target else { throw discInvalid }
        if let valueId, !target.values.contains(where: { $0.id == valueId }) {
            throw discInvalid
        }
        if selections[dimensionId] == valueId { return pruneSelections(selections) }
        var result = selections
        func clearDescendants(_ nodes: [CategoryDimension]) {
            for dimension in nodes {
                result.removeValue(forKey: dimension.id)
                for value in dimension.values { clearDescendants(value.dimensions) }
            }
        }
        for value in target.values where value.id == selections[dimensionId] {
            clearDescendants(value.dimensions)
        }
        if let valueId {
            result[dimensionId] = valueId
        } else {
            result.removeValue(forKey: dimensionId)
        }
        return pruneSelections(result)
    }
}

// MARK: - Rank model factories (upstream xmly_discovery.dart)

extension RankTab {
    /// Upstream `RankTab.fromApi`.
    static func fromApi(_ data: [String: JSONValue]) throws -> RankTab {
        RankTab(id: try discPositive(data["id"]),
                rankingId: try discPositive(data["rankingId"]),
                title: discText(data["name"]))
    }
}

extension RankCategory {
    /// Upstream `RankCategory.fromApi`.
    static func fromApi(_ data: [String: JSONValue]) throws -> RankCategory {
        RankCategory(id: try discPositive(data["id"]),
                     title: discText(data["name"]),
                     tabs: try discPositioned(data["tabWraps"]).map(RankTab.fromApi))
    }
}

extension RankBlock {
    /// Upstream `RankBlock.fromApi`. Only content types 2 (albums)
    /// and 3 (anchors) carry rows; any other type yields an empty
    /// block, exactly like upstream.
    static func fromApi(_ data: [String: JSONValue]) throws -> RankBlock {
        guard let type = discCount(data["contentType"]) else { throw discInvalid }
        var positions: [String: Int] = [:]
        var albums: [Album] = []
        var anchors: [AnchorProfile] = []
        var stats: [String: HomeAlbumStats] = [:]
        if type == 2 || type == 3 {
            guard case .array(let ids)? = data["ids"], ids.count <= 1000
            else { throw discInvalid }
            for (index, idValue) in ids.enumerated() {
                let id = try discId(idValue)
                if positions[id] != nil { throw discInvalid }
                positions[id] = index + 1
            }
            var seen = Set<String>()
            for row in try discRows(data[type == 2 ? "albums" : "anchors"]) {
                let id = try discId(row["id"])
                guard positions[id] != nil, seen.insert(id).inserted
                else { throw discInvalid }
                if type == 2 {
                    albums.append(try Album(fromApi: [
                        "id": .string(id),
                        "title": .string(discText(row["albumTitle"])),
                        "cover_url": discCoverPath(row["cover"]).map(JSONValue.string) ?? .null,
                        "nickname": .string(discText(row["anchorName"])),
                        "tracks": .number(Double(discCount(row["trackCount"]) ?? 0)),
                        "intro": .string(discText(row["description"])),
                    ]))
                    stats[id] = HomeAlbumStats(
                        score: discScore(row["albumScore"]),
                        playCount: discCount(row["playCount"]))
                } else {
                    anchors.append(AnchorProfile(
                        uid: id,
                        nickname: discText(row["anchorName"]),
                        avatar: discAvatar(row["cover"]),
                        intro: discText(row["personalDescription"]),
                        fans: discCount(row["fansCount"]),
                        albums: discCount(row["albumCount"]),
                        tracks: discCount(row["trackCount"])))
                }
            }
        }
        return RankBlock(
            rankingId: try discPositive(data["rankId"]),
            title: discText(data["title"]),
            contentType: type,
            albums: albums,
            anchors: anchors,
            stats: stats,
            positions: positions)
    }
}

/// Upstream `_categoryAlbum`.
private func discCategoryAlbum(_ row: [String: JSONValue]) throws -> Album {
    try Album(fromApi: [
        "albumId": .string(try discId(row["albumId"])),
        "title": .string(discText(row["albumTitle"])),
        "nickname": .string(discText(row["albumUserNickName"])),
        "tracks": .number(Double(discCount(row["albumTrackCount"]) ?? 0)),
        "cover_url": discCoverPath(row["albumCoverPath"]).map(JSONValue.string) ?? .null,
        "intro": .string(discText(row["intro"])),
    ])
}

// MARK: - XmlyDiscovery

final class XmlyDiscovery {
    let client: XmlyClient

    init(client: XmlyClient) {
        self.client = client
    }

    /// Upstream `categoryGroups`.
    func categoryGroups() async throws -> [CategoryGroup] {
        let response = try await client.request(
            method: "GET", origin: XmlyClient.pcOrigin,
            path: "/simple-revision-for-pc/metadata/v2/group/all",
            query: [("includeChannels", "true")],
            account: false, signed: false)
        return try discRows(discObject(response["data"])["groups"]).map(CategoryGroup.fromApi)
    }

    /// Upstream `categoryChannels`.
    func categoryChannels(groupId: Int, page: Int = 1) async throws -> DiscoveryPageResult<CategoryChannel> {
        try discPositiveInput(groupId)
        try discPageInput(page)
        let response = try await client.request(
            method: "GET", origin: XmlyClient.pcOrigin,
            path: "/simple-revision-for-pc/metadata/v2/group/channels",
            query: [("groupId", String(groupId)), ("pageId", String(page))],
            account: false, signed: false)
        return try discPage(discObject(response["data"]), listKey: "channels",
                            pageKey: "pageId", expectedPage: page,
                            parse: CategoryChannel.fromApi)
    }

    /// Upstream `categoryInfo`.
    func categoryInfo(channelRelationMetadataId: Int) async throws -> CategoryChannelInfo {
        try discPositiveInput(channelRelationMetadataId)
        let response = try await client.request(
            method: "GET", origin: XmlyClient.pcOrigin,
            path: "/simple-revision-for-pc/metadata/v2/channel/info",
            query: [("channelRelationMetadataId", String(channelRelationMetadataId))],
            account: false, signed: false)
        let info = try CategoryChannelInfo.fromApi(discObject(response["data"]))
        if info.channel.relationMetadataValueId != channelRelationMetadataId {
            throw discInvalid
        }
        return info
    }

    /// Upstream `categoryAlbums`. `metadata` maps dimension IDs (-1 is
    /// allowed as a key, upstream exempts it from the positive check) to
    /// selected value IDs and is sent as a JSON object string.
    func categoryAlbums(groupId: Int, metadataValueId: Int? = nil, page: Int = 1,
                        sort: Int = 1, metadata: [Int: Int] = [:]) async throws -> DiscoveryPageResult<Album> {
        try discPositiveInput(groupId)
        try discPageInput(page)
        if let metadataValueId { try discPositiveInput(metadataValueId) }
        if sort < 1 || sort > 3 {
            throw XmlyException(code: "invalid_sort", message: "排序方式无效", definitive: true)
        }
        for (key, value) in metadata {
            if key != -1 { try discPositiveInput(key) }
            try discPositiveInput(value)
        }
        var query: [(String, String)] = [
            ("groupId", String(groupId)),
            ("pageNum", String(page)),
            ("pageSize", "60"),
            ("sort", String(sort)),
        ]
        if let metadataValueId { query.append(("metadataValueId", String(metadataValueId))) }
        if !metadata.isEmpty {
            // Dart jsonEncode over the insertion-ordered map; key order is
            // not semantic for the server, so emit keys sorted for
            // determinism.
            let body = metadata.keys.sorted().map { "\"\($0)\":\(metadata[$0]!)" }
                .joined(separator: ",")
            query.append(("metadata", "{\(body)}"))
        }
        let response = try await client.request(
            method: "GET", origin: XmlyClient.pcOrigin,
            path: "/simple-revision-for-pc/metadata/v2/channel/albums",
            query: query, account: false, signed: false)
        return try discPage(discObject(response["data"]), listKey: "albums",
                            pageKey: "pageNum", totalKey: "total",
                            expectedPage: page, parse: discCategoryAlbum)
    }

    /// Upstream `rankTabs`: the ranking directory (categories with
    /// their tabs), PC origin, anonymous.
    func rankTabs() async throws -> [RankCategory] {
        let response = try await client.request(
            method: "GET", origin: XmlyClient.pcOrigin,
            path: "/simple-revision-for-pc/rank/v4/rankTabs",
            query: [("sceneId", "1")], account: false, signed: false)
        return try discPositioned(xmlyMap(response["data"])["tabLists"])
            .map(RankCategory.fromApi)
    }

    /// Upstream `rankElements`: the blocks of one ranking.
    func rankElements(rankingId: Int) async throws -> [RankBlock] {
        try discPositiveInput(rankingId)
        let response = try await client.request(
            method: "GET", origin: XmlyClient.pcOrigin,
            path: "/simple-revision-for-pc/rank/v4/element",
            query: [("rankingId", String(rankingId))], account: false, signed: false)
        return try discRows(xmlyMap(response["data"])["rankList"]).map(RankBlock.fromApi)
    }
}

// MARK: - Browse helpers (upstream xmly_browse.dart / xmly_ranking.dart)

private let browseInvalid = XmlyException(code: "invalid_browse",
                                          message: "专辑列表暂时不可用，请重试")
private let rankInvalid = XmlyException(code: "invalid_ranking",
                                        message: "榜单暂时不可用，请重试")

private func browseRows(_ value: JSONValue?, invalid: XmlyException) throws -> [[String: JSONValue]] {
    guard case .array(let rows)? = value, rows.count <= 500 else { throw invalid }
    return try rows.map { row in
        guard case .object(let map) = row else { throw invalid }
        return map
    }
}

/// Upstream browse/ranking `_integer`: an int >= 0 or a string that
/// parses to one; else nil. (Dart `int.tryParse` trims whitespace.)
private func browseInteger(_ value: JSONValue?) -> Int? {
    guard let value else { return nil }
    switch value {
    case .number:
        guard value.isIntLike, let number = value.intValue, number >= 0
        else { return nil }
        return number
    case .string(let text):
        guard let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              number >= 0 else { return nil }
        return number
    default:
        return nil
    }
}

/// Upstream browse/ranking `_text`: strings only.
private func browseText(_ value: JSONValue?) -> String {
    value?.stringValue ?? ""
}

/// Upstream browse/ranking `_cover`: like discovery's `_coverPath` but
/// empty/non-string values yield nil and there is no length/control cap.
private func browseCover(_ value: JSONValue?) -> String? {
    guard case .string(let text)? = value, !text.isEmpty else { return nil }
    if text.hasPrefix("//") { return "https:" + text }
    if text.hasPrefix("storages/")
        || text.range(of: #"^group[0-9]+/"#, options: .regularExpression) != nil {
        return "https://imagev2.xmcdn.com/" + text
    }
    return text
}

// MARK: - XmlyBrowse

final class XmlyBrowse {
    let client: XmlyClient

    static let pageSize = 20

    init(client: XmlyClient) {
        self.client = client
    }

    /// Upstream `categories`: top-level, visible category list.
    func categories() async throws -> [BrowseCategory] {
        let response = try await client.request(
            method: "GET", origin: XmlyClient.searchOrigin,
            path: "/revision/category/v2/allCategory",
            account: false)
        let rows = try browseRows(xmlyMap(response["data"])["categories"],
                                   invalid: browseInvalid)
        var result: [BrowseCategory] = []
        var seen = Set<Int>()
        for row in rows {
            if row["isDisplay"] == .bool(false) { continue }
            if (browseInteger(row["parentId"]) ?? 0) != 0 { continue }
            let id = browseInteger(row["id"])
            let title = browseText(row["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id, id > 0, !title.isEmpty, seen.insert(id).inserted
            else { continue }
            result.append(BrowseCategory(id: id, title: title))
        }
        if result.isEmpty { throw browseInvalid }
        return result
    }

    /// Upstream `albums`.
    func albums(categoryId: Int = 0, sort: Int = 1, page: Int = 1) async throws -> BrowseAlbumPage {
        if categoryId < 0 || categoryId > 2_147_483_647
            || page < 1 || page > 10000 || ![1, 2, 3].contains(sort) {
            throw XmlyException(code: "invalid_page", message: "分类或页码无效")
        }
        var query: [(String, String)] = []
        if categoryId > 0 { query.append(("categoryId", String(categoryId))) }
        query.append(contentsOf: [("pageNum", String(page)),
                                  ("pageSize", String(Self.pageSize)),
                                  ("sort", String(sort))])
        let response = try await client.request(
            method: "GET", origin: XmlyClient.searchOrigin,
            path: "/revision/category/v2/albums",
            query: query, account: false)
        let data = xmlyMap(response["data"])
        let rows = try browseRows(data["albums"], invalid: browseInvalid)
        let total = browseInteger(data["total"])
        let size = browseInteger(data["pageSize"])
        guard browseInteger(data["pageNum"]) == page,
              let size, let total,
              !(size == 0 && total != 0),
              rows.count <= size, rows.count <= total
        else { throw browseInvalid }
        var albums: [Album] = []
        var stats: [String: HomeAlbumStats] = [:]
        var seen = Set<String>()
        for row in rows {
            if row["isDeleted"] == .bool(true) { continue }
            let id = try xmlyIdentifier(xmlyText(row["albumId"]))
            if !seen.insert(id).inserted { continue }
            albums.append(try Album(fromApi: [
                "albumId": .string(id),
                "title": .string(browseText(row["albumTitle"])),
                "nickname": .string(browseText(row["albumUserNickName"])),
                "intro": .string(browseText(row["intro"])),
                "tracks": .number(Double(browseInteger(row["albumTrackCount"]) ?? 0)),
                "coverLarge": browseCover(row["albumCoverPath"]).map(JSONValue.string) ?? .null,
                "isPaid": row["isPaid"] ?? .null,
            ]))
            stats[id] = HomeAlbumStats(
                playCount: browseInteger(row["albumPlayCount"]),
                finished: row["isFinished"] == .number(2))
        }
        let hasMore = total > 0 && page * size < total
        if rows.isEmpty && hasMore { throw browseInvalid }
        return BrowseAlbumPage(
            section: HomeSection(title: "专辑", albums: albums, stats: stats),
            page: page, total: total, hasMore: hasMore)
    }
}

// MARK: - XmlyRanking

final class XmlyRanking {
    let client: XmlyClient

    init(client: XmlyClient) {
        self.client = client
    }

    /// Upstream `hot`: the website returns one complete, bounded chart,
    /// not a pageable feed — a short response is an error, never a
    /// truncated chart presented as complete.
    func hot(categoryId: Int = 0) async throws -> HomeSection {
        if categoryId < 0 || categoryId > 2_147_483_647 { throw rankInvalid }
        let clusters = try await client.request(
            method: "GET", origin: XmlyClient.searchOrigin,
            path: "/revision/rank/v3/cluster",
            account: false)
        let groups = try browseRows(xmlyMap(clusters["data"])["clusterType"],
                                    invalid: rankInvalid)
        guard let group = groups.first(where: {
            $0["rankClusterTypeCode"]?.stringValue == "hot"
                && browseInteger($0["rankType"]) == 2
        }) else { throw rankInvalid }
        let typeId = browseInteger(group["rankClusterTypeId"])
        let categories = try browseRows(group["rankClusterCategories"],
                                        invalid: rankInvalid)
        let selected = categories.first(where: { browseInteger($0["categoryId"]) == categoryId })
            ?? categories.first(where: { browseInteger($0["categoryId"]) == 0 })
        guard let selected, let typeId, typeId > 0 else { throw rankInvalid }
        let clusterId = browseInteger(selected["rankClusterId"])
        let rankId = browseInteger(selected["rankId"])
        guard let clusterId, clusterId > 0, let rankId, rankId > 0
        else { throw rankInvalid }
        let response = try await client.request(
            method: "GET", origin: XmlyClient.searchOrigin,
            path: "/revision/rank/v3/element",
            query: [("typeId", String(typeId)), ("clusterId", String(clusterId))],
            account: false)
        let data = xmlyMap(response["data"])
        guard browseInteger(data["typeId"]) == typeId,
              browseInteger(data["clusterId"]) == clusterId
        else { throw rankInvalid }
        guard let rank = try browseRows(data["rankList"], invalid: rankInvalid)
            .first(where: { browseInteger($0["rankId"]) == rankId })
        else { throw rankInvalid }
        let title = browseText(rank["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = try browseRows(rank["albums"], invalid: rankInvalid)
        let count = browseInteger(rank["count"])
        if title.isEmpty || count != rows.count { throw rankInvalid }
        var albums: [Album] = []
        var stats: [String: HomeAlbumStats] = [:]
        var seen = Set<String>()
        for row in rows {
            let id = try xmlyIdentifier(xmlyText(row["id"]))
            if !seen.insert(id).inserted { throw rankInvalid }
            albums.append(try Album(fromApi: [
                "albumId": .string(id),
                "title": .string(browseText(row["albumTitle"])),
                "nickname": .string(browseText(row["anchorName"])),
                "intro": .string(browseText(row["description"])),
                "tracks": .number(Double(browseInteger(row["trackCount"]) ?? 0)),
                "coverLarge": browseCover(row["cover"]).map(JSONValue.string) ?? .null,
                "isPaid": row["isPaid"] ?? .null,
            ]))
            stats[id] = HomeAlbumStats(playCount: browseInteger(row["playCount"]))
        }
        return HomeSection(
            title: browseInteger(selected["categoryId"]) == 0 && title == "热播榜"
                ? "全站热播榜" : title,
            albums: albums, isRanking: true, stats: stats)
    }
}
