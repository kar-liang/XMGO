import Foundation

/// Extra home rows (batch 29): category-hot rows and more-ranking
/// rows, built only on the already-ported discovery / browse /
/// ranking services — no new network layer. Both helpers return
/// plain `[HomeSection]` so the caller (HomeFeedStore) can append
/// them after the channel sections; every per-row failure is
/// swallowed — a bad row is skipped, never an error. All requests
/// are sequential, never parallel (rate-limit safety).
/// @MainActor: AppServices is @MainActor-isolated, so its
/// browse()/ranking() accessors cannot be called from a plain
/// non-isolated context — the 0.5.9 build failed on exactly that
/// (3 errors, HomeExtraSections.swift:23/78/79). These helpers
/// are only ever called from HomeFeedStore.load(), which is
/// already @MainActor, so isolating the enum changes no
/// behaviour.
@MainActor
enum HomeExtraSections {

    /// Category-hot rows: one row per top-level browse category,
    /// albums sorted by most-played (browse sort 3 = 最多播放;
    /// 1 = 综合, 2 = 最新). At most the first `limit` categories
    /// are tried; a category whose album page fails or comes back
    /// empty is skipped. The row title is the category name
    /// (`BrowseAlbumPage.section` is titled "专辑" and is
    /// retitled here).
    static func categoryHotSections(services: AppServices,
                                    limit: Int = 5) async -> [HomeSection] {
        let browse: XmlyBrowse
        do {
            browse = try services.browse()
        } catch {
            return []
        }
        let categories: [BrowseCategory]
        do {
            categories = try await browse.categories()
        } catch {
            return []
        }
        var sections: [HomeSection] = []
        var seenTitles = Set<String>()
        for category in categories.prefix(limit) {
            do {
                let page = try await browse.albums(
                    categoryId: category.id, sort: 3, page: 1)
                var section = page.section
                guard !section.albums.isEmpty,
                      seenTitles.insert(category.title).inserted
                else { continue }
                section.title = category.title
                sections.append(section)
            } catch {
                continue
            }
        }
        return sections
    }

    /// More-ranking rows: one hot-chart row per browse category.
    ///
    /// This deliberately uses the already-ported
    /// `XmlyRanking.hot(categoryId:)` — the same code path
    /// upstream's home ranking section uses — instead of the
    /// newly ported `rankTabs` / `rankElements` pair, so the home
    /// page has exactly one ranking-row dialect. `rankTabs` /
    /// `rankElements` feed upstream's Discover ranking browser
    /// (a browsable ranking directory: categories -> tabs ->
    /// blocks, some blocks being anchor-only with no albums to
    /// render as cards), not home rows; using both would duplicate
    /// the same charts in two shapes.
    ///
    /// `hot()` silently falls back to the all-site chart when a
    /// category has no cluster entry — that chart duplicates the
    /// home feed's own 热播榜 row, so it is dropped here (title
    /// "全站热播榜"), as is any repeated title. At most `limit`
    /// rows; at most the first 8 categories are tried, so a run
    /// of fallbacks cannot turn into an unbounded request chain
    /// (`hot()` costs 2 requests per category). A failed category
    /// is skipped.
    static func rankingSections(services: AppServices,
                                limit: Int = 5) async -> [HomeSection] {
        let ranking: XmlyRanking
        let browse: XmlyBrowse
        do {
            ranking = try services.ranking()
            browse = try services.browse()
        } catch {
            return []
        }
        let categories: [BrowseCategory]
        do {
            categories = try await browse.categories()
        } catch {
            return []
        }
        var sections: [HomeSection] = []
        var seenTitles = Set<String>()
        for category in categories.prefix(8) {
            guard sections.count < limit else { break }
            do {
                let section = try await ranking.hot(categoryId: category.id)
                // All-site fallback chart: same data as the home
                // feed's own 热播榜 row, so never show it twice.
                if section.title == "全站热播榜" { continue }
                guard !section.albums.isEmpty,
                      seenTitles.insert(section.title).inserted
                else { continue }
                sections.append(section)
            } catch {
                continue
            }
        }
        return sections
    }
}
