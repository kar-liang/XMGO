import Foundation

/// Comments service ported from upstream `lib/api/xmly_comments.dart`
/// (juzinailao/XMGO @ 3a28338, AGPL-3.0-or-later), phase 2 batch 1:
///
/// Ported: track comment list + reply list (`load`, both shapes with
/// upstream's full row/pagination validation), `create` (top-level
/// comments only — upstream's create has no parent/reply parameter, so
/// replies are read-only here exactly as upstream), comment like/unlike
/// (`setLiked`), own-comment `delete`, and the album-review reads
/// (`loadAlbumReviews` / `loadAlbumReviewReplies`, including the score
/// summary, recommendation ratios, user-tag badges and the topped
/// comment on page 1).
///
/// Simplifications vs upstream:
/// - Upstream's elaborate failure diagnostics (the `comments` field dump
///   attached to XmlyException for its log system) are dropped, like the
///   other batches' log plumbing; the thrown codes/messages are the same.
/// - Comment emoji: upstream renders `[呵呵]`-style bracketed tokens as
///   CDN gif images (xmly_comment_emojis.dart + comment_text.dart) and
///   falls back to the bracketed text itself when an image fails. This
///   port renders the plain text form only, so the name->file map is not
///   ported; tokens stay readable text.

// MARK: - File-private parsing helpers (upstream's statics)

private let commentsInvalid = XmlyException(code: "invalid_comments",
                                            message: "评论列表格式无效，请重试")

/// JSON null and a missing key are the same thing in Dart maps.
private func present(_ value: JSONValue?) -> JSONValue? {
    guard let value, !value.isNull else { return nil }
    return value
}

/// Upstream `_count`: the value must be an int >= 0. (JSONValue cannot
/// distinguish 3 from 3.0; `isIntLike` is the standing approximation.)
private func commentCount(_ value: JSONValue?) throws -> Int {
    guard let value = present(value), value.isIntLike,
          let number = value.intValue, number >= 0 else {
        throw commentsInvalid
    }
    return number
}

/// Upstream `_text`: strings only, everything else -> "".
private func commentText(_ value: JSONValue?) -> String {
    present(value)?.stringValue ?? ""
}

/// Upstream `_avatar`: only xmcdn.com hosts, no port/fragment/userInfo,
/// scheme forced to https; anything else -> nil.
private func commentAvatar(_ value: JSONValue?) -> URL? {
    guard case .string(let text)? = present(value), text.count <= 16384,
          var components = URLComponents(string: text),
          let scheme = components.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          components.user == nil, components.password == nil,
          components.fragment == nil, components.port == nil,
          let host = components.host,
          host == "xmcdn.com" || host.hasSuffix(".xmcdn.com")
    else { return nil }
    components.scheme = "https"
    return components.url
}

/// Upstream `_createdAt`: epoch-ms ints format as "yyyy-MM-dd HH:mm"
/// local time; anything else falls back to `_text`.
private func commentCreatedAt(_ value: JSONValue?) throws -> String {
    guard let value = present(value) else { return "" }
    guard value.isIntLike, let stamp = value.intValue else {
        return commentText(value)
    }
    if stamp < 0 || stamp > 8_640_000_000_000_000 { throw commentsInvalid }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.string(from: Date(timeIntervalSince1970: Double(stamp) / 1000))
}

/// Upstream `_reviewUid`: null / 0 / "0" -> "", else a validated ID.
private func reviewUid(_ value: JSONValue?) throws -> String {
    guard let value = present(value) else { return "" }
    if value == .number(0) || value == .string("0") { return "" }
    return try xmlyIdentifier(xmlyText(value))
}

/// Upstream `_ratio`: nil stays nil; a finite num within 0...1 passes.
private func reviewRatio(_ value: JSONValue?) throws -> Double? {
    guard let value = present(value) else { return nil }
    guard case .number(let number) = value, number.isFinite,
          number >= 0, number <= 1 else { throw commentsInvalid }
    return number
}

/// Upstream `_reviewBadges`: malformed badge rows are skipped, not fatal.
private func reviewBadges(_ value: JSONValue?) -> [AlbumReviewBadge] {
    guard case .array(let rows)? = present(value) else { return [] }
    var badges: [AlbumReviewBadge] = []
    for raw in rows {
        guard case .object(let row) = raw,
              let icon = commentAvatar(row["icon"]),
              case .number(let width)? = present(row["width"]),
              case .number(let height)? = present(row["height"]),
              width.isFinite, height.isFinite, width > 0, height > 0
        else { continue }
        let extra = xmlyMap(row["extra"])
        let level = present(extra["level"])?.intValue
        let business = commentText(row["businessName"])
        let label: String
        if business == "grade", let level, present(extra["level"])?.isIntLike == true,
           level > 0 {
            label = "等级 \(level)"
        } else if business == "vip" {
            label = "会员标识"
        } else {
            label = "用户标识"
        }
        badges.append(AlbumReviewBadge(
            icon: icon,
            darkIcon: commentAvatar(row["darkIcon"]),
            label: label,
            aspectRatio: min(5.0, max(0.5, width / height))))
    }
    return badges
}

/// Upstream `_reviewPagination`: validates the shared review paging
/// block and returns (pageSize, maxPageId, totalCount, list).
private func reviewPagination(
    _ data: [String: JSONValue], page: Int, requestedSize: Int
) throws -> (pageSize: Int, maxPageId: Int, total: Int, list: [JSONValue]) {
    let pageId = try commentCount(data["pageId"])
    let size = try commentCount(data["pageSize"])
    let pages = try commentCount(data["maxPageId"])
    let total = try commentCount(data["totalCount"])
    let list = present(data["list"])?.arrayValue
    // A page past the current maxPageId comes back with the requested
    // pageId and an empty list; preserve those bounds (upstream comment).
    guard pageId == page, size >= 1, size <= requestedSize,
          let list, list.count <= size,
          !(pages > 0 && page > pages && !list.isEmpty)
    else { throw commentsInvalid }
    return (size, pages, total, list)
}

/// Upstream `AlbumReview.fromApi`.
private func parseAlbumReview(_ row: [String: JSONValue]) throws -> AlbumReview {
    guard present(row["content"])?.stringValue != nil,
          present(row["createdAt"])?.isIntLike == true else {
        throw commentsInvalid
    }
    let id = try xmlyIdentifier(xmlyText(row["commentId"]))
    var preview: AlbumReviewReply? = nil
    if let repliesValue = present(row["replies"]) {
        guard case .array(let replies) = repliesValue else { throw commentsInvalid }
        if let first = replies.first {
            guard case .object(let reply) = first else { throw commentsInvalid }
            // The reply-list endpoint's RootComment embeds only a
            // reference, not a renderable preview (upstream comment).
            if reply.count == 2, reply.keys.contains("replyId"),
               case .some(.bool) = present(reply["unFollowAnchor"]) {
                _ = try xmlyIdentifier(xmlyText(reply["replyId"]))
            } else {
                preview = try parseAlbumReviewReply(reply, commentId: id)
            }
        }
    }
    return AlbumReview(
        id: id,
        uid: try reviewUid(row["uid"]),
        author: commentText(row["nickname"]),
        content: row["content"]?.stringValue ?? "",
        createdAt: try commentCreatedAt(row["createdAt"]),
        replyCount: try commentCount(present(row["replyCount"]) ?? .number(0)),
        avatarUrl: commentAvatar(row["smallHeader"]),
        likes: present(row["likes"]) == nil ? nil : try commentCount(row["likes"]),
        region: commentText(row["region"]),
        highQuality: row["isHighQuality"] == .bool(true),
        badges: reviewBadges(row["userTags"]),
        previewReply: preview)
}

/// Upstream `AlbumReviewReply.fromApi`.
private func parseAlbumReviewReply(
    _ row: [String: JSONValue], commentId: String
) throws -> AlbumReviewReply {
    let rootId = try xmlyIdentifier(commentId)
    guard try xmlyIdentifier(xmlyText(row["commentId"])) == rootId,
          present(row["content"])?.stringValue != nil,
          present(row["createdAt"])?.isIntLike == true else {
        throw commentsInvalid
    }
    return AlbumReviewReply(
        id: try xmlyIdentifier(xmlyText(row["replyId"])),
        commentId: rootId,
        uid: try reviewUid(row["uid"]),
        author: commentText(row["nickname"]),
        content: row["content"]?.stringValue ?? "",
        createdAt: try commentCreatedAt(row["createdAt"]),
        avatarUrl: commentAvatar(row["smallHeader"]),
        parentReplyId: try reviewUid(row["parentReplyId"]),
        parentReplyNickName: commentText(row["parentReplyNickName"]),
        likes: present(row["likes"]) == nil ? nil : try commentCount(row["likes"]),
        region: commentText(row["region"]),
        badges: reviewBadges(row["userTags"]))
}

/// Upstream `AlbumReviewPage.fromApi`.
private func parseAlbumReviewPage(
    _ data: [String: JSONValue], page: Int
) throws -> AlbumReviewPage {
    let pagination = xmlyMap(data["comments"])
    let pg = try reviewPagination(pagination, page: page, requestedSize: 20)
    var comments: [AlbumReview] = []
    var ids: Set<String> = []
    func append(_ raw: JSONValue) throws {
        guard case .object(let row) = raw else { throw commentsInvalid }
        let review = try parseAlbumReview(row)
        if ids.insert(review.id).inserted { comments.append(review) }
    }
    if page == 1, let topped = present(data["ToppedComment"]) {
        try append(topped)
    }
    for raw in pg.list { try append(raw) }
    var albumScore: Double? = nil
    if let score = present(data["albumScore"]) {
        guard case .number(let number) = score, number.isFinite, number >= 0
        else { throw commentsInvalid }
        albumScore = number
    }
    var summary: [String: JSONValue] = [:]
    if let rawSummary = present(data["recScoreSummary"]) {
        guard case .object(let map) = rawSummary else { throw commentsInvalid }
        summary = map
    }
    var diagram: [String: JSONValue] = [:]
    if let rawDiagram = present(summary["diagram"]) {
        guard case .object(let map) = rawDiagram else { throw commentsInvalid }
        diagram = map
    }
    return AlbumReviewPage(
        comments: comments,
        page: page,
        pageSize: pg.pageSize,
        maxPageId: pg.maxPageId,
        total: pg.total,
        albumScore: albumScore,
        allCommentsCount: present(data["allCommentsCount"]) == nil
            ? nil : try commentCount(data["allCommentsCount"]),
        albumValidScoreNum: present(data["albumValidScoreNum"]) == nil
            ? nil : try commentCount(data["albumValidScoreNum"]),
        recommendationScore: try reviewRatio(summary["score"]),
        recommendationLabel: commentText(summary["label"]),
        recommendationCount: present(summary["totalNum"]) == nil
            ? nil : try commentCount(summary["totalNum"]),
        recommendedRatio: try reviewRatio(diagram["1"]),
        neutralRatio: try reviewRatio(diagram["2"]),
        notRecommendedRatio: try reviewRatio(diagram["3"]))
}

/// Upstream `AlbumReviewRepliesPage.fromApi`.
private func parseAlbumReviewRepliesPage(
    _ data: [String: JSONValue], commentId: String, page: Int
) throws -> AlbumReviewRepliesPage {
    let rootId = try xmlyIdentifier(commentId)
    var root: AlbumReview? = nil
    if let rawRoot = present(data["RootComment"]) {
        guard case .object(let row) = rawRoot else { throw commentsInvalid }
        root = try parseAlbumReview(row)
        if root?.id != rootId { throw commentsInvalid }
    }
    let pagination = xmlyMap(data["commentReplys"])
    let pg = try reviewPagination(pagination, page: page, requestedSize: 20)
    var replies: [AlbumReviewReply] = []
    var ids: Set<String> = []
    for raw in pg.list {
        guard case .object(let row) = raw else { throw commentsInvalid }
        let reply = try parseAlbumReviewReply(row, commentId: rootId)
        if ids.insert(reply.id).inserted { replies.append(reply) }
    }
    return AlbumReviewRepliesPage(
        root: root, replies: replies, page: page,
        pageSize: pg.pageSize, maxPageId: pg.maxPageId, total: pg.total)
}

// MARK: - Service

final class XmlyComments {
    let client: XmlyClient

    init(client: XmlyClient) {
        self.client = client
    }

    private var stamp: String { String(Int(Date().timeIntervalSince1970 * 1000)) }

    /// Upstream `load`: one page of track comments, or — with
    /// `commentId` — one page of that comment's replies (web revision
    /// endpoint, never carries the account; the main list only receives
    /// credentials on the official mobile endpoint, as upstream notes).
    func load(trackId: String, page: Int = 1,
              commentId: String? = nil) async throws -> TrackCommentPage {
        if page < 1 || page > 250 {
            throw XmlyException(code: "comment_limit",
                                message: "最多读取 5000 条评论，请刷新后查看")
        }
        let replies = commentId != nil
        let number = try xmlyIdentifier(trackId)
        let response = try await client.request(
            method: "GET",
            origin: replies ? XmlyClient.searchOrigin : XmlyClient.mobile,
            path: replies ? "/revision/comment/queryReplies"
                : "/comment-mobile/v1/track/comment/\(stamp)",
            query: replies
                ? [("trackId", number),
                   ("commentId", try xmlyIdentifier(commentId ?? "")),
                   ("page", String(page)),
                   ("pageSize", "20")]
                : [("trackId", number),
                   ("pageId", String(page)),
                   ("pageSize", "20"),
                   ("hotPageId", "1"),
                   ("hotPageSize", "0"),
                   ("order", "0"),
                   ("showVersion", "1"),
                   ("source", "2")],
            account: replies ? false : client.accountAvailable)
        guard let container = present(response[replies ? "data" : "comment"]),
              case .object(let data) = container else {
            throw commentsInvalid
        }
        let currentPage = try commentCount(data[replies ? "currentPage" : "pageId"])
        if currentPage != page { throw commentsInvalid }
        let total = try commentCount(data[replies ? "totalComment" : "totalCount"])
        let pages = try commentCount(data[replies ? "totalPage" : "maxPageId"])
        guard case .array(let raw)? = present(data[replies ? "replies" : "list"]),
              raw.count <= 20 else { throw commentsInvalid }
        var comments: [TrackComment] = []
        var ids: Set<String> = []
        for value in raw {
            guard case .object(let row) = value else { throw commentsInvalid }
            let id = try xmlyIdentifier(xmlyText(row["id"]))
            if !ids.insert(id).inserted { throw commentsInvalid }
            guard present(row["content"])?.stringValue != nil else {
                throw commentsInvalid
            }
            if let rawTrackId = present(row["trackId"]) {
                if try xmlyIdentifier(xmlyText(rawTrackId)) != number {
                    throw commentsInvalid
                }
            }
            let uid = present(row["uid"]) == nil
                ? "" : try xmlyIdentifier(xmlyText(row["uid"]))
            comments.append(TrackComment(
                id: id,
                uid: uid,
                author: commentText(row["nickname"]),
                content: row["content"]?.stringValue ?? "",
                createdAt: try commentCreatedAt(
                    row[replies ? "createAt" : "createdAt"]),
                likes: try commentCount(present(row["likes"]) ?? .number(0)),
                replyCount: try commentCount(present(row["replyCount"]) ?? .number(0)),
                parentAuthor: commentText(row["parentNickname"]),
                avatarUrl: commentAvatar(row["smallHeader"]),
                liked: row["liked"] == .bool(true)
                    || present(row["likeStatus"])?.intValue == 1))
        }
        return TrackCommentPage(comments: comments, total: total,
                                hasMore: page < pages)
    }

    /// Upstream `create`: post a top-level comment on a track. (The
    /// captured create token is the normal login token after its UID
    /// prefix — exactly what XmlyClient.context() returns.)
    func create(trackId: String, content: String) async throws {
        let context = try client.context()
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw XmlyException(code: "empty_comment",
                                message: "请输入评论内容", definitive: true)
        }
        _ = try await client.request(
            method: "POST", origin: XmlyClient.mobile,
            path: "/comment-mobile/v1/create",
            data: [
                "uid": .string(context["uid"] ?? ""),
                "token": .string(context["token"] ?? ""),
                "setTop": .string("false"),
                "topExpireTime": .string("0"),
                "trackId": .string(try xmlyIdentifier(trackId)),
                "startTime": .string("0"),
                "synchaos": .string("0"),
                "endTime": .string("0"),
                "content": .string(trimmed),
            ],
            form: true)
    }

    private func requireUid() throws -> String {
        guard let uid = try client.context()["uid"] else {
            throw XmlyException(code: "login_required",
                                message: "请先登录", definitive: true)
        }
        return uid
    }

    /// Upstream `setLiked`.
    func setLiked(trackId: String, comment: TrackComment,
                  liked: Bool) async throws {
        let uid = try requireUid()
        _ = try await client.request(
            method: "POST", origin: XmlyClient.mobile,
            path: "/comment-mobile/like",
            data: [
                "uid": .string(uid),
                "islike": .string(liked ? "true" : "false"),
                "trackId": .string(try xmlyIdentifier(trackId)),
                "commentId": .string(try xmlyIdentifier(comment.id)),
                "device": .string("android"),
            ],
            form: true)
    }

    /// Upstream `delete`: own comments only (checked locally first,
    /// exactly like upstream).
    func delete(trackId: String, comment: TrackComment) async throws {
        let ownUid = try requireUid()
        if comment.uid.isEmpty || comment.uid != ownUid {
            throw XmlyException(code: "permission_denied",
                                message: "只能删除当前账号自己的评论",
                                definitive: true)
        }
        _ = try await client.request(
            method: "POST", origin: XmlyClient.mobile,
            path: "/mobile/comment/delete/\(stamp)",
            data: [
                "trackId": .string(try xmlyIdentifier(trackId)),
                "commentId": .string(try xmlyIdentifier(comment.id)),
                "device": .string("android"),
            ],
            form: true)
    }

    /// Upstream `loadAlbumReviews` (anonymous read; `newest` switches
    /// the order from content-score to time descending).
    func loadAlbumReviews(albumId: String, page: Int = 1,
                          newest: Bool = false) async throws -> AlbumReviewPage {
        if page < 1 || page > 10000 { throw commentsInvalid }
        let response = try await client.request(
            method: "GET", origin: XmlyClient.mobile,
            path: "/album-comment-mobile/album/comment/list/query/\(stamp)",
            query: [("albumId", try xmlyIdentifier(albumId)),
                    ("pageId", String(page)),
                    ("pageSize", "20"),
                    ("order", newest ? "time-desc" : "content-score-desc")],
            account: false, signed: false)
        guard let data = response["data"]?.objectValue else {
            throw commentsInvalid
        }
        return try parseAlbumReviewPage(data, page: page)
    }

    /// Upstream `loadAlbumReviewReplies` (anonymous read).
    func loadAlbumReviewReplies(albumId: String, commentId: String,
                                page: Int = 1) async throws -> AlbumReviewRepliesPage {
        if page < 1 || page > 10000 { throw commentsInvalid }
        let rootId = try xmlyIdentifier(commentId)
        let response = try await client.request(
            method: "GET", origin: XmlyClient.mobile,
            path: "/album-comment-mobile/ipad/album/comment/reply/list/query/\(stamp)",
            query: [("albumId", try xmlyIdentifier(albumId)),
                    ("commentId", rootId),
                    ("pageId", String(page)),
                    ("pageSize", "20")],
            account: false, signed: false)
        guard let data = response["data"]?.objectValue else {
            throw commentsInvalid
        }
        return try parseAlbumReviewRepliesPage(data, commentId: rootId, page: page)
    }
}
