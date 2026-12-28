import CryptoKit
import Foundation

struct RequestSigningConfig: Sendable {
    struct Credentials: Sendable {
        let key: String
        let secret: String
    }

    static let current = RequestSigningConfig(info: Bundle.main.infoDictionary ?? [:])

    let recommend: Credentials?
    let shop: Credentials?
    let ticketKey: String?

    init(info: [String: Any]) {
        func value(_ key: String) -> String? {
            guard let raw = info[key] as? String else { return nil }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !text.contains("$("), !text.contains("${"),
                  !text.contains(where: \.isWhitespace) else { return nil }
            return text
        }

        func credentials(_ prefix: String) -> Credentials? {
            guard let key = value(prefix + "_KEY"), let secret = value(prefix + "_SECRET") else { return nil }
            return Credentials(key: key, secret: secret)
        }

        recommend = credentials("TEREBI_RECOMMEND")
        shop = credentials("TEREBI_SHOP")
        ticketKey = value("TEREBI_TICKET_KEY")
    }
}

private struct AppFeedResponseDTO: Decodable {
    let items: [AppFeedItemDTO]?
}

private struct AppFeedItemDTO: Decodable {
    let cardGoto: String?
    let goto: String?
    let param: String?
    let bvid: String?
    let idx: Int64?
    let trackId: String?
    let title: String?
    let cover: String?
    let coverLeftText1: String?
    let coverLeftText2: String?
    let coverRightText: String?
    let args: ArgsDTO?
    let playerArgs: PlayerArgsDTO?

    enum CodingKeys: String, CodingKey {
        case goto, param, bvid, idx, title, cover, args
        case cardGoto = "card_goto"
        case trackId = "track_id"
        case coverLeftText1 = "cover_left_text_1"
        case coverLeftText2 = "cover_left_text_2"
        case coverRightText = "cover_right_text"
        case playerArgs = "player_args"
    }

    struct ArgsDTO: Decodable {
        let upId: FlexibleInt?
        let upName: String?
        let aid: FlexibleInt?

        enum CodingKeys: String, CodingKey {
            case upId = "up_id"
            case upName = "up_name"
            case aid
        }
    }

    struct PlayerArgsDTO: Decodable {
        let aid: FlexibleInt?
        let duration: FlexibleInt?
    }

    var card: VideoCard? {
        guard cardGoto == "av" || goto == "av",
              let title, !title.isEmpty
        else {
            return nil
        }

        let numericAid: Int64? = {
            if let param, let value = Int64(param), value > 0 { return value }
            if let value = playerArgs?.aid?.value, value > 0 { return Int64(value) }
            if let value = args?.aid?.value, value > 0 { return Int64(value) }
            return nil
        }()

        let resolvedBVID: String? = {
            if let bvid, !bvid.isEmpty { return bvid }
            if let numericAid, numericAid > 0 {
                return BiliLinkParser.avToBV(UInt64(numericAid))
            }
            return nil
        }()

        guard let resolvedBVID, !resolvedBVID.isEmpty else { return nil }

        let duration = playerArgs?.duration?.value ?? SpaceArchiveItemDTO.parseLength(coverRightText)
        let resolvedOwnerMid: Int64? = args?.upId.flatMap { value in
            value.value > 0 ? Int64(value.value) : nil
        }
        return VideoCard(
            bvid: resolvedBVID,
            title: title,
            coverURL: BiliURL.image(cover, thumbnailWidth: 640),
            duration: duration,
            ownerName: args?.upName ?? "",
            ownerFaceURL: nil,
            views: Self.parseCount(coverLeftText1),
            danmakus: Self.parseCount(coverLeftText2),
            aid: numericAid,
            ownerMid: resolvedOwnerMid,
            dislikeTrackID: trackId,
            dislikeGoto: goto ?? cardGoto
        )
    }

    private static func parseCount(_ raw: String?) -> Int {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return 0
        }
        if text.hasSuffix("亿"), let value = Double(text.dropLast()) {
            return Int(exactly: (value * 100_000_000).rounded(.towardZero)) ?? 0
        }
        if text.hasSuffix("万"), let value = Double(text.dropLast()) {
            return Int(exactly: (value * 10_000).rounded(.towardZero)) ?? 0
        }
        return Int(text.filter(\.isNumber)) ?? 0
    }
}

enum BiliAPI {
    static let recommendPageSize = 20
    static let popularPageSize = 20

    static func recommend(freshIdx: Int) async throws -> [VideoCard] {
        let query = await WBISigner.shared.sign([
            "version": "1",
            "feed_version": "V8",
            "homepage_ver": "1",
            "ps": "\(recommendPageSize)",
            "fresh_idx": "\(freshIdx)",
            "brush": "\(freshIdx)",
            "fresh_type": "4",
        ])
        let feed: RecommendFeedDTO = try await HTTPClient.shared.get(
            "/x/web-interface/wbi/index/top/feed/rcmd",
            query: query
        )
        return (feed.item ?? [])
            .filter { $0.goto == "av" }
            .compactMap(\.card)
    }

    static func appRecommend(idx: Int64, pull: Bool) async throws -> (items: [VideoCard], nextIdx: Int64) {
        guard let credentials = RequestSigningConfig.current.recommend else {
            throw APIError.server(code: -1, message: "未配置 App 推荐流")
        }
        var params: [String: String] = [
            "appkey": credentials.key,
            "build": "8430300",
            "c_locale": "zh_CN",
            "channel": "master",
            "column": "4",
            "device": "phone",
            "flush": pull ? "0" : "5",
            "fnval": "4048",
            "fnver": "0",
            "force_host": "0",
            "fourk": "1",
            "idx": "\(idx)",
            "login_event": pull ? "2" : "1",
            "mobi_app": "android",
            "network": "wifi",
            "open_event": pull ? "cold" : "",
            "platform": "android",
            "pull": pull ? "true" : "false",
            "qn": "80",
            "s_locale": "zh_CN",
            "ts": "\(Int(Date().timeIntervalSince1970))",
        ]
        let unsigned = QueryEncoder.encode(params)
        let digest = Insecure.MD5.hash(data: Data((unsigned + credentials.secret).utf8))
        params["sign"] = digest.map { String(format: "%02x", $0) }.joined()

        let headers = [
            "User-Agent": "Mozilla/5.0 BiliDroid/8.43.0 (bbcallen@gmail.com) os/android model/android mobi_app/android build/8430300 channel/master innerVer/8430300 osVer/15 network/2",
            "bili-http-engine": "cronet",
        ]
        let response: AppFeedResponseDTO = try await HTTPClient.shared.get(
            "/x/v2/feed/index",
            query: QueryEncoder.encode(params),
            base: "https://app.bilibili.com",
            headers: headers
        )
        let rawItems = response.items ?? []
        let cards = rawItems.compactMap(\.card)
        let indices = rawItems.compactMap(\.idx)
        let nextIdx = pull ? (indices.max() ?? idx) : (indices.min() ?? idx)
        return (cards, nextIdx)
    }

    static func popular(page: Int) async throws -> (items: [VideoCard], hasMore: Bool) {
        let query = QueryEncoder.encode([
            "ps": "\(popularPageSize)",
            "pn": "\(page)",
        ])
        let feed: PopularFeedDTO = try await HTTPClient.shared.get(
            "/x/web-interface/popular",
            query: query
        )
        let items = (feed.list ?? []).compactMap(\.card)
        return (items, !(feed.noMore ?? false))
    }

    static func detail(bvid: String) async throws -> VideoDetail {
        try await HTTPClient.shared.get(
            "/x/web-interface/view",
            query: QueryEncoder.encode(["bvid": bvid])
        )
    }

    static func playURL(
        bvid: String,
        cid: Int64,
        qn: Int = 80,
        fnval: Int = 1,
        platform: String? = nil
    ) async throws -> PlayURL {
        var params: [String: String] = [
            "bvid": bvid,
            "cid": "\(cid)",
            "qn": "\(qn)",
            "fnval": "\(fnval)",
            "fnver": "0",
            "fourk": "1",
            "gaia_source": "pre-load",
            "isGaiaAvoided": "true",
            "web_location": "1315873",
            "dm_img_list": "[]",
            "dm_img_str": Self.randomBase64(minLength: 16, maxLength: 64),
            "dm_cover_img_str": Self.randomBase64(minLength: 32, maxLength: 128),
            "dm_img_inter": "{\"ds\":[],\"wh\":[0,0,0],\"of\":[0,0,0]}",
        ]
        if let platform {
            params["platform"] = platform
            params["high_quality"] = "1"
        }
        await AuthStore.shared.waitForSessionCookie()
        return try await HTTPClient.shared.getPlayURL(params: params)
    }

    private static func randomBase64(minLength: Int, maxLength: Int) -> String {
        let count = Int.random(in: minLength...maxLength)
        let bytes = (0..<count).map { _ in UInt8.random(in: 0x26...0x7E) }
        let encoded = Data(bytes).base64EncodedString()
        return String(encoded.dropLast(2))
    }

    static func related(bvid: String) async throws -> [VideoCard] {
        let items: [VideoItemDTO] = try await HTTPClient.shared.get(
            "/x/web-interface/archive/related",
            query: QueryEncoder.encode(["bvid": bvid])
        )
        return items.compactMap(\.card)
    }

    static func ranking() async throws -> [VideoCard] {
        let query = await WBISigner.shared.sign(["rid": "0", "type": "all"])
        let data: RankingFeedDTO = try await HTTPClient.shared.get(
            "/x/web-interface/ranking/v2",
            query: query
        )
        return (data.list ?? []).compactMap(\.card)
    }

    static func searchVideos(
        keyword: String,
        page: Int,
        pageSize: Int = 20,
        order: String = "totalrank",
        duration: Int = 0
    ) async throws -> SearchPage {
        let query = await WBISigner.shared.sign([
            "search_type": "video",
            "keyword": keyword,
            "page": "\(page)",
            "page_size": "\(pageSize)",
            "order": order,
            "duration": "\(duration)",
            "tids": "0",
            "platform": "pc",
            "web_location": "1430654",
        ])
        let data: SearchResultDTO = try await HTTPClient.shared.get(
            "/x/web-interface/wbi/search/type",
            query: query
        )
        let items = (data.result ?? [])
            .filter { $0.type == "video" }
            .compactMap(\.card)
        let currentPage = data.page ?? page
        let totalPages = data.numPages ?? 0
        return SearchPage(items: items, page: currentPage, hasMore: currentPage < totalPages)
    }

    static func hotSearchKeywords() async throws -> [String] {
        try await hotSearchItems().map(\.keyword)
    }

    static func hotSearchItems() async throws -> [HotSearchItem] {
        struct TrendItem: Decodable {
            let keyword: String?
            let showName: String?
            let icon: String?

            enum CodingKeys: String, CodingKey {
                case keyword, icon
                case showName = "show_name"
            }
        }
        struct Trending: Decodable {
            let list: [TrendItem]?
        }
        struct SquareData: Decodable {
            let trending: Trending?
        }

        let data: SquareData = try await HTTPClient.shared.get(
            "/x/web-interface/search/square",
            query: QueryEncoder.encode(["limit": "10"])
        )
        var seen = Set<String>()
        return (data.trending?.list ?? []).compactMap { item in
            guard let keyword = item.keyword, !keyword.isEmpty, seen.insert(keyword).inserted else {
                return nil
            }
            let display = (item.showName?.isEmpty == false ? item.showName : nil) ?? keyword
            return HotSearchItem(
                keyword: keyword,
                showName: display,
                iconURL: BiliURL.image(item.icon, thumbnailWidth: 64)
            )
        }
    }

    static func searchDefaultPrompt() async -> String? {
        struct DefaultSearchDTO: Decodable {
            let showName: String?
            enum CodingKeys: String, CodingKey {
                case showName = "show_name"
            }
        }
        let query = await WBISigner.shared.sign([:])
        guard let dto: DefaultSearchDTO = try? await HTTPClient.shared.get(
            "/x/web-interface/wbi/search/default",
            query: query
        ), let show = dto.showName?.trimmingCharacters(in: .whitespacesAndNewlines), !show.isEmpty else {
            return nil
        }
        return show
    }

    static func collectedFolders(mid: Int64, page: Int = 1, pageSize: Int = 20) async throws -> (items: [CollectedFolder], hasMore: Bool) {
        struct Resp: Decodable {
            let list: [ItemDTO]?
            let hasMore: Bool?

            enum CodingKeys: String, CodingKey {
                case list
                case hasMore = "has_more"
            }

            struct ItemDTO: Decodable {
                let id: Int64
                let title: String
                let cover: String?
                let mediaCount: Int?
                let type: Int?
                let upper: OwnerDTO?

                enum CodingKeys: String, CodingKey {
                    case id, title, cover, type, upper
                    case mediaCount = "media_count"
                }
            }
        }
        let query = QueryEncoder.encode([
            "up_mid": "\(mid)",
            "pn": "\(page)",
            "ps": "\(pageSize)",
            "platform": "web",
        ])
        let data: Resp = try await HTTPClient.shared.get("/x/v3/fav/folder/collected/list", query: query)
        let items = (data.list ?? []).map { item in
            CollectedFolder(
                id: item.id,
                title: item.title,
                coverURL: BiliURL.image(item.cover, thumbnailWidth: 320),
                mediaCount: item.mediaCount ?? 0,
                isSeason: item.type == 21,
                ownerName: item.upper?.name ?? ""
            )
        }
        return (items, data.hasMore ?? false)
    }

    static func collectedSeasonMedias(seasonID: Int64, page: Int = 1, pageSize: Int = 20) async throws -> (items: [VideoCard], hasMore: Bool) {
        let query = QueryEncoder.encode([
            "season_id": "\(seasonID)",
            "pn": "\(page)",
            "ps": "\(pageSize)",
        ])
        let data: FavoriteFeedDTO = try await HTTPClient.shared.get("/x/v3/fav/season/list", query: query)
        let items = (data.medias ?? []).compactMap(\.card)
        return (items, data.hasMore ?? (items.count >= pageSize))
    }

    static func favoriteFolders(mid: Int64, aid: Int64? = nil) async throws -> [FavoriteFolder] {
        var query = ["up_mid": "\(mid)"]
        if let aid {
            query["rid"] = "\(aid)"
            query["type"] = "2"
        }
        let data: FavoriteFolderListDTO = try await HTTPClient.shared.get(
            "/x/v3/fav/folder/created/list-all",
            query: QueryEncoder.encode(query)
        )
        return data.list ?? []
    }

    static func createFavoriteFolder(title: String) async throws -> Int64? {
        struct Created: Decodable {
            let id: Int64?
        }
        let data: Created = try await HTTPClient.shared.post(
            "/x/v3/fav/folder/add",
            form: ["title": title, "privacy": "0"]
        )
        return data.id
    }

    static func renameFavoriteFolder(id: Int64, title: String, isPrivate: Bool = false) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/v3/fav/folder/edit",
            form: ["media_id": "\(id)", "title": title, "privacy": isPrivate ? "1" : "0"]
        )
    }

    static func deleteFavoriteFolder(id: Int64) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/v3/fav/folder/del",
            form: ["media_ids": "\(id)"]
        )
    }

    static func batchDeleteFavoriteMedias(mediaID: Int64, aids: [Int64]) async throws {
        let validAids = aids.filter { $0 > 0 }
        guard !validAids.isEmpty else { return }
        try await HTTPClient.shared.postVoid(
            "/x/v3/fav/resource/batch-del",
            form: [
                "media_id": "\(mediaID)",
                "resources": validAids.map { "\($0):2" }.joined(separator: ","),
                "platform": "web",
            ]
        )
    }

    static func copyFavoriteMedias(
        srcMediaID: Int64,
        dstMediaID: Int64,
        mid: Int64,
        aids: [Int64]
    ) async throws {
        let validAids = aids.filter { $0 > 0 }
        guard !validAids.isEmpty, srcMediaID != dstMediaID else { return }
        try await HTTPClient.shared.postVoid(
            "/x/v3/fav/resource/copy",
            form: [
                "src_media_id": "\(srcMediaID)",
                "tar_media_id": "\(dstMediaID)",
                "mid": "\(mid)",
                "resources": validAids.map { "\($0):2" }.joined(separator: ","),
                "platform": "web",
            ]
        )
    }

    static func moveFavoriteMedias(
        srcMediaID: Int64,
        dstMediaID: Int64,
        mid: Int64,
        aids: [Int64]
    ) async throws {
        let validAids = aids.filter { $0 > 0 }
        guard !validAids.isEmpty, srcMediaID != dstMediaID else { return }
        try await HTTPClient.shared.postVoid(
            "/x/v3/fav/resource/move",
            form: [
                "src_media_id": "\(srcMediaID)",
                "tar_media_id": "\(dstMediaID)",
                "mid": "\(mid)",
                "resources": validAids.map { "\($0):2" }.joined(separator: ","),
                "platform": "web",
            ]
        )
    }

    static func setBlocked(mid: Int64, blocked: Bool) async throws {
        guard mid > 0 else { return }
        try await HTTPClient.shared.postVoid(
            "/x/relation/modify",
            form: [
                "fid": "\(mid)",
                "act": blocked ? "5" : "6",
                "re_src": "11",
            ]
        )
    }

    static func blacklist(
        page: Int = 1,
        pageSize: Int = 50
    ) async throws -> (items: [FollowingUser], hasMore: Bool) {
        let safePage = max(1, page)
        let safePageSize = min(max(1, pageSize), 50)
        let data: FollowingListDTO = try await HTTPClient.shared.get(
            "/x/relation/blacks",
            query: QueryEncoder.encode([
                "pn": "\(safePage)",
                "ps": "\(safePageSize)",
                "re_version": "0",
            ])
        )
        let items = data.list ?? []
        let total = data.total ?? 0
        let hasMore = total > 0 ? (safePage * safePageSize < total) : (items.count >= safePageSize)
        return (items, hasMore)
    }

    static func dislikeRecommend(card: VideoCard, reasonID: Int = 1) async {
        guard let aid = card.aid, aid > 0 else { return }
        guard let credentials = RequestSigningConfig.current.recommend else { return }
        var params: [String: String] = [
            "appkey": credentials.key,
            "build": "8430300",
            "c_locale": "zh_CN",
            "channel": "master",
            "device": "phone",
            "goto": card.dislikeGoto ?? "av",
            "id": "\(aid)",
            "mobi_app": "android",
            "platform": "android",
            "reason_id": "\(reasonID)",
            "s_locale": "zh_CN",
            "ts": "\(Int(Date().timeIntervalSince1970))",
        ]
        if let ownerMid = card.ownerMid, ownerMid > 0 {
            params["mid"] = "\(ownerMid)"
        }
        if let trackID = card.dislikeTrackID, !trackID.isEmpty {
            params["track_id"] = trackID
        }
        let unsigned = QueryEncoder.encode(params)
        let digest = Insecure.MD5.hash(data: Data((unsigned + credentials.secret).utf8))
        params["sign"] = digest.map { String(format: "%02x", $0) }.joined()

        let headers = [
            "User-Agent": "Mozilla/5.0 BiliDroid/8.43.0 (bbcallen@gmail.com) os/android model/android mobi_app/android build/8430300 channel/master innerVer/8430300 osVer/15 network/2",
            "bili-http-engine": "cronet",
        ]
        let _: EmptyPayload? = try? await HTTPClient.shared.get(
            "/x/feed/dislike",
            query: QueryEncoder.encode(params),
            base: "https://app.bilibili.com",
            headers: headers
        )
    }

    static func watchLaterItems(
        page: Int,
        pageSize: Int = 20,
        viewed: Int = 0
    ) async throws -> [WatchLaterItem] {
        try await watchLaterPage(page: page, pageSize: pageSize, viewed: viewed).items
    }

    static func watchLaterPage(
        page: Int,
        pageSize: Int = 20,
        viewed: Int = 0
    ) async throws -> WatchLaterPage {
        let query = await WBISigner.shared.sign([
            "pn": "\(max(1, page))",
            "ps": "\(min(max(1, pageSize), 100))",
            "viewed": "\(viewed)",
            "key": "",
            "asc": "false",
            "need_split": "1",
            "web_location": "333.881",
        ])
        let data: WatchLaterWebDTO = try await HTTPClient.shared.get(
            "/x/v2/history/toview/web",
            query: query
        )
        let rows = data.list ?? []
        return WatchLaterPage(
            items: rows.compactMap(\.watchLaterItem),
            rawIDs: rows.map { "\($0.aid?.value ?? 0)-\($0.bvid ?? "")" }
        )
    }

    static func watchLater(
        page: Int,
        pageSize: Int = 20,
        viewed: Int
    ) async throws -> [VideoCard] {
        try await watchLaterItems(page: page, pageSize: pageSize, viewed: viewed).map(\.card)
    }

    static func videoRelation(bvid: String, aid: Int64) async throws -> VideoRelationDTO {
        try await HTTPClient.shared.get(
            "/x/web-interface/archive/relation",
            query: QueryEncoder.encode(["aid": "\(aid)", "bvid": bvid])
        )
    }

    static func favoriteMedias(
        mediaID: Int64,
        page: Int,
        pageSize: Int = 20,
        keyword: String = ""
    ) async throws -> (items: [VideoCard], hasMore: Bool) {
        let query = QueryEncoder.encode([
            "media_id": "\(mediaID)",
            "pn": "\(page)",
            "ps": "\(pageSize)",
            "keyword": keyword,
            "order": "mtime",
            "type": "0",
            "tid": "0",
            "platform": "web",
        ])
        let data: FavoriteFeedDTO = try await HTTPClient.shared.get(
            "/x/v3/fav/resource/list",
            query: query
        )
        let items = (data.medias ?? []).compactMap(\.card)
        return (items, data.hasMore ?? false)
    }

    static func navProfile() async throws -> UserProfile? {
        async let navTask: BiliResponse<NavProfileDTO> = HTTPClient.shared.envelope(
            "/x/web-interface/nav",
            query: ""
        )
        async let statTask: NavStatDTO? = try? HTTPClient.shared.get(
            "/x/web-interface/nav/stat",
            query: ""
        )

        let envelope = try await navTask
        guard envelope.code == 0 else {
            throw APIError.server(code: envelope.code, message: envelope.message ?? "")
        }
        guard let data = envelope.data,
              data.isLogin == true,
              let mid = data.mid,
              let name = data.uname
        else { return nil }

        let stat = await statTask

        let vipText: String? = {
            if let text = data.vipLabel?.text, !text.isEmpty { return text }
            return (data.vipStatus ?? 0) > 0 ? "大会员" : nil
        }()

        return UserProfile(
            mid: mid,
            name: name,
            faceURL: BiliURL.image(data.face, thumbnailWidth: 160),
            vipLabel: vipText,
            level: data.levelInfo?.currentLevel?.value ?? 0,
            followers: stat?.follower?.value ?? data.follower?.value ?? 0,
            following: stat?.following?.value ?? data.following?.value ?? 0,
            coins: data.money ?? 0
        )
    }
}

struct NavStatDTO: Decodable, Sendable {
    let following: FlexibleInt?
    let follower: FlexibleInt?
}

struct NavProfileDTO: Decodable, Sendable {
    struct VipLabelDTO: Decodable, Sendable {
        let text: String?
    }

    let isLogin: Bool?
    let mid: Int64?
    let uname: String?
    let face: String?
    let money: Double?
    let vipStatus: Int?
    let vipLabel: VipLabelDTO?
    let follower: FlexibleInt?
    let following: FlexibleInt?
    let levelInfo: UserLevelDTO?

    enum CodingKeys: String, CodingKey {
        case isLogin
        case mid
        case uname
        case face
        case money
        case vipStatus
        case vipLabel = "vip_label"
        case follower
        case following
        case levelInfo = "level_info"
    }
}

struct RankingFeedDTO: Decodable, Sendable {
    let list: [VideoItemDTO]?
}

struct HotSearchItem: Identifiable, Hashable, Sendable {
    let keyword: String
    let showName: String
    let iconURL: URL?

    var id: String { keyword }
}

struct CollectedFolder: Identifiable, Hashable, Sendable {
    let id: Int64
    let title: String
    let coverURL: URL?
    let mediaCount: Int
    let isSeason: Bool
    let ownerName: String
}

enum WatchLaterFilter: String, CaseIterable, Identifiable, Sendable, Equatable {
    case all = "全部"
    case unwatched = "未看"
    case inProgress = "未看完"
    case watched = "已看完"

    var id: String { rawValue }

    var apiViewedParam: Int {
        switch self {
        case .all, .watched: return 0
        case .unwatched, .inProgress: return 2
        }
    }
}

struct WatchLaterPage: Sendable {
    let items: [WatchLaterItem]
    let rawIDs: [String]
    var hasMore: Bool { !rawIDs.isEmpty }
}

struct WatchLaterItem: Identifiable, Hashable, Sendable {
    let card: VideoCard
    let progress: Int
    let addedAt: Date?

    var id: String { card.id }

    var isWatched: Bool {
        if progress < 0 { return true }
        guard card.duration > 0 else { return false }
        let threshold = max(card.duration - 5, Int(Double(card.duration) * 0.95))
        return progress >= threshold
    }

    var isUnwatched: Bool {
        progress == 0
    }

    var isInProgress: Bool {
        progress > 0 && !isWatched
    }

    func matches(_ filter: WatchLaterFilter) -> Bool {
        switch filter {
        case .all: return true
        case .unwatched: return isUnwatched
        case .inProgress: return isInProgress
        case .watched: return isWatched
        }
    }
}

private struct WatchLaterWebDTO: Decodable {
    let list: [WatchLaterWebItemDTO]?
}

private struct WatchLaterWebItemDTO: Decodable {
    let aid: FlexibleInt?
    let bvid: String?
    let goto: String?
    let pic: String?
    let title: String?
    let duration: FlexibleInt?
    let owner: OwnerDTO?
    let stat: StatDTO?
    let progress: FlexibleInt?
    let addAt: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case aid, bvid, goto, pic, title, duration, owner, stat, progress
        case addAt = "add_at"
    }

    var watchLaterItem: WatchLaterItem? {
        guard let bvid, !bvid.isEmpty, let title, !title.isEmpty else { return nil }
        let card = VideoCard(
            bvid: bvid,
            title: title,
            coverURL: BiliURL.image(pic),
            duration: duration?.value ?? 0,
            ownerName: owner?.name ?? "",
            ownerFaceURL: BiliURL.image(owner?.face, thumbnailWidth: 96),
            views: stat?.view?.value ?? 0,
            danmakus: stat?.danmaku?.value ?? 0,
            aid: aid.map { Int64($0.value) },
            ownerMid: owner?.mid,
            dislikeGoto: goto
        )
        let addedDate = addAt.flatMap { value in
            value.value > 0 ? Date(timeIntervalSince1970: TimeInterval(value.value)) : nil
        }
        return WatchLaterItem(
            card: card,
            progress: progress?.value ?? 0,
            addedAt: addedDate
        )
    }
}
