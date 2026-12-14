import SwiftUI

// MARK: - Comments UI (phase 2 batch 1; MeloX-style cards batch 21)
//
// TrackCommentsView: one track's comment list (paged, default order —
// upstream's load has no sort switch), with like/unlike and
// own-comment deletion. Upstream's create endpoint takes no parent
// id, so replies are a read-only paged list (TrackCommentRepliesView),
// exactly like upstream's panel. AlbumReviewsView /
// AlbumReviewRepliesView are the album-side reads (upstream has no
// review composer at all) and keep their original list layout —
// batch 21 item 6 restyles only the track comments.
//
// Batch 21 (item 6) layout, modelled on MeloX's comment sheet: a
// light-grey page (systemGroupedBackground) holding white 24pt-radius
// cards. Batch 31: the card fill is now the semantic
// secondarySystemGroupedBackground (same light colour in light mode,
// dark in dark mode) — the hardcoded white left .primary text
// unreadable in dark mode. The page carries its own header — centred title + a round
// ✕ close button (main list) or a round back chevron (replies) — so
// the system navigation bar is hidden in both containers this view
// can land in (push today, sheet after the PlayerView switch); the
// buttons call `dismiss()`, which pops a pushed page and closes a
// sheet alike. Under the header: a card with the current track
// (cover + episode title + album / anchor), then the section title,
// then every comment inside ONE white card — round avatar, grey
// nickname above black content, a meta line with the date on the
// left and the like button on the right, and hairline dividers that
// start at the content edge instead of crossing the avatar.
//
// Read-only is a standing rule: there is deliberately no composer
// and no reply input anywhere in this file.
//
// Comment content renders as plain text: upstream swaps `[呵呵]`-style
// bracketed tokens for CDN gif images and falls back to the bracketed
// text when an image fails; the text form is what we show (see
// XmlyComments.swift's header note).
//
// Logged-out users can read everything (the reads are anonymous or
// account-optional upstream); writing actions (like) route to the
// login sheet instead of erroring, per the batch brief. Deleting an
// own comment moved from List swipe-actions to the row's context
// menu when the List became a card-based ScrollView.

// MARK: - Shared MeloX-style chrome

private enum CommentsStyle {
    static let cardRadius: CGFloat = 24
    static let cardPadding: CGFloat = 16
    static let avatarSize: CGFloat = 44
    static let avatarSpacing: CGFloat = 12
    /// Hairline dividers start where the comment text starts:
    /// card padding + avatar + avatar-to-text spacing.
    static var dividerLeading: CGFloat {
        cardPadding + avatarSize + avatarSpacing
    }
}

/// Centred-title header with a round button: ✕ (close) on the
/// main comment page, a back chevron on the replies page.
private struct CommentsHeader: View {
    let title: String
    var showsBack = false
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Text(title)
                .font(.headline)
            HStack {
                if showsBack {
                    headerButton(systemImage: "chevron.left")
                }
                Spacer()
                if !showsBack {
                    headerButton(systemImage: "xmark")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func headerButton(systemImage: String) -> some View {
        Button(action: onDismiss) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showsBack ? "返回" : "关闭")
    }
}

private struct CommentSectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 17, weight: .bold))
            .padding(.leading, 4)
    }
}

/// Round comment avatar (the shared candidate-fallback view from the
/// account page, clipped to a circle at the MeloX row size).
private struct CommentAvatar: View {
    let url: URL?

    var body: some View {
        AvatarImageView(urls: url.map { [$0] } ?? [])
            .frame(width: CommentsStyle.avatarSize,
                   height: CommentsStyle.avatarSize)
            .clipShape(Circle())
    }
}

// MARK: Track comment row

/// One comment inside the white card: round avatar on the left; on
/// the right a grey nickname line (with the "回复 X" hint when the
/// comment answers someone), the content in black, and a meta line —
/// date on the left, like icon + count on the right. When
/// `repliesTrack` is set and the comment has replies, the meta line
/// also carries the "N 条回复" link (a small text link, so the like
/// button keeps its own taps — the reason the old List layout hung
/// the link off a side chevron).
private struct TrackCommentRow: View {
    let comment: TrackComment
    var repliesTrack: Track? = nil
    var onLike: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: CommentsStyle.avatarSpacing) {
            CommentAvatar(url: comment.avatarUrl)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(comment.author)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !comment.parentAuthor.isEmpty {
                        Text("回复 \(comment.parentAuthor)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(comment.content)
                    .font(.callout)
                    .foregroundStyle(.primary)
                HStack(spacing: 10) {
                    Text(comment.createdAt)
                    if let repliesTrack, comment.replyCount > 0 {
                        NavigationLink {
                            TrackCommentRepliesView(
                                track: repliesTrack, rootComment: comment)
                        } label: {
                            Text("\(comment.replyCount) 条回复")
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 8)
                    Button(action: onLike) {
                        HStack(spacing: 4) {
                            Image(systemName: comment.liked
                                ? "hand.thumbsup.fill" : "hand.thumbsup")
                            Text("\(comment.likes)")
                        }
                        .foregroundStyle(
                            comment.liked ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: Track comments

struct TrackCommentsView: View {
    @Environment(AppServices.self) private var services
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss

    let track: Track

    @State private var comments: [TrackComment] = []
    @State private var total = 0
    @State private var page = 0
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?
    @State private var statusText: String?
    @State private var showLogin = false

    private var myUid: String? { accountStore.credentials?.uid }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                CommentsHeader(title: "评论") { dismiss() }
                Group {
                    if comments.isEmpty, isLoading {
                        ProgressView("加载中…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if comments.isEmpty, let errorText {
                        ErrorRetryView(message: errorText) {
                            Task { await reload() }
                        }
                    } else {
                        commentList
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showLogin) {
            LoginView(store: accountStore)
        }
        .task { await reload() }
    }

    private var commentList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                trackCard
                if let statusText {
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                }
                CommentSectionTitle(text: sectionTitle)
                if comments.isEmpty {
                    emptyCard
                } else {
                    commentsCard
                }
                if !comments.isEmpty {
                    PagingFooterView(isLoading: isPaging, hasMore: hasMore)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 24)
        }
        .refreshable { await reload() }
    }

    private var sectionTitle: String {
        total > 0 ? "全部评论 \(total)" : "全部评论"
    }

    /// The current episode, MeloX's under-title card: cover thumb,
    /// episode title, album / anchor line.
    private var trackCard: some View {
        HStack(spacing: 12) {
            CoverImage(url: track.coverUrl, size: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(trackSubline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: CommentsStyle.cardRadius))
    }

    private var trackSubline: String {
        let parts = [track.album, track.artist].filter { !$0.isEmpty }
        return parts.isEmpty ? "喜马拉雅" : parts.joined(separator: " · ")
    }

    private var emptyCard: some View {
        ContentUnavailableView(
            "暂无评论", systemImage: "text.bubble",
            description: Text("这集还没有评论。"))
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: CommentsStyle.cardRadius))
    }

    /// All comments in ONE white card, hairline dividers starting at
    /// the text edge (never crossing the avatar).
    private var commentsCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(comments.enumerated()), id: \.element.id) { index, comment in
                if index > 0 {
                    Divider()
                        .padding(.leading, CommentsStyle.dividerLeading)
                        .padding(.trailing, CommentsStyle.cardPadding)
                }
                TrackCommentRow(comment: comment, repliesTrack: track) {
                    Task { await toggleLike(comment) }
                }
                .padding(.horizontal, CommentsStyle.cardPadding)
                .padding(.vertical, 14)
                .onAppear {
                    if comment.id == comments.last?.id {
                        Task { await loadMore() }
                    }
                }
                .contextMenu {
                    if accountStore.isLoggedIn, let myUid,
                       comment.uid == myUid {
                        Button(role: .destructive) {
                            Task { await delete(comment) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: CommentsStyle.cardRadius))
    }

    // MARK: actions

    private func toggleLike(_ comment: TrackComment) async {
        guard accountStore.isLoggedIn else {
            showLogin = true
            return
        }
        let target = !comment.liked
        replace(comment.withLiked(target))
        do {
            try await services.comments().setLiked(
                trackId: track.number, comment: comment, liked: target)
        } catch {
            replace(comment)
            statusText = describe(error)
        }
    }

    private func delete(_ comment: TrackComment) async {
        do {
            try await services.comments().delete(
                trackId: track.number, comment: comment)
            comments.removeAll { $0.id == comment.id }
        } catch {
            statusText = describe(error)
        }
    }

    private func replace(_ comment: TrackComment) {
        if let index = comments.firstIndex(where: { $0.id == comment.id }) {
            comments[index] = comment
        }
    }

    // MARK: loading

    private func reload() async {
        isLoading = comments.isEmpty
        do {
            let result = try await services.comments().load(
                trackId: track.number, page: 1)
            comments = result.comments
            total = result.total
            page = 1
            hasMore = result.hasMore
            errorText = nil
        } catch {
            if comments.isEmpty { errorText = describe(error) }
        }
        isLoading = false
    }

    private func loadMore() async {
        guard hasMore, !isPaging else { return }
        isPaging = true
        do {
            let result = try await services.comments().load(
                trackId: track.number, page: page + 1)
            let known = Set(comments.map(\.id))
            comments.append(contentsOf: result.comments.filter { !known.contains($0.id) })
            total = result.total
            page += 1
            hasMore = result.hasMore
        } catch { }
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

// MARK: Track comment replies (read-only, like upstream)

struct TrackCommentRepliesView: View {
    @Environment(AppServices.self) private var services
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss

    let track: Track
    let rootComment: TrackComment

    @State private var root: TrackComment
    @State private var replies: [TrackComment] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?
    @State private var statusText: String?
    @State private var showLogin = false

    init(track: Track, rootComment: TrackComment) {
        self.track = track
        self.rootComment = rootComment
        _root = State(initialValue: rootComment)
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                CommentsHeader(title: "回复", showsBack: true) { dismiss() }
                Group {
                    if replies.isEmpty, isLoading {
                        ProgressView("加载中…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if replies.isEmpty, let errorText {
                        ErrorRetryView(message: errorText) {
                            Task { await reload() }
                        }
                    } else {
                        replyList
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showLogin) {
            LoginView(store: accountStore)
        }
        .task { await reload() }
    }

    private var replyList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                // The root comment in its own card.
                TrackCommentRow(comment: root) {
                    Task { await toggleLikeRoot() }
                }
                .padding(.horizontal, CommentsStyle.cardPadding)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: CommentsStyle.cardRadius))
                if let statusText {
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                }
                CommentSectionTitle(text: "全部回复")
                if replies.isEmpty {
                    Text("暂无回复")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 18)
                        .frame(maxWidth: .infinity)
                        .background(Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: CommentsStyle.cardRadius))
                } else {
                    repliesCard
                }
                if !replies.isEmpty {
                    PagingFooterView(isLoading: isPaging, hasMore: hasMore)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 24)
        }
        .refreshable { await reload() }
    }

    private var repliesCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(replies.enumerated()), id: \.element.id) { index, reply in
                if index > 0 {
                    Divider()
                        .padding(.leading, CommentsStyle.dividerLeading)
                        .padding(.trailing, CommentsStyle.cardPadding)
                }
                TrackCommentRow(comment: reply) {
                    Task { await toggleLike(reply) }
                }
                .padding(.horizontal, CommentsStyle.cardPadding)
                .padding(.vertical, 14)
                .onAppear {
                    if reply.id == replies.last?.id {
                        Task { await loadMore() }
                    }
                }
                .contextMenu {
                    if accountStore.isLoggedIn,
                       reply.uid == accountStore.credentials?.uid {
                        Button(role: .destructive) {
                            Task { await delete(reply) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: CommentsStyle.cardRadius))
    }

    private func toggleLike(_ reply: TrackComment) async {
        guard accountStore.isLoggedIn else {
            showLogin = true
            return
        }
        let target = !reply.liked
        replace(reply.withLiked(target))
        do {
            try await services.comments().setLiked(
                trackId: track.number, comment: reply, liked: target)
        } catch {
            replace(reply)
            statusText = describe(error)
        }
    }

    private func toggleLikeRoot() async {
        guard accountStore.isLoggedIn else {
            showLogin = true
            return
        }
        let original = root
        let target = !root.liked
        root = root.withLiked(target)
        do {
            try await services.comments().setLiked(
                trackId: track.number, comment: original, liked: target)
        } catch {
            root = original
            statusText = describe(error)
        }
    }

    private func delete(_ reply: TrackComment) async {
        do {
            try await services.comments().delete(
                trackId: track.number, comment: reply)
            replies.removeAll { $0.id == reply.id }
        } catch {
            statusText = describe(error)
        }
    }

    private func replace(_ reply: TrackComment) {
        if let index = replies.firstIndex(where: { $0.id == reply.id }) {
            replies[index] = reply
        }
    }

    private func reload() async {
        isLoading = replies.isEmpty
        do {
            let result = try await services.comments().load(
                trackId: track.number, page: 1, commentId: rootComment.id)
            replies = result.comments
            page = 1
            hasMore = result.hasMore
            errorText = nil
        } catch {
            if replies.isEmpty { errorText = describe(error) }
        }
        isLoading = false
    }

    private func loadMore() async {
        guard hasMore, !isPaging else { return }
        isPaging = true
        do {
            let result = try await services.comments().load(
                trackId: track.number, page: page + 1, commentId: rootComment.id)
            let known = Set(replies.map(\.id))
            replies.append(contentsOf: result.comments.filter { !known.contains($0.id) })
            page += 1
            hasMore = result.hasMore
        } catch { }
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

// MARK: - Album reviews

private struct AlbumReviewRow: View {
    let review: AlbumReview

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CoverImage(url: review.avatarUrl, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(review.author)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    ForEach(Array(review.badges.enumerated()), id: \.offset) { _, badge in
                        HStack(spacing: 3) {
                            CachedImage(url: badge.icon, contentMode: .fit) {
                                EmptyView()
                            }
                            .frame(height: 13)
                            Text(badge.label)
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                    if review.highQuality {
                        Text("精选")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                }
                Text(review.content)
                    .font(.subheadline)
                if let preview = review.previewReply {
                    Text("\(preview.author)：\(preview.content)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 6))
                }
                HStack(spacing: 14) {
                    Text(review.createdAt)
                    if !review.region.isEmpty {
                        Text(review.region)
                    }
                    if let likes = review.likes {
                        Label("\(likes)", systemImage: "hand.thumbsup")
                            .labelStyle(.titleAndIcon)
                    }
                    if review.replyCount > 0 {
                        Text("\(review.replyCount) 条回复")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

struct AlbumReviewsView: View {
    @Environment(AppServices.self) private var services

    let album: Album

    @State private var reviews: [AlbumReview] = []
    @State private var firstPage: AlbumReviewPage?
    @State private var page = 0
    @State private var hasMore = false
    @State private var newest = false
    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?

    var body: some View {
        Group {
            if reviews.isEmpty, isLoading {
                ProgressView("加载中…")
            } else if reviews.isEmpty, let errorText {
                ErrorRetryView(message: errorText) {
                    Task { await reload() }
                }
            } else {
                List {
                    if let firstPage { summarySection(firstPage) }
                    sortSection
                    if reviews.isEmpty {
                        ContentUnavailableView(
                            "暂无评价", systemImage: "star.bubble",
                            description: Text("这张专辑还没有听众评价。"))
                        .listRowSeparator(.hidden)
                    }
                    ForEach(reviews) { review in
                        if review.replyCount > 0 {
                            NavigationLink {
                                AlbumReviewRepliesView(albumId: album.id,
                                                       seed: review)
                            } label: {
                                AlbumReviewRow(review: review)
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if review.id == reviews.last?.id {
                                    Task { await loadMore() }
                                }
                            }
                        } else {
                            AlbumReviewRow(review: review)
                                .onAppear {
                                    if review.id == reviews.last?.id {
                                        Task { await loadMore() }
                                    }
                                }
                        }
                    }
                    if isPaging || !hasMore {
                        if !reviews.isEmpty {
                            PagingFooterView(isLoading: isPaging, hasMore: hasMore)
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable { await reload() }
            }
        }
        .navigationTitle("专辑评价")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    private func summarySection(_ summary: AlbumReviewPage) -> some View {
        Section {
            HStack(spacing: 16) {
                if let score = summary.albumScore {
                    VStack(spacing: 2) {
                        Text(String(format: "%.1f", score))
                            .font(.system(size: 34, weight: .bold))
                        if let count = summary.albumValidScoreNum {
                            Text("\(count) 人评分")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    if !summary.recommendationLabel.isEmpty {
                        Text(summary.recommendationLabel)
                            .font(.subheadline.weight(.medium))
                    }
                    if let count = summary.recommendationCount {
                        Text("共 \(count) 条推荐评价")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let total = summary.allCommentsCount {
                        Text("全部评价 \(total) 条")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let recommended = summary.recommendedRatio {
                        Text(ratioLine(recommended: recommended,
                                       neutral: summary.neutralRatio,
                                       notRecommended: summary.notRecommendedRatio))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func ratioLine(recommended: Double, neutral: Double?,
                           notRecommended: Double?) -> String {
        var parts = ["推荐 \(Int((recommended * 100).rounded()))%"]
        if let neutral { parts.append("一般 \(Int((neutral * 100).rounded()))%") }
        if let notRecommended {
            parts.append("不推荐 \(Int((notRecommended * 100).rounded()))%")
        }
        return parts.joined(separator: " · ")
    }

    private var sortSection: some View {
        Section {
            Picker("排序", selection: $newest) {
                Text("热门").tag(false)
                Text("最新").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: newest) {
                Task { await reload() }
            }
            .listRowSeparator(.hidden)
        }
    }

    private func reload() async {
        isLoading = reviews.isEmpty
        do {
            let result = try await services.comments().loadAlbumReviews(
                albumId: album.id, page: 1, newest: newest)
            reviews = result.comments
            firstPage = result
            page = 1
            hasMore = result.hasMore
            errorText = nil
        } catch {
            if reviews.isEmpty { errorText = describe(error) }
        }
        isLoading = false
    }

    private func loadMore() async {
        guard hasMore, !isPaging else { return }
        isPaging = true
        do {
            let result = try await services.comments().loadAlbumReviews(
                albumId: album.id, page: page + 1, newest: newest)
            let known = Set(reviews.map(\.id))
            reviews.append(contentsOf: result.comments.filter { !known.contains($0.id) })
            page += 1
            hasMore = result.hasMore
        } catch { }
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}

// MARK: Album review replies

struct AlbumReviewRepliesView: View {
    @Environment(AppServices.self) private var services

    let albumId: String
    let seed: AlbumReview

    @State private var root: AlbumReview?
    @State private var replies: [AlbumReviewReply] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?

    var body: some View {
        Group {
            if replies.isEmpty, isLoading {
                ProgressView("加载中…")
            } else if replies.isEmpty, let errorText {
                ErrorRetryView(message: errorText) {
                    Task { await reload() }
                }
            } else {
                List {
                    Section {
                        AlbumReviewRow(review: root ?? seed)
                    }
                    ForEach(replies) { reply in
                        replyRow(reply)
                            .onAppear {
                                if reply.id == replies.last?.id {
                                    Task { await loadMore() }
                                }
                            }
                    }
                    if isPaging || !hasMore {
                        if !replies.isEmpty {
                            PagingFooterView(isLoading: isPaging, hasMore: hasMore)
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable { await reload() }
            }
        }
        .navigationTitle("评价回复")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    private func replyRow(_ reply: AlbumReviewReply) -> some View {
        HStack(alignment: .top, spacing: 10) {
            CoverImage(url: reply.avatarUrl, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(reply.author)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if !reply.parentReplyNickName.isEmpty {
                        Text("回复 \(reply.parentReplyNickName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(reply.content)
                    .font(.subheadline)
                HStack(spacing: 14) {
                    Text(reply.createdAt)
                    if !reply.region.isEmpty {
                        Text(reply.region)
                    }
                    if let likes = reply.likes {
                        Label("\(likes)", systemImage: "hand.thumbsup")
                            .labelStyle(.titleAndIcon)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func reload() async {
        isLoading = replies.isEmpty
        do {
            let result = try await services.comments().loadAlbumReviewReplies(
                albumId: albumId, commentId: seed.id, page: 1)
            root = result.root
            replies = result.replies
            page = 1
            hasMore = result.hasMore
            errorText = nil
        } catch {
            if replies.isEmpty { errorText = describe(error) }
        }
        isLoading = false
    }

    private func loadMore() async {
        guard hasMore, !isPaging else { return }
        isPaging = true
        do {
            let result = try await services.comments().loadAlbumReviewReplies(
                albumId: albumId, commentId: seed.id, page: page + 1)
            let known = Set(replies.map(\.id))
            replies.append(contentsOf: result.replies.filter { !known.contains($0.id) })
            page += 1
            hasMore = result.hasMore
        } catch { }
        isPaging = false
    }

    private func describe(_ error: Error) -> String {
        (error as? XmlyException)?.message ?? error.localizedDescription
    }
}
