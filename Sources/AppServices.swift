import Foundation

// MARK: - App services (batch 5b: UI wiring)
//
// One XmlyClient (plus the service objects built on it) shared by every
// page. Services are cached per account identity: the first access after
// a login/logout rebuilds the whole stack, so the experience layer's
// library membership scans never leak across accounts. Pages reach this
// through `@Environment(AppServices.self)`; the account store itself
// stays the single source of credentials (CredentialsProvider).

@MainActor
@Observable
final class AppServices {
    let accountStore: AccountStore

    /// Batch 14: the home feed's state lives here, at process
    /// lifetime, instead of in HomeView's @State — the view is torn
    /// down and rebuilt across tab switches, which used to re-run
    /// its .task and visibly reload the feed every time. HomeView
    /// now only calls loadIfNeeded() (a no-op once content exists)
    /// and refresh() from pull-to-refresh.
    let homeFeed = HomeFeedStore()

    /// Batch 19: the 我的 page's three segments (订阅 / 历史 /
    /// 关注的主播） live here for the same reason — LibraryView is
    /// rebuilt across tab switches and app re-entries, and its
    /// view-local @State used to re-fetch every segment each time.
    /// LibraryStore loads each segment once per account; only
    /// pull-to-refresh (or the history segment's dirty
    /// revalidation) fetches again.
    let library = LibraryStore()

    /// Batch 20: process-lifetime album page cache (LRU, 5 albums).
    /// AlbumView is rebuilt on every navigation, and its view-local
    /// state used to re-fetch the album detail and the whole loaded
    /// catalogue from page 1 every time — including re-entering the
    /// same album seconds later. The cache keeps a snapshot per
    /// album so a re-entry renders instantly and only revalidates
    /// quietly in the background.
    let albumCache = AlbumCacheStore()

    @ObservationIgnored private var identity: String?
    @ObservationIgnored private var client: XmlyClient?
    @ObservationIgnored private var _experience: XmlyExperience?
    @ObservationIgnored private var _discovery: XmlyDiscovery?
    @ObservationIgnored private var _browse: XmlyBrowse?
    @ObservationIgnored private var _ranking: XmlyRanking?
    @ObservationIgnored private var _history: XmlyHistory?
    @ObservationIgnored private var _comments: XmlyComments?
    @ObservationIgnored private var _anchor: XmlyAnchor?

    init(accountStore: AccountStore) {
        self.accountStore = accountStore
    }

    var isLoggedIn: Bool { accountStore.isLoggedIn }

    private func refreshIfNeeded() {
        let current = accountStore.credentials?.identity ?? "anonymous"
        if identity == current, client != nil { return }
        // Batch 25: on an account switch, drop the previous
        // account's on-disk personal snapshots so they can never be
        // read back under the new account (the per-identity keys
        // already isolate them; this just stops orphans piling up).
        // Logout deletes them separately in AccountStore.logout().
        if let old = identity, old != "anonymous", old != current {
            DiskCache.deletePersonalSnapshots(identity: old)
        }
        identity = current
        client = try? accountStore.makeClient()
        _experience = nil
        _discovery = nil
        _browse = nil
        _ranking = nil
        _history = nil
        _comments = nil
        _anchor = nil
    }

    func makeClient() throws -> XmlyClient {
        refreshIfNeeded()
        guard let client else {
            throw XmlyException(code: "client_unavailable",
                                message: "网络服务暂不可用，请稍后重试",
                                definitive: true)
        }
        return client
    }

    func experience() throws -> XmlyExperience {
        if let _experience { return _experience }
        let service = XmlyExperience(client: try makeClient())
        _experience = service
        return service
    }

    func discovery() throws -> XmlyDiscovery {
        if let _discovery { return _discovery }
        let service = XmlyDiscovery(client: try makeClient())
        _discovery = service
        return service
    }

    func browse() throws -> XmlyBrowse {
        if let _browse { return _browse }
        let service = XmlyBrowse(client: try makeClient())
        _browse = service
        return service
    }

    func ranking() throws -> XmlyRanking {
        if let _ranking { return _ranking }
        let service = XmlyRanking(client: try makeClient())
        _ranking = service
        return service
    }

    func history() throws -> XmlyHistory {
        if let _history { return _history }
        let service = XmlyHistory(client: try makeClient())
        _history = service
        return service
    }

    /// Phase 2 batch 1: comments (track comments + album reviews).
    func comments() throws -> XmlyComments {
        if let _comments { return _comments }
        let service = XmlyComments(client: try makeClient())
        _comments = service
        return service
    }

    /// Phase 2 batch 1: anchors (profiles, albums/tracks, following).
    func anchor() throws -> XmlyAnchor {
        if let _anchor { return _anchor }
        let service = XmlyAnchor(client: try makeClient())
        _anchor = service
        return service
    }

    // Batch 11: the manuscript() accessor was removed with the
    // player's manuscript page (feature dropped by user decision);
    // XmlyManuscript.swift is deleted.

    /// Drops the experience layer's cached library scans (favourites /
    /// subscriptions) after a mutation made elsewhere.
    func invalidateLibrary() {
        _experience?.invalidateLibrary()
    }
}

/// SkipRecommendationProviding adapter so PlayerEngine can ask for album
/// skip recommendations without owning a client: resolves the shared
/// XmlyExperience lazily per call (identity changes included).
final class ServicesSkipProvider: SkipRecommendationProviding {
    private let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    func recommendation(albumId: String) async -> AlbumSkipRecommendation? {
        let experience = await MainActor.run { try? self.services.experience() }
        return await experience?.recommendation(albumId: albumId)
    }
}
