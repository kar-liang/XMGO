import SwiftUI

// MARK: - Comments UI (phase 2 batch 1)
//
// TrackCommentsView: one track's comment list (paged, default order —
// upstream's load has no sort switch), with like/unlike, own-comment
// deletion, and a composer. Upstream's create endpoint takes no parent
// id, so replies are a read-only paged list (TrackCommentRepliesView),
// exactly like upstream's panel. AlbumReviewsView /
// AlbumReviewRepliesView are the album-side reads (upstream has no
// review composer at all).
//
// Comment content renders as plain text: upstream swaps `[呵呵]`-style
// bracketed tokens for CDN gif images and falls back to the bracketed
// text when an image fails; the text form is what we show (see
// XmlyComments.swift's header note).
//
// Logged-out users can read everything (the reads are anonymous or
// account-optional upstream); writing actions swap the composer for a
// login guide instead of erroring, per the batch brief.

// MARK: Track comment row

private struct TrackCommentRow: View {
    let comment: TrackComment
    var onLike: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CoverImage(url: comment.avatarUrl, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(comment.author)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if !comment.parentAuthor.isEmpty {
                        Text("回复 \(comment.parentAuthor)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(comment.content)
                    .font(.subheadline)
                HStack(spacing: 14) {
                    Text(comment.createdAt)
                    Button(action: onLike) {
                        Label("\(comment.likes)",
                              systemImage: comment.liked
                                ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(comment.liked ? Color.accentColor : .secondary)
                    if comment.replyCount > 0 {
                        Text("\(comment.replyCount) 条回复")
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

// MARK: Track comments

struct TrackCommentsView: View {
    @Environment(AppServices.self) private var services
    @EnvironmentObject private var accountStore: AccountStore

    let track: Track

    @State private var comments: [TrackComment] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var isPaging = false
    @State private var errorText: String?
    @State private var statusText: String?
    @State private var draft = ""
    @State private var sending = false
    @State private var showLogin = false

    private var myUid: String? { accountStore.credentials?.uid }

    var body: some View {
        Group {
            if comments.isEmpty, isLoading {
                ProgressView("加载中…")
            } else if comments.isEmpty, let errorText {
                ErrorRetryView(message: errorText) {
                    Task { await reload() }
                }
            } else {
                List {
                    if let statusText {
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .listRowSeparator(.hidden)
                    }
                    if comments.isEmpty {
                        ContentUnavailableView(
                            "暂无评论", systemImage: "text.bubble",
                            description: Text("来发表第一条评论吧。"))
                        .listRowSeparator(.hidden)
                    }
                    ForEach(comments) { comment in
                        row(comment)
                    }
                    if isPaging || !hasMore {
                        if !comments.isEmpty {
                            PagingFooterView(isLoading: isPaging, hasMore: hasMore)
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable { await reload() }
            }
        }
        .navigationTitle("评论")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { composerBar }
        .sheet(isPresented: $showLogin) {
            LoginView(store: accountStore)
        }
        .task { await reload() }
    }

    @ViewBuilder
    private func row(_ comment: TrackComment) -> some View {
        // The replies page hangs off a trailing chevron link instead of
        // wrapping the whole row: a Button inside a NavigationLink label
        // (the like button) does not receive taps reliably.
        HStack(spacing: 4) {
            TrackCommentRow(comment: comment) {
                Task { await toggleLike(comment) }
            }
            if comment.replyCount > 0 {
                NavigationLink {
                    TrackCommentRepliesView(track: track, rootComment: comment)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear {
            if comment.id == comments.last?.id {
                Task { await loadMore() }
            }
        }
        .swipeActions(edge: .trailing) {
            deleteAction(comment)
        }
    }

    @ViewBuilder
    private func deleteAction(_ comment: TrackComment) -> some View {
        if accountStore.isLoggedIn, let myUid, comment.uid == myUid {
            Button(role: .destructive) {
                Task { await delete(comment) }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var composerBar: some View {
        if accountStore.isLoggedIn {
            HStack(spacing: 10) {
                TextField("发表评论", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                Button {
                    Task { await send() }
                } label: {
                    if sending {
                        ProgressView()
                    } else {
                        Text("发送").fontWeight(.medium)
                    }
                }
                .disabled(sending
                          || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        } else {
            HStack {
                Text("登录后发表评论")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("去登录") { showLogin = true }
                    .buttonStyle(.glassProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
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

    private func send() async {
        let content = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, !sending else { return }
        sending = true
        do {
            try await services.comments().create(
                trackId: track.number, content: content)
            draft = ""
            statusText = nil
            await reload()
        } catch {
            statusText = describe(error)
        }
        sending = false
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
                        TrackCommentRow(comment: root) {
                            Task { await toggleLikeRoot() }
                        }
                    }
                    if let statusText {
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(replies) { reply in
                        TrackCommentRow(comment: reply) {
                            Task { await toggleLike(reply) }
                        }
                        .onAppear {
                            if reply.id == replies.last?.id {
                                Task { await loadMore() }
                            }
                        }
                        .swipeActions(edge: .trailing) {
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
        .navigationTitle("回复")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLogin) {
            LoginView(store: accountStore)
        }
        .task { await reload() }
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
                            AsyncImage(url: badge.icon) { image in
                                image.resizable().scaledToFit()
                            } placeholder: {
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
