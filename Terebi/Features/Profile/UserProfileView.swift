import Observation
import SwiftUI
import UIKit

enum SpaceVideoOrder: String, CaseIterable, Equatable, Sendable {
    case pubdate = "最新发布"
    case click = "最多播放"

    var apiValue: String {
        switch self {
        case .pubdate: return "pubdate"
        case .click: return "click"
        }
    }
}

enum SpaceCollectionKind: String, Equatable, Hashable, Sendable {
    case season
    case series

    var badgeTitle: String {
        switch self {
        case .season: return "合集"
        case .series: return "列表"
        }
    }
}

struct SpaceCollectionItem: Identifiable, Hashable, Sendable {
    let id: String
    let rawID: Int64
    let kind: SpaceCollectionKind
    let title: String
    let description: String
    let coverURL: URL?
    let total: Int
}

struct SpaceArticleItem: Identifiable, Hashable, Sendable {
    let id: String
    let opusID: String?
    let cvid: Int64?
    let title: String
    let summary: String
    let coverURL: URL?
    let statText: String
    let pubTimeText: String
}

enum SpaceReactionKind: String, CaseIterable, Equatable, Sendable {
    case liked = "赞过"
    case coined = "投币"
}

private enum SpaceTab: String, CaseIterable, Identifiable, Equatable {
    case videos = "投稿"
    case collections = "合集"
    case dynamics = "动态"
    case articles = "专栏"
    case favorites = "收藏夹"
    case reactions = "赞过/投币"

    var id: String { rawValue }
}

private enum SpaceJSONParser {
    static func parseCollections(from json: SpaceJSON) -> (items: [SpaceCollectionItem], hasMore: Bool) {
        let lists = json["items_lists"] ?? json
        var items: [SpaceCollectionItem] = []

        for entry in lists["seasons_list"]?.arrayValue ?? [] {
            guard let meta = entry["meta"],
                  let rawID = meta["season_id"]?.int64Value,
                  rawID > 0
            else { continue }
            let title = meta["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "合集"
            let desc = meta["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallbackCover = entry["archives"]?.arrayValue.first?["pic"]?.stringValue
            let cover = BiliURL.image(meta["cover"]?.stringValue ?? fallbackCover, thumbnailWidth: 480)
            let total = meta["total"]?.intValue ?? entry["archives"]?.arrayValue.count ?? 0
            items.append(SpaceCollectionItem(
                id: "season-\(rawID)",
                rawID: rawID,
                kind: .season,
                title: title,
                description: desc,
                coverURL: cover,
                total: total
            ))
        }

        for entry in lists["series_list"]?.arrayValue ?? [] {
            guard let meta = entry["meta"],
                  let rawID = meta["series_id"]?.int64Value,
                  rawID > 0
            else { continue }
            let title = meta["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "视频列表"
            let desc = meta["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallbackCover = entry["archives"]?.arrayValue.first?["pic"]?.stringValue
            let cover = BiliURL.image(meta["cover"]?.stringValue ?? fallbackCover, thumbnailWidth: 480)
            let total = meta["total"]?.intValue ?? entry["archives"]?.arrayValue.count ?? 0
            items.append(SpaceCollectionItem(
                id: "series-\(rawID)",
                rawID: rawID,
                kind: .series,
                title: title,
                description: desc,
                coverURL: cover,
                total: total
            ))
        }

        let page = lists["page"]
        let pageNum = page?["page_num"]?.intValue ?? 1
        let pageSize = page?["page_size"]?.intValue ?? 10
        let totalCount = page?["total"]?.intValue ?? items.count
        let hasMore = (pageNum * pageSize < totalCount) && !items.isEmpty
        return (items, hasMore)
    }

    static func parseArchiveVideos(from json: SpaceJSON, fallbackAuthor: String) -> (items: [VideoCard], hasMore: Bool, total: Int) {
        let rawList = json["archives"]?.arrayValue ?? json["item"]?.arrayValue ?? []
        let items: [VideoCard] = rawList.compactMap { entry in
            let aid: Int64? = {
                if let v = entry["aid"]?.int64Value, v > 0 { return v }
                if let v = entry["param"]?.int64Value, v > 0 { return v }
                return nil
            }()
            let bvid: String? = {
                if let raw = entry["bvid"]?.stringValue, !raw.isEmpty { return raw }
                if let aid, aid > 0 { return BiliLinkParser.avToBV(UInt64(aid)) }
                return nil
            }()
            guard let bvid, !bvid.isEmpty else { return nil }
            let title = entry["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? bvid
            let cover = BiliURL.image(entry["pic"]?.stringValue ?? entry["cover"]?.stringValue, thumbnailWidth: 640)
            let duration = entry["duration"]?.intValue ?? 0
            let author = entry["author"]?.stringValue ?? fallbackAuthor
            let views = entry["stat"]?["view"]?.intValue ?? entry["play"]?.intValue ?? 0
            let danmakus = entry["stat"]?["danmaku"]?.intValue ?? entry["danmaku"]?.intValue ?? 0
            return VideoCard(
                bvid: bvid,
                title: title,
                coverURL: cover,
                duration: duration,
                ownerName: author,
                ownerFaceURL: nil,
                views: views,
                danmakus: danmakus,
                aid: aid
            )
        }
        let page = json["page"]
        let total = page?["total"]?.intValue ?? json["count"]?.intValue ?? items.count
        let pageNum = page?["page_num"]?.intValue ?? page?["num"]?.intValue ?? 1
        let pageSize = page?["page_size"]?.intValue ?? page?["size"]?.intValue ?? 30
        let hasMore = page != nil ? (pageNum * pageSize < total) : (items.count >= 20)
        return (items, hasMore && !items.isEmpty, total)
    }

    static func parseOpusArticles(from json: SpaceJSON) -> (items: [SpaceArticleItem], offset: String, hasMore: Bool) {
        let rawItems = json["items"]?.arrayValue ?? []
        let items: [SpaceArticleItem] = rawItems.compactMap { entry in
            let opusID = entry["opus_id"]?.stringValue
            let jumpURL = entry["jump_url"]?.stringValue
            let cvid = extractCVID(from: jumpURL)
            guard (opusID != nil && !(opusID?.isEmpty ?? true)) || cvid != nil else { return nil }
            let rawTitle = entry["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawContent = entry["content"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = (rawTitle?.isEmpty == false ? rawTitle : nil) ?? (rawContent.isEmpty ? "专栏文章" : rawContent)
            let summary = (rawTitle?.isEmpty == false && rawContent != title) ? rawContent : ""
            let coverURL = BiliURL.image(entry["cover"]?["url"]?.stringValue, thumbnailWidth: 480)
            let likeText = entry["stat"]?["like"]?.stringValue ?? ""
            let statText = likeText.isEmpty ? "" : "\(likeText) 赞"
            let pubTimeText = entry["pub_time"]?.stringValue ?? ""
            let id = opusID ?? "cv\(cvid ?? 0)"
            return SpaceArticleItem(
                id: id,
                opusID: opusID,
                cvid: cvid,
                title: title,
                summary: summary,
                coverURL: coverURL,
                statText: statText,
                pubTimeText: pubTimeText
            )
        }
        let offset = json["offset"]?.stringValue ?? ""
        let hasMore = json["has_more"]?.boolValue ?? false
        return (items, offset, hasMore && !items.isEmpty)
    }

    static func parseLegacyArticles(from json: SpaceJSON) -> (items: [SpaceArticleItem], hasMore: Bool) {
        let rawItems = json["item"]?.arrayValue ?? []
        let items: [SpaceArticleItem] = rawItems.compactMap { entry in
            guard let cvid = entry["id"]?.int64Value, cvid > 0 else { return nil }
            let title = entry["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "专栏 cv\(cvid)"
            let summary = entry["summary"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let coverURL = BiliURL.image(entry["image_urls"]?.arrayValue.first?.stringValue, thumbnailWidth: 480)
            let views = entry["stats"]?["view"]?.intValue ?? 0
            let likes = entry["stats"]?["like"]?.intValue ?? 0
            var parts: [String] = []
            if views > 0 { parts.append("\(Formatters.count(views))阅读") }
            if likes > 0 { parts.append("\(Formatters.count(likes))赞") }
            let pubTimeText: String = {
                if let ts = entry["publish_time"]?.intValue, ts > 0 {
                    return Formatters.dateString(Date(timeIntervalSince1970: TimeInterval(ts)))
                }
                return ""
            }()
            return SpaceArticleItem(
                id: "cv\(cvid)",
                opusID: nil,
                cvid: cvid,
                title: title,
                summary: summary,
                coverURL: coverURL,
                statText: parts.joined(separator: " · "),
                pubTimeText: pubTimeText
            )
        }
        return (items, items.count >= 10)
    }

    static func isPrivacyRestrictedError(_ error: Error) -> Bool {
        if case APIError.server(let code, let message) = error {
            if [53013, 53014, 53006, 53007, 403].contains(code) {
                return true
            }
            if message.contains("隐私") || message.contains("未公开") || message.contains("无权") {
                return true
            }
        }
        return false
    }

    static func parseIPLocation(from json: SpaceJSON) -> String? {
        let card = json["card"] ?? json
        let tagArrays = [
            card["space_tag"]?.arrayValue ?? [],
            card["space_tag_bottom"]?.arrayValue ?? [],
        ]
        for tags in tagArrays {
            for tag in tags {
                let type = tag["type"]?.stringValue?.lowercased() ?? ""
                let title = tag["title"]?.stringValue ?? ""
                if type == "location" || title.contains("IP属地") {
                    if let location = Formatters.ipLocation(title) {
                        return location
                    }
                }
            }
        }
        return Formatters.ipLocation(card["ip_location"]?.stringValue)
    }

    private static func extractCVID(from raw: String?) -> Int64? {
        guard let raw, !raw.isEmpty else { return nil }
        if let range = raw.range(of: #"cv(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
            return Int64(raw[range].dropFirst(2))
        }
        return nil
    }
}

@MainActor
@Observable
final class UserSpaceViewModel {
    let mid: Int64
    private(set) var info: SpaceInfoDTO?
    private(set) var ipLocation: String?
    private(set) var follower = 0
    private(set) var following = 0
    private(set) var videoTotal = 0
    private(set) var isFollowing = false
    private(set) var isTogglingFollow = false
    private(set) var isTogglingBlock = false
    private(set) var videos: [VideoCard] = []
    private(set) var videoOrder: SpaceVideoOrder = .pubdate
    private(set) var state: LoadState = .idle
    private(set) var videosError: String?
    private(set) var isLoadingMore = false
    private(set) var isReloadingVideos = false
    private(set) var hasMore = false
    private(set) var errorMessage: String?

    private(set) var collections: [SpaceCollectionItem] = []
    private(set) var collectionsState: LoadState = .idle
    private(set) var collectionsHasMore = false
    private(set) var isLoadingMoreCollections = false
    private var collectionsPage = 1

    private(set) var dynamics: [DynamicPost] = []
    private(set) var dynamicsState: LoadState = .idle
    private(set) var dynamicsHasMore = true
    private(set) var isLoadingMoreDynamics = false
    private(set) var dynamicsLoadMoreError: String?
    private(set) var activeDynamicKeyword = ""
    private var dynamicsOffset = ""
    private var dynamicSearchPage = 1

    private(set) var articles: [SpaceArticleItem] = []
    private(set) var articlesState: LoadState = .idle
    private(set) var articlesHasMore = false
    private(set) var isLoadingMoreArticles = false
    private var articlesPage = 1
    private var articlesOffset = ""
    private var usesLegacyArticles = false

    private(set) var folders: [FavoriteFolder] = []
    private(set) var foldersState: LoadState = .idle

    private(set) var likedVideos: [VideoCard] = []
    private(set) var likedState: LoadState = .idle
    private(set) var likedPrivacyRestricted = false
    private(set) var likedHasMore = false
    private(set) var isLoadingMoreLiked = false
    private var likedPage = 1

    private(set) var coinVideos: [VideoCard] = []
    private(set) var coinState: LoadState = .idle
    private(set) var coinPrivacyRestricted = false
    private(set) var coinHasMore = false
    private(set) var isLoadingMoreCoin = false
    private var coinPage = 1

    private var nextPage = 2
    private var seen: Set<String> = []
    private var videoRequestToken = 0
    private var dynamicRequestID = UUID()

    init(mid: Int64) {
        self.mid = mid
    }

    func loadIfNeeded() async {
        guard state == .idle else { return }
        await reload()
    }

    func reload() async {
        if info == nil {
            state = .loading
        }
        videosError = nil
        videoRequestToken += 1
        let token = videoRequestToken

        async let infoTask = BiliAPI.spaceInfo(mid: mid)
        async let statTask = BiliAPI.spaceStat(mid: mid)
        async let videosTask = BiliAPI.spaceVideos(mid: mid, page: 1, order: videoOrder.apiValue)
        async let homeTask = try? BiliAPI.spaceHome(mid: mid)

        do {
            info = try await infoTask
        } catch {
            if info == nil {
                state = .failed(error.localizedDescription)
                return
            }
        }

        if let stat = try? await statTask {
            follower = stat.follower?.value ?? 0
            following = stat.following?.value ?? 0
        }

        do {
            let result = try await videosTask
            if token == videoRequestToken {
                videos = result.items
                seen = Set(result.items.map(\.bvid))
                nextPage = 2
                hasMore = result.hasMore
                videoTotal = max(result.total, result.items.count)
            }
        } catch {
            if token == videoRequestToken {
                videosError = error.localizedDescription
            }
        }

        state = .loaded
        async let followTask: Void = refreshFollowStatus()
        if let homeJSON = await homeTask,
           let location = SpaceJSONParser.parseIPLocation(from: homeJSON) {
            ipLocation = location
        }
        await followTask
    }

    func refreshFollowStatus() async {
        guard AuthStore.shared.isLoggedIn, AuthStore.shared.profile?.mid != mid else {
            isFollowing = false
            return
        }
        isFollowing = (try? await BiliAPI.isFollowing(mid: mid)) ?? false
    }

    func setVideoOrder(_ order: SpaceVideoOrder) async {
        guard order != videoOrder else { return }
        videoOrder = order
        videoRequestToken += 1
        let token = videoRequestToken
        isReloadingVideos = true
        videosError = nil
        defer {
            if token == videoRequestToken {
                isReloadingVideos = false
            }
        }
        do {
            let result = try await BiliAPI.spaceVideos(mid: mid, page: 1, order: order.apiValue)
            guard token == videoRequestToken else { return }
            videos = result.items
            seen = Set(result.items.map(\.bvid))
            nextPage = 2
            hasMore = result.hasMore
            videoTotal = max(result.total, result.items.count)
        } catch {
            guard token == videoRequestToken else { return }
            videosError = error.localizedDescription
        }
    }

    func loadMore() async {
        guard state == .loaded, hasMore, !isLoadingMore, !isReloadingVideos, !videos.isEmpty else { return }
        let token = videoRequestToken
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let result = try await BiliAPI.spaceVideos(mid: mid, page: nextPage, order: videoOrder.apiValue)
            guard token == videoRequestToken else { return }
            let fresh = result.items.filter { seen.insert($0.bvid).inserted }
            videos.append(contentsOf: fresh)
            nextPage += 1
            hasMore = result.hasMore && !fresh.isEmpty
        } catch {
            guard token == videoRequestToken else { return }
            errorMessage = error.localizedDescription
        }
    }

    func toggleFollow() async {
        guard !isTogglingFollow else { return }
        isTogglingFollow = true
        defer { isTogglingFollow = false }
        let target = !isFollowing
        do {
            try await BiliAPI.setFollowing(mid: mid, following: target)
            isFollowing = target
            follower = max(0, follower + (target ? 1 : -1))
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func blockUser() async -> Bool {
        guard !isTogglingBlock else { return false }
        isTogglingBlock = true
        defer { isTogglingBlock = false }
        do {
            try await BlocklistStore.shared.block(
                mid: mid,
                name: info?.name ?? "UID \(mid)",
                face: info?.face
            )
            if isFollowing {
                isFollowing = false
                follower = max(0, follower - 1)
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func unblockUser() async -> Bool {
        guard !isTogglingBlock else { return false }
        isTogglingBlock = true
        defer { isTogglingBlock = false }
        do {
            try await BlocklistStore.shared.unblock(mid: mid)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func loadCollectionsIfNeeded() async {
        guard collectionsState == .idle else { return }
        await reloadCollections()
    }

    func reloadCollections() async {
        collectionsState = .loading
        collectionsPage = 1
        do {
            let json = try await BiliAPI.spaceSeasonSeries(mid: mid, page: 1)
            let parsed = SpaceJSONParser.parseCollections(from: json)
            collections = parsed.items
            collectionsHasMore = parsed.hasMore
            collectionsState = .loaded
        } catch {
            collectionsState = .failed(error.localizedDescription)
        }
    }

    func loadMoreCollections() async {
        guard collectionsState == .loaded, collectionsHasMore, !isLoadingMoreCollections else { return }
        isLoadingMoreCollections = true
        defer { isLoadingMoreCollections = false }
        let next = collectionsPage + 1
        do {
            let json = try await BiliAPI.spaceSeasonSeries(mid: mid, page: next)
            let parsed = SpaceJSONParser.parseCollections(from: json)
            let existing = Set(collections.map(\.id))
            let fresh = parsed.items.filter { !existing.contains($0.id) }
            collections.append(contentsOf: fresh)
            collectionsPage = next
            collectionsHasMore = parsed.hasMore && !fresh.isEmpty
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleDynamicLike(_ post: DynamicPost) async {
        let targetLiked = !post.isLiked
        do {
            try await BiliAPI.likeDynamic(id: post.id, liked: targetLiked)
            if let index = dynamics.firstIndex(where: { $0.id == post.id }) {
                dynamics[index].isLiked = targetLiked
                dynamics[index].likeCount = max(0, dynamics[index].likeCount + (targetLiked ? 1 : -1))
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteDynamic(_ post: DynamicPost) async -> Bool {
        do {
            try await BiliAPI.deleteDynamic(id: post.id)
            removeDynamic(id: post.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func updateDynamic(_ updated: DynamicPost) {
        if let index = dynamics.firstIndex(where: { $0.id == updated.id }) {
            dynamics[index] = updated
        }
    }

    func removeDynamic(id: String) {
        dynamics.removeAll { $0.id == id }
    }

    func loadDynamicsIfNeeded() async {
        guard dynamicsState == .idle else { return }
        await reloadDynamics()
    }

    func searchDynamics(keyword: String) async {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        activeDynamicKeyword = trimmed
        await reloadDynamics()
    }

    func reloadDynamics() async {
        let id = UUID()
        let session = AuthStore.shared.sessionID
        dynamicRequestID = id
        isLoadingMoreDynamics = false
        let query = activeDynamicKeyword
        dynamicsState = .loading
        dynamics = []
        dynamicsHasMore = false
        dynamicsLoadMoreError = nil
        dynamicsOffset = ""
        dynamicSearchPage = 1
        do {
            let page: DynamicsPage
            if query.isEmpty {
                page = try await BiliAPI.spaceDynamicPosts(mid: mid)
            } else {
                let json = try await BiliAPI.spaceDynamicSearch(
                    mid: mid,
                    page: 1,
                    offset: "",
                    keyword: query
                )
                page = BiliAPI.parseSpaceDynamicPage(from: json)
            }
            guard dynamicRequestID == id, AuthStore.shared.sessionID == session else { return }
            try Task.checkCancellation()
            var seen = Set<String>()
            dynamics = page.items.filter { seen.insert($0.id).inserted }
            dynamicsOffset = page.offset
            dynamicsHasMore = page.hasMore
            dynamicsState = .loaded
        } catch {
            guard dynamicRequestID == id, AuthStore.shared.sessionID == session else { return }
            dynamicsState = Task.isCancelled ? .idle : .failed(error.localizedDescription)
        }
    }

    func loadMoreDynamics() async {
        guard dynamicsState == .loaded, dynamicsHasMore, !isLoadingMoreDynamics else { return }
        let query = activeDynamicKeyword
        let id = dynamicRequestID
        let session = AuthStore.shared.sessionID
        if query.isEmpty && dynamicsOffset.isEmpty { return }
        isLoadingMoreDynamics = true
        dynamicsLoadMoreError = nil
        defer {
            if dynamicRequestID == id { isLoadingMoreDynamics = false }
        }
        do {
            let page: DynamicsPage
            if query.isEmpty {
                page = try await BiliAPI.spaceDynamicPosts(mid: mid, offset: dynamicsOffset)
            } else {
                let next = dynamicSearchPage + 1
                let json = try await BiliAPI.spaceDynamicSearch(
                    mid: mid,
                    page: next,
                    offset: dynamicsOffset,
                    keyword: query
                )
                page = BiliAPI.parseSpaceDynamicPage(from: json)
                guard dynamicRequestID == id, AuthStore.shared.sessionID == session else { return }
                try Task.checkCancellation()
                dynamicSearchPage = next
            }
            guard dynamicRequestID == id, AuthStore.shared.sessionID == session else { return }
            try Task.checkCancellation()
            var existing = Set(dynamics.map(\.id))
            let fresh = page.items.filter { existing.insert($0.id).inserted }
            dynamics.append(contentsOf: fresh)
            dynamicsOffset = page.offset
            dynamicsHasMore = page.hasMore && !fresh.isEmpty
        } catch {
            guard dynamicRequestID == id, AuthStore.shared.sessionID == session, !Task.isCancelled else { return }
            dynamicsLoadMoreError = error.localizedDescription
        }
    }

    func loadArticlesIfNeeded() async {
        guard articlesState == .idle else { return }
        await reloadArticles()
    }

    func reloadArticles() async {
        articlesState = .loading
        articlesPage = 1
        articlesOffset = ""
        usesLegacyArticles = false
        do {
            let opusJSON = try await BiliAPI.spaceOpus(mid: mid, page: 1, offset: "", type: "article")
            let parsed = SpaceJSONParser.parseOpusArticles(from: opusJSON)
            if !parsed.items.isEmpty {
                articles = parsed.items
                articlesOffset = parsed.offset
                articlesHasMore = parsed.hasMore
                articlesState = .loaded
                return
            }
        } catch {
        }

        do {
            let legacyJSON = try await BiliAPI.spaceArticles(mid: mid, page: 1)
            let parsed = SpaceJSONParser.parseLegacyArticles(from: legacyJSON)
            usesLegacyArticles = true
            articles = parsed.items
            articlesHasMore = parsed.hasMore
            articlesState = .loaded
        } catch {
            articles = []
            articlesHasMore = false
            articlesState = .failed(error.localizedDescription)
        }
    }

    func loadMoreArticles() async {
        guard articlesState == .loaded, articlesHasMore, !isLoadingMoreArticles else { return }
        isLoadingMoreArticles = true
        defer { isLoadingMoreArticles = false }
        let next = articlesPage + 1
        do {
            if usesLegacyArticles {
                let json = try await BiliAPI.spaceArticles(mid: mid, page: next)
                let parsed = SpaceJSONParser.parseLegacyArticles(from: json)
                let existing = Set(articles.map(\.id))
                let fresh = parsed.items.filter { !existing.contains($0.id) }
                articles.append(contentsOf: fresh)
                articlesPage = next
                articlesHasMore = parsed.hasMore && !fresh.isEmpty
            } else {
                let json = try await BiliAPI.spaceOpus(mid: mid, page: next, offset: articlesOffset, type: "article")
                let parsed = SpaceJSONParser.parseOpusArticles(from: json)
                let existing = Set(articles.map(\.id))
                let fresh = parsed.items.filter { !existing.contains($0.id) }
                articles.append(contentsOf: fresh)
                articlesPage = next
                articlesOffset = parsed.offset
                articlesHasMore = parsed.hasMore && !fresh.isEmpty
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadFoldersIfNeeded() async {
        guard foldersState == .idle else { return }
        await reloadFolders()
    }

    func reloadFolders() async {
        foldersState = .loading
        do {
            folders = try await BiliAPI.favoriteFolders(mid: mid)
            foldersState = .loaded
        } catch {
            foldersState = .failed(error.localizedDescription)
        }
    }

    func loadReactionsIfNeeded(kind: SpaceReactionKind) async {
        switch kind {
        case .liked:
            guard likedState == .idle else { return }
            await reloadLikedVideos()
        case .coined:
            guard coinState == .idle else { return }
            await reloadCoinVideos()
        }
    }

    func reloadLikedVideos() async {
        likedState = .loading
        likedPrivacyRestricted = false
        likedPage = 1
        do {
            let json = try await BiliAPI.spaceLikedVideos(mid: mid, page: 1)
            let parsed = SpaceJSONParser.parseArchiveVideos(from: json, fallbackAuthor: "")
            likedVideos = parsed.items
            likedHasMore = parsed.hasMore
            likedState = .loaded
        } catch {
            if SpaceJSONParser.isPrivacyRestrictedError(error) {
                likedVideos = []
                likedHasMore = false
                likedPrivacyRestricted = true
                likedState = .loaded
            } else {
                likedState = .failed(error.localizedDescription)
            }
        }
    }

    func loadMoreLikedVideos() async {
        guard likedState == .loaded, likedHasMore, !isLoadingMoreLiked else { return }
        isLoadingMoreLiked = true
        defer { isLoadingMoreLiked = false }
        let next = likedPage + 1
        do {
            let json = try await BiliAPI.spaceLikedVideos(mid: mid, page: next)
            let parsed = SpaceJSONParser.parseArchiveVideos(from: json, fallbackAuthor: "")
            let existing = Set(likedVideos.map(\.bvid))
            let fresh = parsed.items.filter { !existing.contains($0.bvid) }
            likedVideos.append(contentsOf: fresh)
            likedPage = next
            likedHasMore = parsed.hasMore && !fresh.isEmpty
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reloadCoinVideos() async {
        coinState = .loading
        coinPrivacyRestricted = false
        coinPage = 1
        do {
            let json = try await BiliAPI.spaceCoinVideos(mid: mid, page: 1)
            let parsed = SpaceJSONParser.parseArchiveVideos(from: json, fallbackAuthor: "")
            coinVideos = parsed.items
            coinHasMore = parsed.hasMore
            coinState = .loaded
        } catch {
            if SpaceJSONParser.isPrivacyRestrictedError(error) {
                coinVideos = []
                coinHasMore = false
                coinPrivacyRestricted = true
                coinState = .loaded
            } else {
                coinState = .failed(error.localizedDescription)
            }
        }
    }

    func loadMoreCoinVideos() async {
        guard coinState == .loaded, coinHasMore, !isLoadingMoreCoin else { return }
        isLoadingMoreCoin = true
        defer { isLoadingMoreCoin = false }
        let next = coinPage + 1
        do {
            let json = try await BiliAPI.spaceCoinVideos(mid: mid, page: next)
            let parsed = SpaceJSONParser.parseArchiveVideos(from: json, fallbackAuthor: "")
            let existing = Set(coinVideos.map(\.bvid))
            let fresh = parsed.items.filter { !existing.contains($0.bvid) }
            coinVideos.append(contentsOf: fresh)
            coinPage = next
            coinHasMore = parsed.hasMore && !fresh.isEmpty
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearError() {
        errorMessage = nil
    }
}

struct UserProfileView: View {
    let hidesTabBar: Bool

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(AuthStore.self) private var auth
    @State private var viewModel: UserSpaceViewModel
    @State private var showLogin = false
    @State private var spaceTab: SpaceTab = .videos
    @State private var reactionKind: SpaceReactionKind = .liked
    @State private var dynamicSearchDraft = ""
    @State private var signExpanded = false
    @State private var selectedLiveRoomID: Int64?
    @State private var selectedDetailPost: DynamicPost?
    @State private var repostTarget: DynamicPost?
    @State private var deleteDynamicTarget: DynamicPost?
    @State private var showBlockConfirm = false
    @State private var presentedError: String?
    @State private var toastMessage: String?

    init(mid: Int64, hidesTabBar: Bool = true) {
        self.hidesTabBar = hidesTabBar
        _viewModel = State(initialValue: UserSpaceViewModel(mid: mid))
    }

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var isSelf: Bool {
        auth.profile?.mid == viewModel.mid
    }

    private var isBlocked: Bool {
        !isSelf && BlocklistStore.shared.isBlocked(viewModel.mid)
    }

    private var spaceShareURL: URL {
        URL(string: "https://space.bilibili.com/\(viewModel.mid)") ?? URL(string: "https://www.bilibili.com")!
    }

    var body: some View {
        Group {
            if viewModel.state == .idle || viewModel.state.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let message = viewModel.state.errorMessage, viewModel.info == nil {
                ErrorStateView(message: message) {
                    await viewModel.reload()
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        UserSpaceHeroHeader(
                            info: viewModel.info,
                            ipLocation: viewModel.ipLocation,
                            mid: viewModel.mid,
                            following: viewModel.following,
                            follower: viewModel.follower,
                            videoTotal: viewModel.videoTotal,
                            isSelf: isSelf,
                            isFollowing: viewModel.isFollowing,
                            isTogglingFollow: viewModel.isTogglingFollow,
                            isLoggedIn: auth.isLoggedIn,
                            isRegular: isRegular,
                            signExpanded: $signExpanded,
                            onToggleFollow: { Task { await viewModel.toggleFollow() } },
                            onRequireLogin: { showLogin = true },
                            onOpenLive: { roomID in selectedLiveRoomID = roomID }
                        )

                        if isBlocked {
                            UserSpaceBlockedBanner(
                                isBusy: viewModel.isTogglingBlock,
                                isRegular: isRegular,
                                onUnblock: {
                                    Task {
                                        if await viewModel.unblockUser() {
                                            toastMessage = "已移出黑名单"
                                        }
                                    }
                                }
                            )
                        }

                        UserSpaceTabBar(
                            spaceTab: $spaceTab,
                            videoOrder: viewModel.videoOrder,
                            showsSortMenu: spaceTab == .videos && !viewModel.videos.isEmpty,
                            isRegular: isRegular,
                            onSelectOrder: { order in
                                Task { await viewModel.setVideoOrder(order) }
                            }
                        )

                        UserSpaceTabContent(
                            spaceTab: spaceTab,
                            reactionKind: $reactionKind,
                            dynamicSearchDraft: $dynamicSearchDraft,
                            viewModel: viewModel,
                            isRegular: isRegular,
                            isSelf: isSelf,
                            isLoggedIn: auth.isLoggedIn,
                            onAddWatchLater: { bvid in
                                Task { await addToWatchLater(bvid: bvid) }
                            },
                            onCopyBVID: { bvid in
                                UIPasteboard.general.string = bvid
                                toastMessage = "已复制 \(bvid)"
                            },
                            onOpenDynamicDetail: { selectedDetailPost = $0 },
                            onToggleDynamicLike: { post in
                                if auth.isLoggedIn {
                                    Task { await viewModel.toggleDynamicLike(post) }
                                } else {
                                    showLogin = true
                                }
                            },
                            onRepostDynamic: { post in
                                if auth.isLoggedIn {
                                    repostTarget = post
                                } else {
                                    showLogin = true
                                }
                            },
                            onRequestDeleteDynamic: { deleteDynamicTarget = $0 }
                        )
                        .readableColumn(maxWidth: AppMetrics.wideHeaderMaxWidth)
                    }
                }
                .background(Color(uiColor: .systemBackground))
                .scrollEdgeEffectStyle(.soft, for: .all)
                .refreshable {
                    await viewModel.reload()
                    switch spaceTab {
                    case .videos:
                        break
                    case .collections:
                        await viewModel.reloadCollections()
                    case .dynamics:
                        await viewModel.reloadDynamics()
                    case .articles:
                        await viewModel.reloadArticles()
                    case .favorites:
                        await viewModel.reloadFolders()
                    case .reactions:
                        if reactionKind == .liked {
                            await viewModel.reloadLikedVideos()
                        } else {
                            await viewModel.reloadCoinVideos()
                        }
                    }
                }
            }
        }
        .navigationTitle(viewModel.info?.name ?? "个人空间")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            if !isSelf {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        PrivateChatView(peerID: viewModel.mid, displayName: viewModel.info?.name)
                    } label: {
                        Label("发私信", systemImage: "bubble.left.and.bubble.right")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ShareLink(item: "\(viewModel.info?.name ?? "哔哩哔哩空间") - \(spaceShareURL.absoluteString)") {
                        Label("分享空间", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        UIPasteboard.general.string = "\(viewModel.mid)"
                        toastMessage = "已复制 UID \(viewModel.mid)"
                    } label: {
                        Label("复制 UID", systemImage: "doc.on.doc")
                    }

                    if !isSelf {
                        Divider()

                        if isBlocked {
                            Button {
                                Task {
                                    if await viewModel.unblockUser() {
                                        toastMessage = "已移出黑名单"
                                    }
                                }
                            } label: {
                                Label("移出黑名单", systemImage: "person.crop.circle.badge.checkmark")
                            }
                            .disabled(viewModel.isTogglingBlock)
                        } else {
                            Button(role: .destructive) {
                                if auth.isLoggedIn {
                                    showBlockConfirm = true
                                } else {
                                    showLogin = true
                                }
                            } label: {
                                Label("拉黑该 UP 主", systemImage: "hand.raised")
                            }
                            .disabled(viewModel.isTogglingBlock)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("空间更多操作")
            }
        }
        .navigationDestination(item: $selectedLiveRoomID) { roomID in
            LivePlayerView(roomId: roomID)
        }
        .navigationDestination(item: $selectedDetailPost) { post in
            DynamicDetailView(
                post: post,
                onDeleted: { deletedID in
                    viewModel.removeDynamic(id: deletedID)
                    toastMessage = "已删除动态"
                },
                onPostUpdated: { updated in
                    viewModel.updateDynamic(updated)
                }
            )
        }
        .task { await viewModel.loadIfNeeded() }
        .onChange(of: auth.isLoggedIn) { _, _ in
            Task { await viewModel.refreshFollowStatus() }
        }
        .sheet(isPresented: $showLogin) {
            LoginView()
        }
        .sheet(item: $repostTarget) { target in
            DynamicComposerSheet(repostTarget: target) {
                toastMessage = "已转发动态"
            }
        }
        .confirmationDialog(
            "确定要拉黑「\(viewModel.info?.name ?? "该 UP 主")」吗？",
            isPresented: $showBlockConfirm,
            titleVisibility: .visible
        ) {
            Button("加入黑名单", role: .destructive) {
                Task {
                    if await viewModel.blockUser() {
                        toastMessage = "已拉黑该 UP 主"
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("拉黑后将自动取消关注，并隐藏其动态与评论。")
        }
        .confirmationDialog(
            "确定要删除这条动态吗？",
            isPresented: Binding(
                get: { deleteDynamicTarget != nil },
                set: { if !$0 { deleteDynamicTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteDynamicTarget
        ) { target in
            Button("删除动态", role: .destructive) {
                deleteDynamicTarget = nil
                Task {
                    if await viewModel.deleteDynamic(target) {
                        toastMessage = "已删除动态"
                    }
                }
            }
            Button("取消", role: .cancel) {
                deleteDynamicTarget = nil
            }
        }
        .onChange(of: viewModel.errorMessage) { _, message in
            if let message {
                presentedError = message
            }
        }
        .onChange(of: presentedError) { _, message in
            if message == nil {
                viewModel.clearError()
            }
        }
        .toast($toastMessage)
        .errorAlert($presentedError)
    }

    private func addToWatchLater(bvid: String) async {
        do {
            try await BiliAPI.addWatchLater(bvid: bvid)
            toastMessage = "已加入稍后再看"
        } catch {
            toastMessage = "操作失败：\(error.localizedDescription)"
        }
    }
}

private struct UserSpaceBlockedBanner: View {
    let isBusy: Bool
    let isRegular: Bool
    let onUnblock: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text("已拉黑该用户")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            Button("移出黑名单", action: onUnblock)
                .font(.footnote.weight(.medium))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous)
        )
        .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
        .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
        .padding(.bottom, 12)
        .readableColumn(maxWidth: AppMetrics.wideHeaderMaxWidth)
    }
}

private struct UserSpaceHeroHeader: View {
    let info: SpaceInfoDTO?
    let ipLocation: String?
    let mid: Int64
    let following: Int
    let follower: Int
    let videoTotal: Int
    let isSelf: Bool
    let isFollowing: Bool
    let isTogglingFollow: Bool
    let isLoggedIn: Bool
    let isRegular: Bool
    @Binding var signExpanded: Bool
    let onToggleFollow: () -> Void
    let onRequireLogin: () -> Void
    let onOpenLive: (Int64) -> Void

    private var bannerHeight: CGFloat {
        isRegular ? 168 : 124
    }

    private var avatarSize: CGFloat {
        isRegular ? 84 : 74
    }

    var body: some View {
        let padding = AppMetrics.horizontalPadding(isRegular: isRegular)

        VStack(alignment: .leading, spacing: 0) {
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.24),
                    Color(uiColor: .secondarySystemBackground),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .frame(maxWidth: .infinity)
            .frame(height: bannerHeight)
            .overlay {
                if let bannerURL = info?.bannerURL {
                    RemoteImage(url: bannerURL, targetPixelWidth: 1200, showsPlaceholderBackground: false)
                }
            }
            .overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [
                        .clear,
                        Color(uiColor: .systemBackground).opacity(0.45),
                        Color(uiColor: .systemBackground),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 54)
            }
            .clipped()
            .backgroundExtensionEffect()

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .bottom, spacing: 12) {
                    UserSpaceAvatar(
                        face: info?.face,
                        size: avatarSize,
                        liveRoomID: info?.activeLiveRoomID,
                        onOpenLive: onOpenLive
                    )
                    .padding(3)
                    .background(Color(uiColor: .systemBackground), in: Circle())
                    .offset(y: -avatarSize * 0.36)
                    .padding(.bottom, -avatarSize * 0.36)

                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        if let roomID = info?.activeLiveRoomID {
                            Button {
                                onOpenLive(roomID)
                            } label: {
                                Label("直播中", systemImage: "dot.radiowaves.left.and.right")
                                    .font(.footnote.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .tint(.accentColor)
                        }

                        if !isSelf {
                            UserSpaceFollowButton(
                                isFollowing: isFollowing,
                                isBusy: isTogglingFollow,
                                isLoggedIn: isLoggedIn,
                                onToggleFollow: onToggleFollow,
                                onRequireLogin: onRequireLogin
                            )
                        }
                    }
                    .padding(.top, 8)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Text(info?.name ?? "用户")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if let level = info?.level?.value, level > 0 {
                            Text("LV\(level)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .fixedSize()
                        }

                        if let vip = info?.vipText {
                            Text(vip)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                                .lineLimit(1)
                        }
                    }

                    if let official = info?.officialTitle {
                        Label(official, systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if let sign = info?.sign?.trimmingCharacters(in: .whitespacesAndNewlines), !sign.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                signExpanded.toggle()
                            }
                        } label: {
                            Text(sign)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(signExpanded ? nil : 2)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }

                    if let ipLocation {
                        Label("IP属地：\(ipLocation)", systemImage: "location")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                HStack(spacing: 18) {
                    NavigationLink {
                        FollowingListView(mid: mid, kind: .followers)
                    } label: {
                        UserSpaceStatPill(value: Formatters.count(follower), label: "粉丝")
                    }
                    .buttonStyle(.plain)
                    NavigationLink {
                        FollowingListView(mid: mid)
                    } label: {
                        UserSpaceStatPill(value: Formatters.count(following), label: "关注")
                    }
                    .buttonStyle(.plain)
                    if videoTotal > 0 {
                        UserSpaceStatPill(value: Formatters.count(videoTotal), label: "投稿")
                    }
                    Spacer(minLength: 0)
                    Text(verbatim: "UID \(mid)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, padding)
            .padding(.bottom, 14)
            .readableColumn(maxWidth: AppMetrics.wideHeaderMaxWidth)
        }
    }
}

private struct UserSpaceStatPill: View {
    let value: String
    let label: LocalizedStringKey

    var body: some View {
        HStack(spacing: 4) {
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct UserSpaceAvatar: View {
    let face: String?
    let size: CGFloat
    let liveRoomID: Int64?
    let onOpenLive: (Int64) -> Void

    var body: some View {
        let avatar = ZStack(alignment: .bottom) {
            Group {
                if let face {
                    RemoteImage(url: BiliURL.image(face, thumbnailWidth: 160), targetPixelWidth: 160)
                } else {
                    Color(uiColor: .tertiarySystemFill)
                        .overlay {
                            Image(systemName: "person.fill")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(
                        liveRoomID != nil ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.08)),
                        lineWidth: liveRoomID != nil ? 2.5 : AppMetrics.hairline
                    )
            }

            if liveRoomID != nil {
                Text("LIVE")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor, in: Capsule())
                    .offset(y: 4)
            }
        }

        if let roomID = liveRoomID {
            Button {
                onOpenLive(roomID)
            } label: {
                avatar
            }
            .buttonStyle(.plain)
            .accessibilityLabel("进入直播间")
        } else {
            avatar
        }
    }
}

private struct UserSpaceFollowButton: View {
    let isFollowing: Bool
    let isBusy: Bool
    let isLoggedIn: Bool
    let onToggleFollow: () -> Void
    let onRequireLogin: () -> Void

    var body: some View {
        Button {
            if isLoggedIn { onToggleFollow() } else { onRequireLogin() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isFollowing ? "checkmark" : "plus")
                    .font(.caption.weight(.bold))
                    .contentTransition(.symbolEffect(.replace))
                Text(isFollowing ? "已关注" : "关注")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(isFollowing ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(
                isFollowing
                    ? AnyShapeStyle(Color(uiColor: .secondarySystemBackground))
                    : AnyShapeStyle(Color.accentColor),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        isFollowing ? Color.primary.opacity(0.1) : Color.clear,
                        lineWidth: AppMetrics.hairline
                    )
            }
            .animation(.snappy(duration: 0.28), value: isFollowing)
        }
        .buttonStyle(CardPressButtonStyle())
        .disabled(isBusy)
        .sensoryFeedback(.success, trigger: isFollowing)
    }
}

private struct UserSpaceTabBar: View {
    @Binding var spaceTab: SpaceTab
    let videoOrder: SpaceVideoOrder
    let showsSortMenu: Bool
    let isRegular: Bool
    let onSelectOrder: (SpaceVideoOrder) -> Void

    @Namespace private var tabNamespace

    var body: some View {
        let padding = AppMetrics.horizontalPadding(isRegular: isRegular)

        HStack(spacing: 10) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(SpaceTab.allCases) { item in
                        let isSelected = spaceTab == item
                        Button {
                            withAnimation(.snappy(duration: 0.24)) {
                                spaceTab = item
                            }
                        } label: {
                            Text(item.rawValue)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(Color(uiColor: .secondarySystemBackground))
                                            .overlay {
                                                Capsule()
                                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppMetrics.hairline)
                                            }
                                            .matchedGeometryEffect(id: "space-tab-pill", in: tabNamespace)
                                    }
                                }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .contentMargins(.leading, padding, for: .scrollContent)
            .contentMargins(.trailing, showsSortMenu ? 4 : padding, for: .scrollContent)

            if showsSortMenu {
                Menu {
                    ForEach(SpaceVideoOrder.allCases, id: \.self) { order in
                        Button {
                            onSelectOrder(order)
                        } label: {
                            if order == videoOrder {
                                Label(order.rawValue, systemImage: "checkmark")
                            } else {
                                Text(order.rawValue)
                            }
                        }
                    }
                } label: {
                    Label(videoOrder.rawValue, systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(videoOrder == .pubdate ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                        .overlay {
                            Capsule()
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppMetrics.hairline)
                        }
                }
                .buttonStyle(.plain)
                .fixedSize()
                .padding(.trailing, padding)
            }
        }
        .readableColumn(maxWidth: AppMetrics.wideHeaderMaxWidth)
        .sensoryFeedback(.selection, trigger: spaceTab)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}

private struct UserSpaceTabContent: View {
    let spaceTab: SpaceTab
    @Binding var reactionKind: SpaceReactionKind
    @Binding var dynamicSearchDraft: String
    let viewModel: UserSpaceViewModel
    let isRegular: Bool
    let isSelf: Bool
    let isLoggedIn: Bool
    let onAddWatchLater: (String) -> Void
    let onCopyBVID: (String) -> Void
    let onOpenDynamicDetail: (DynamicPost) -> Void
    let onToggleDynamicLike: (DynamicPost) -> Void
    let onRepostDynamic: (DynamicPost) -> Void
    let onRequestDeleteDynamic: (DynamicPost) -> Void

    var body: some View {
        switch spaceTab {
        case .videos:
            UserSpaceVideosSection(
                viewModel: viewModel,
                isRegular: isRegular,
                isLoggedIn: isLoggedIn,
                onAddWatchLater: onAddWatchLater,
                onCopyBVID: onCopyBVID
            )
        case .collections:
            UserSpaceCollectionsSection(
                viewModel: viewModel,
                isRegular: isRegular
            )
        case .dynamics:
            UserSpaceDynamicsSection(
                viewModel: viewModel,
                searchDraft: $dynamicSearchDraft,
                isRegular: isRegular,
                isSelf: isSelf,
                onOpenDetail: onOpenDynamicDetail,
                onToggleLike: onToggleDynamicLike,
                onRepost: onRepostDynamic,
                onRequestDelete: onRequestDeleteDynamic
            )
        case .articles:
            UserSpaceArticlesSection(
                viewModel: viewModel,
                isRegular: isRegular
            )
        case .favorites:
            UserSpaceFavoritesSection(
                viewModel: viewModel,
                isRegular: isRegular,
                isSelf: isSelf
            )
        case .reactions:
            UserSpaceReactionsSection(
                viewModel: viewModel,
                reactionKind: $reactionKind,
                isRegular: isRegular,
                isLoggedIn: isLoggedIn,
                onAddWatchLater: onAddWatchLater,
                onCopyBVID: onCopyBVID
            )
        }
    }
}

private struct UserSpaceVideosSection: View {
    let viewModel: UserSpaceViewModel
    let isRegular: Bool
    let isLoggedIn: Bool
    let onAddWatchLater: (String) -> Void
    let onCopyBVID: (String) -> Void

    var body: some View {
        if viewModel.isReloadingVideos && viewModel.videos.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
        } else if let videosError = viewModel.videosError, viewModel.videos.isEmpty {
            ContentUnavailableView {
                Label("投稿加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(videosError)
            } actions: {
                Button("重试") {
                    Task { await viewModel.reload() }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 28)
        } else if viewModel.videos.isEmpty {
            ContentUnavailableView("暂无投稿视频", systemImage: "film")
                .padding(.top, 28)
        } else {
            SpaceVideoGrid(
                videos: viewModel.videos,
                isRegular: isRegular,
                isLoggedIn: isLoggedIn,
                dimmed: viewModel.isReloadingVideos,
                isLoadingMore: viewModel.isLoadingMore,
                onAddWatchLater: onAddWatchLater,
                onCopyBVID: onCopyBVID,
                onReachedEnd: { Task { await viewModel.loadMore() } }
            )
        }
    }
}

private struct SpaceVideoGrid: View {
    let videos: [VideoCard]
    let isRegular: Bool
    let isLoggedIn: Bool
    var dimmed: Bool = false
    let isLoadingMore: Bool
    let onAddWatchLater: (String) -> Void
    let onCopyBVID: (String) -> Void
    let onReachedEnd: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            LazyVGrid(
                columns: AppMetrics.videoGridColumns(isRegular: isRegular),
                spacing: isRegular ? 20 : 18
            ) {
                ForEach(videos) { video in
                    VideoLink(video: video) {
                        GridVideoCard(video: video)
                    }
                    .buttonStyle(CardPressButtonStyle())
                    .contextMenu {
                        if isLoggedIn {
                            Button {
                                onAddWatchLater(video.bvid)
                            } label: {
                                Label("稍后再看", systemImage: "clock")
                            }
                        }
                        if let shareURL = URL(string: "https://www.bilibili.com/video/\(video.bvid)") {
                            ShareLink(item: "\(video.title) - \(shareURL.absoluteString)") {
                                Label("分享视频", systemImage: "square.and.arrow.up")
                            }
                        }
                        Button {
                            onCopyBVID(video.bvid)
                        } label: {
                            Label("复制 BV 号", systemImage: "doc.on.doc")
                        }
                    } preview: {
                        VideoContextPreview(video: video)
                    }
                    .onAppear {
                        if video.bvid == videos.last?.bvid {
                            onReachedEnd()
                        }
                    }
                }
            }
            .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
            .padding(.top, 14)
            .padding(.bottom, 24)
            .opacity(dimmed ? 0.55 : 1)

            if isLoadingMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        }
    }
}

private struct UserSpaceCollectionsSection: View {
    let viewModel: UserSpaceViewModel
    let isRegular: Bool

    var body: some View {
        Group {
            if case .failed(let msg) = viewModel.collectionsState, viewModel.collections.isEmpty {
                ErrorStateView(message: msg) { await viewModel.reloadCollections() }
                    .padding(.top, 28)
            } else if viewModel.collections.isEmpty {
                if viewModel.collectionsState == .idle || viewModel.collectionsState.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else {
                    ContentUnavailableView("暂无合集与列表", systemImage: "square.stack.3d.up")
                        .padding(.top, 28)
                }
            } else {
                LazyVGrid(
                    columns: isRegular
                        ? [GridItem(.adaptive(minimum: 280, maximum: 420), spacing: 14)]
                        : [GridItem(.flexible())],
                    spacing: 12
                ) {
                    ForEach(viewModel.collections) { item in
                        NavigationLink {
                            SpaceCollectionDetailView(
                                mid: viewModel.mid,
                                authorName: viewModel.info?.name ?? "",
                                collection: item
                            )
                        } label: {
                            UserSpaceCollectionRow(item: item)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if item.id == viewModel.collections.last?.id {
                                Task { await viewModel.loadMoreCollections() }
                            }
                        }
                    }
                }
                .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                .padding(.top, 14)
                .padding(.bottom, 24)

                if viewModel.isLoadingMoreCollections {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
            }
        }
        .task { await viewModel.loadCollectionsIfNeeded() }
    }
}

private struct UserSpaceCollectionRow: View {
    let item: SpaceCollectionItem

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Color(uiColor: .tertiarySystemFill)
                    .frame(width: 112, height: 68)
                    .overlay {
                        if let coverURL = item.coverURL {
                            RemoteImage(url: coverURL, targetPixelWidth: 320)
                        } else {
                            Image(systemName: "square.stack.3d.up.fill")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                    .hairlineBorder(cornerRadius: AppMetrics.compactRadius)

                Text(item.kind.badgeTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .padding(4)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !item.description.isEmpty {
                    Text(item.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text("\(item.total) 个视频")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentCard(cornerRadius: AppMetrics.cardRadius, padding: 12)
        .hoverEffect(.highlight)
    }
}

@MainActor
@Observable
private final class SpaceCollectionDetailViewModel {
    let mid: Int64
    let authorName: String
    let collection: SpaceCollectionItem

    private(set) var videos: [VideoCard] = []
    private(set) var state: LoadState = .idle
    private(set) var ascending = false
    private(set) var hasMore = false
    private(set) var isLoadingMore = false
    private(set) var errorMessage: String?

    private var page = 1

    init(mid: Int64, authorName: String, collection: SpaceCollectionItem) {
        self.mid = mid
        self.authorName = authorName
        self.collection = collection
    }

    func loadIfNeeded() async {
        guard state == .idle else { return }
        await reload()
    }

    func setAscending(_ value: Bool) async {
        guard value != ascending else { return }
        ascending = value
        await reload()
    }

    func reload() async {
        state = .loading
        page = 1
        do {
            let json = try await fetchPage(1)
            let parsed = SpaceJSONParser.parseArchiveVideos(from: json, fallbackAuthor: authorName)
            videos = parsed.items
            hasMore = parsed.hasMore
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func loadMore() async {
        guard state == .loaded, hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let next = page + 1
        do {
            let json = try await fetchPage(next)
            let parsed = SpaceJSONParser.parseArchiveVideos(from: json, fallbackAuthor: authorName)
            let existing = Set(videos.map(\.bvid))
            let fresh = parsed.items.filter { !existing.contains($0.bvid) }
            videos.append(contentsOf: fresh)
            page = next
            hasMore = parsed.hasMore && !fresh.isEmpty
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearError() {
        errorMessage = nil
    }

    private func fetchPage(_ page: Int) async throws -> SpaceJSON {
        switch collection.kind {
        case .season:
            return try await BiliAPI.spaceSeasonArchives(
                mid: mid,
                id: collection.rawID,
                page: page,
                ascending: ascending
            )
        case .series:
            return try await BiliAPI.spaceSeriesArchives(
                mid: mid,
                id: collection.rawID,
                page: page,
                ascending: ascending
            )
        }
    }
}

struct SpaceCollectionDetailView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(AuthStore.self) private var auth
    @State private var viewModel: SpaceCollectionDetailViewModel
    @State private var toastMessage: String?
    @State private var presentedError: String?

    init(mid: Int64, authorName: String, collection: SpaceCollectionItem) {
        _viewModel = State(initialValue: SpaceCollectionDetailViewModel(
            mid: mid,
            authorName: authorName,
            collection: collection
        ))
    }

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        Group {
            if case .failed(let message) = viewModel.state, viewModel.videos.isEmpty {
                ErrorStateView(message: message) { await viewModel.reload() }
            } else if viewModel.videos.isEmpty {
                if viewModel.state == .loaded {
                    ContentUnavailableView("暂无视频", systemImage: "film")
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !viewModel.collection.description.isEmpty {
                            Text(viewModel.collection.description)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                                .padding(.top, 12)
                        }

                        SpaceVideoGrid(
                            videos: viewModel.videos,
                            isRegular: isRegular,
                            isLoggedIn: auth.isLoggedIn,
                            isLoadingMore: viewModel.isLoadingMore,
                            onAddWatchLater: { bvid in
                                Task { await addWatchLater(bvid: bvid) }
                            },
                            onCopyBVID: { bvid in
                                UIPasteboard.general.string = bvid
                                toastMessage = "已复制 \(bvid)"
                            },
                            onReachedEnd: { Task { await viewModel.loadMore() } }
                        )
                    }
                    .readableColumn(maxWidth: AppMetrics.wideHeaderMaxWidth)
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
                .refreshable { await viewModel.reload() }
            }
        }
        .navigationTitle(viewModel.collection.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await viewModel.setAscending(false) }
                    } label: {
                        if !viewModel.ascending {
                            Label("默认倒序", systemImage: "checkmark")
                        } else {
                            Text("默认倒序")
                        }
                    }
                    Button {
                        Task { await viewModel.setAscending(true) }
                    } label: {
                        if viewModel.ascending {
                            Label("按时间正序", systemImage: "checkmark")
                        } else {
                            Text("按时间正序")
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("排序方式")
            }
        }
        .task { await viewModel.loadIfNeeded() }
        .onChange(of: viewModel.errorMessage) { _, message in
            if let message { presentedError = message }
        }
        .onChange(of: presentedError) { _, message in
            if message == nil { viewModel.clearError() }
        }
        .toast($toastMessage)
        .errorAlert($presentedError)
    }

    private func addWatchLater(bvid: String) async {
        do {
            try await BiliAPI.addWatchLater(bvid: bvid)
            toastMessage = "已加入稍后再看"
        } catch {
            toastMessage = "操作失败：\(error.localizedDescription)"
        }
    }
}

private struct UserSpaceDynamicsSection: View {
    let viewModel: UserSpaceViewModel
    @Binding var searchDraft: String
    let isRegular: Bool
    let isSelf: Bool
    let onOpenDetail: (DynamicPost) -> Void
    let onToggleLike: (DynamicPost) -> Void
    let onRepost: (DynamicPost) -> Void
    let onRequestDelete: (DynamicPost) -> Void

    var body: some View {
        let padding = AppMetrics.horizontalPadding(isRegular: isRegular)

        VStack(alignment: .leading, spacing: 12) {
            UserSpaceDynamicSearchBar(
                text: $searchDraft,
                activeKeyword: viewModel.activeDynamicKeyword,
                onSubmit: {
                    let query = searchDraft
                    Task { await viewModel.searchDynamics(keyword: query) }
                },
                onClear: {
                    searchDraft = ""
                    Task { await viewModel.searchDynamics(keyword: "") }
                }
            )
            .padding(.horizontal, padding)
            .padding(.top, 12)

            if case .failed(let msg) = viewModel.dynamicsState, viewModel.dynamics.isEmpty {
                ErrorStateView(message: msg) { await viewModel.reloadDynamics() }
                    .padding(.top, 20)
            } else if viewModel.dynamics.isEmpty {
                if viewModel.dynamicsState == .idle || viewModel.dynamicsState.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else if !viewModel.activeDynamicKeyword.isEmpty {
                    ContentUnavailableView.search(text: viewModel.activeDynamicKeyword)
                        .padding(.top, 20)
                } else {
                    ContentUnavailableView("暂无动态", systemImage: "rectangle.stack")
                        .padding(.top, 20)
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(viewModel.dynamics) { post in
                        DynamicPostRow(
                            post: post,
                            canDelete: isSelf,
                            onOpenDetail: onOpenDetail,
                            onToggleLike: onToggleLike,
                            onRepost: onRepost,
                            onRequestDelete: onRequestDelete,
                            allowsAuthorNavigation: false,
                            showsVideoAuthor: false
                        )
                        .contentCard(padding: 14)
                        .onAppear {
                            if post.id == viewModel.dynamics.last?.id, viewModel.dynamicsLoadMoreError == nil {
                                Task { await viewModel.loadMoreDynamics() }
                            }
                        }
                    }

                    if viewModel.isLoadingMoreDynamics {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    } else if let error = viewModel.dynamicsLoadMoreError {
                        VStack(spacing: 8) {
                            Text(error).font(.caption).foregroundStyle(.secondary)
                            Button("重试加载") { Task { await viewModel.loadMoreDynamics() } }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                }
                .padding(.horizontal, padding)
                .padding(.bottom, 24)
            }
        }
        .task { await viewModel.loadDynamicsIfNeeded() }
    }
}

private struct UserSpaceDynamicSearchBar: View {
    @Binding var text: String
    let activeKeyword: String
    let onSubmit: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.footnote)
                .foregroundStyle(.secondary)

            TextField("搜索该 UP 主的动态", text: $text)
                .font(.subheadline)
                .submitLabel(.search)
                .onSubmit(onSubmit)

            if !text.isEmpty || !activeKeyword.isEmpty {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除动态搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous)
        )
        .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
    }
}

private struct UserSpaceArticlesSection: View {
    let viewModel: UserSpaceViewModel
    let isRegular: Bool

    var body: some View {
        Group {
            if case .failed(let msg) = viewModel.articlesState, viewModel.articles.isEmpty {
                ErrorStateView(message: msg) { await viewModel.reloadArticles() }
                    .padding(.top, 28)
            } else if viewModel.articles.isEmpty {
                if viewModel.articlesState == .idle || viewModel.articlesState.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else {
                    ContentUnavailableView("暂无专栏文章", systemImage: "doc.richtext")
                        .padding(.top, 28)
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(viewModel.articles) { article in
                        NavigationLink {
                            ArticleReaderView(
                                opusID: article.opusID,
                                cvid: article.cvid,
                                initialTitle: article.title
                            )
                        } label: {
                            UserSpaceArticleRow(article: article)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if article.id == viewModel.articles.last?.id {
                                Task { await viewModel.loadMoreArticles() }
                            }
                        }
                    }

                    if viewModel.isLoadingMoreArticles {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                }
                .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
        }
        .task { await viewModel.loadArticlesIfNeeded() }
    }
}

private struct UserSpaceArticleRow: View {
    let article: SpaceArticleItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(article.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !article.summary.isEmpty {
                    Text(article.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                HStack(spacing: 8) {
                    if !article.statText.isEmpty {
                        Text(article.statText)
                    }
                    if !article.pubTimeText.isEmpty {
                        Text(article.pubTimeText)
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let coverURL = article.coverURL {
                RemoteImage(url: coverURL, targetPixelWidth: 320)
                    .frame(width: 100, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                    .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
            }
        }
        .contentCard(cornerRadius: AppMetrics.cardRadius, padding: 12)
        .hoverEffect(.highlight)
    }
}

private struct UserSpaceFavoritesSection: View {
    let viewModel: UserSpaceViewModel
    let isRegular: Bool
    let isSelf: Bool

    var body: some View {
        Group {
            if case .failed(let msg) = viewModel.foldersState, viewModel.folders.isEmpty {
                ErrorStateView(message: msg) { await viewModel.reloadFolders() }
                    .padding(.top, 28)
            } else if viewModel.folders.isEmpty {
                if viewModel.foldersState == .idle || viewModel.foldersState.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else {
                    ContentUnavailableView("暂无公开收藏夹", systemImage: "star")
                        .padding(.top, 28)
                }
            } else {
                LazyVGrid(
                    columns: isRegular
                        ? [GridItem(.adaptive(minimum: 260, maximum: 380), spacing: 14)]
                        : [GridItem(.flexible())],
                    spacing: 10
                ) {
                    ForEach(viewModel.folders) { folder in
                        NavigationLink {
                            FavoriteDetailView(folder: folder, allowsRemove: isSelf)
                        } label: {
                            UserSpaceFolderRow(folder: folder, showsPrivacy: isSelf)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
        }
        .task { await viewModel.loadFoldersIfNeeded() }
    }
}

private struct UserSpaceFolderRow: View {
    let folder: FavoriteFolder
    let showsPrivacy: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.body)
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(
                    Color.accentColor.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(folder.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if showsPrivacy && folder.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("\(folder.mediaCount) 个内容")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentCard(cornerRadius: AppMetrics.cardRadius, padding: 12)
        .hoverEffect(.highlight)
    }
}

private struct UserSpaceReactionsSection: View {
    let viewModel: UserSpaceViewModel
    @Binding var reactionKind: SpaceReactionKind
    let isRegular: Bool
    let isLoggedIn: Bool
    let onAddWatchLater: (String) -> Void
    let onCopyBVID: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("互动类型", selection: $reactionKind) {
                    ForEach(SpaceReactionKind.allCases, id: \.self) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
            .padding(.top, 12)

            if reactionKind == .liked {
                UserSpaceReactionList(
                    videos: viewModel.likedVideos,
                    state: viewModel.likedState,
                    isPrivacyRestricted: viewModel.likedPrivacyRestricted,
                    isLoadingMore: viewModel.isLoadingMoreLiked,
                    emptyTitle: "暂无公开的赞过视频",
                    privacyTitle: "未公开赞过的视频",
                    emptySymbol: "hand.thumbsup",
                    isRegular: isRegular,
                    isLoggedIn: isLoggedIn,
                    onReload: { await viewModel.reloadLikedVideos() },
                    onLoadMore: { Task { await viewModel.loadMoreLikedVideos() } },
                    onAddWatchLater: onAddWatchLater,
                    onCopyBVID: onCopyBVID
                )
            } else {
                UserSpaceReactionList(
                    videos: viewModel.coinVideos,
                    state: viewModel.coinState,
                    isPrivacyRestricted: viewModel.coinPrivacyRestricted,
                    isLoadingMore: viewModel.isLoadingMoreCoin,
                    emptyTitle: "暂无公开的投币视频",
                    privacyTitle: "未公开投币的视频",
                    emptySymbol: "bitcoinsign.circle",
                    isRegular: isRegular,
                    isLoggedIn: isLoggedIn,
                    onReload: { await viewModel.reloadCoinVideos() },
                    onLoadMore: { Task { await viewModel.loadMoreCoinVideos() } },
                    onAddWatchLater: onAddWatchLater,
                    onCopyBVID: onCopyBVID
                )
            }
        }
        .task(id: reactionKind) {
            await viewModel.loadReactionsIfNeeded(kind: reactionKind)
        }
    }
}

private struct UserSpaceReactionList: View {
    let videos: [VideoCard]
    let state: LoadState
    let isPrivacyRestricted: Bool
    let isLoadingMore: Bool
    let emptyTitle: LocalizedStringKey
    let privacyTitle: LocalizedStringKey
    let emptySymbol: String
    let isRegular: Bool
    let isLoggedIn: Bool
    let onReload: () async -> Void
    let onLoadMore: () -> Void
    let onAddWatchLater: (String) -> Void
    let onCopyBVID: (String) -> Void

    var body: some View {
        if case .failed(let msg) = state, videos.isEmpty {
            ErrorStateView(message: msg, retry: onReload)
                .padding(.top, 24)
        } else if isPrivacyRestricted {
            ContentUnavailableView {
                Label(privacyTitle, systemImage: "lock.fill")
            } description: {
                Text("由于 UP 主隐私设置，暂无法查看")
            }
            .padding(.top, 24)
        } else if videos.isEmpty {
            if state == .idle || state.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
            } else {
                ContentUnavailableView(emptyTitle, systemImage: emptySymbol)
                    .padding(.top, 24)
            }
        } else {
            SpaceVideoGrid(
                videos: videos,
                isRegular: isRegular,
                isLoggedIn: isLoggedIn,
                isLoadingMore: isLoadingMore,
                onAddWatchLater: onAddWatchLater,
                onCopyBVID: onCopyBVID,
                onReachedEnd: onLoadMore
            )
        }
    }
}
