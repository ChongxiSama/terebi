import Foundation
import CryptoKit

struct SpaceTopPhotoV2DTO: Decodable, Sendable {
    let lImg: String?
    let l200hImg: String?

    enum CodingKeys: String, CodingKey {
        case lImg = "l_img"
        case l200hImg = "l_200h_img"
    }
}

struct SpaceInfoDTO: Decodable, Sendable {
    let mid: FlexibleInt?
    let name: String?
    let face: String?
    let sign: String?
    let level: FlexibleInt?
    let topPhoto: String?
    let topPhotoV2: SpaceTopPhotoV2DTO?
    let official: SpaceOfficialDTO?
    let vip: SpaceVIPDTO?
    let liveRoom: SpaceLiveRoomDTO?

    enum CodingKeys: String, CodingKey {
        case mid, name, face, sign, level, official, vip
        case topPhoto = "top_photo"
        case topPhotoV2 = "top_photo_v2"
        case liveRoom = "live_room"
    }

    init(
        mid: FlexibleInt?,
        name: String?,
        face: String?,
        sign: String?,
        level: FlexibleInt?,
        topPhoto: String? = nil,
        topPhotoV2: SpaceTopPhotoV2DTO? = nil,
        official: SpaceOfficialDTO? = nil,
        vip: SpaceVIPDTO? = nil,
        liveRoom: SpaceLiveRoomDTO? = nil
    ) {
        self.mid = mid
        self.name = name
        self.face = face
        self.sign = sign
        self.level = level
        self.topPhoto = topPhoto
        self.topPhotoV2 = topPhotoV2
        self.official = official
        self.vip = vip
        self.liveRoom = liveRoom
    }

    var bannerURL: URL? {
        let candidates = [topPhotoV2?.lImg, topPhotoV2?.l200hImg, topPhoto]
        for candidate in candidates {
            guard var raw = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                continue
            }
            if raw.hasPrefix("//") {
                raw = "https:" + raw
            } else if raw.hasPrefix("http://") {
                raw = "https://" + raw.dropFirst(7)
            }
            if let url = URL(string: raw) {
                return url
            }
        }
        return nil
    }

    var officialTitle: String? {
        guard let title = official?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return nil
        }
        return title
    }

    var vipText: String? {
        guard let text = vip?.label?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    var activeLiveRoomID: Int64? {
        guard liveRoom?.liveStatus == 1, let id = liveRoom?.roomid, id > 0 else { return nil }
        return id
    }
}

struct SpaceOfficialDTO: Decodable, Sendable {
    let title: String?
    let type: Int?
}

struct SpaceVIPDTO: Decodable, Sendable {
    let label: SpaceVIPLabelDTO?
}

struct SpaceVIPLabelDTO: Decodable, Sendable {
    let text: String?
}

struct SpaceLiveRoomDTO: Decodable, Sendable {
    let liveStatus: Int?
    let roomid: Int64?
    let title: String?
}

struct SpaceStatDTO: Decodable, Sendable {
    let follower: FlexibleInt?
    let following: FlexibleInt?
}

struct SpaceVideoListDTO: Decodable, Sendable {
    let list: SpaceVListDTO?
    let page: SpacePageDTO?
}

struct SpaceVListDTO: Decodable, Sendable {
    let vlist: [SpaceArchiveItemDTO]?
}

struct SpaceArchiveItemDTO: Decodable, Sendable {
    let aid: FlexibleInt?
    let bvid: String?
    let title: String?
    let pic: String?
    let author: String?
    let play: FlexibleInt?
    let videoReview: FlexibleInt?
    let length: String?
    let duration: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case aid, bvid, title, pic, author, play, length, duration
        case videoReview = "video_review"
    }

    var card: VideoCard? {
        guard let bvid, !bvid.isEmpty, let title, !title.isEmpty else { return nil }
        let parsedDuration = duration?.value ?? 0
        let seconds = parsedDuration > 0 ? parsedDuration : Self.parseLength(length)
        return VideoCard(
            bvid: bvid,
            title: title,
            coverURL: BiliURL.image(pic, thumbnailWidth: 640),
            duration: seconds,
            ownerName: author ?? "",
            ownerFaceURL: nil,
            views: play?.value ?? 0,
            danmakus: videoReview?.value ?? 0,
            aid: aid.map { Int64($0.value) }
        )
    }

    static func parseLength(_ text: String?) -> Int {
        MediaDurationParser.seconds(from: text, allowsPlainSeconds: true)
    }
}

struct SpacePageDTO: Decodable, Sendable {
    let count: FlexibleInt?
}

private struct SpaceCardEnvelopeDTO: Decodable {
    let card: CardDTO?
    let space: SpacePhotoDTO?

    struct CardDTO: Decodable {
        let mid: FlexibleInt?
        let name: String?
        let face: String?
        let sign: String?
        let levelInfo: UserLevelDTO?
        let officialVerify: OfficialVerifyDTO?

        enum CodingKeys: String, CodingKey {
            case mid, name, face, sign
            case levelInfo = "level_info"
            case officialVerify = "official_verify"
        }
    }

    struct OfficialVerifyDTO: Decodable {
        let type: Int?
        let desc: String?
    }

    struct SpacePhotoDTO: Decodable {
        let lImg: String?
        let sImg: String?

        enum CodingKeys: String, CodingKey {
            case lImg = "l_img"
            case sImg = "s_img"
        }
    }
}

private struct SpaceAppArchiveDTO: Decodable {
    let hasNext: Bool?
    let item: [ArchiveItemDTO]?

    enum CodingKeys: String, CodingKey {
        case hasNext = "has_next"
        case item
    }

    struct ArchiveItemDTO: Decodable {
        let bvid: String?
        let title: String?
        let cover: String?
        let duration: FlexibleInt?
        let author: String?
        let play: FlexibleInt?
        let danmaku: FlexibleInt?
    }
}

extension BiliAPI {
    private static var spaceDMParams: [String: String] {
        [
            "dm_img_list": "[]",
            "dm_img_str": "V2ViR0wgMS4wIChPcGVuR0wgRVMgMi4wIENocm9taXVtKQ",
            "dm_cover_img_str": "QU5HTEUgKEludGVsLCBJbnRlbChSKSBVSEQgR3JhcGhpY3MgNjMwICgweDAwMDAzRTlCKSBEaXJlY3QzRDExIHZzXzVfMCBwc181XzApLCBvciBzaW1pbGFy",
            "dm_img_inter": "{\"ds\":[],\"wh\":[0,0,0],\"of\":[0,0,0]}",
        ]
    }

    static func spaceInfo(mid: Int64) async throws -> SpaceInfoDTO {
        var params = spaceDMParams
        params["mid"] = "\(mid)"
        let query = await WBISigner.shared.sign(params)
        do {
            let info: SpaceInfoDTO = try await HTTPClient.shared.get(
                "/x/space/wbi/acc/info",
                query: query
            )
            if info.bannerURL != nil {
                return info
            }
            if let cardEnvelope: SpaceCardEnvelopeDTO = try? await HTTPClient.shared.get(
                "/x/web-interface/card",
                query: QueryEncoder.encode(["mid": "\(mid)", "photo": "true"])
            ), let fallbackBanner = cardEnvelope.space?.lImg ?? cardEnvelope.space?.sImg, !fallbackBanner.isEmpty {
                return SpaceInfoDTO(
                    mid: info.mid,
                    name: info.name,
                    face: info.face,
                    sign: info.sign,
                    level: info.level,
                    topPhoto: fallbackBanner,
                    topPhotoV2: info.topPhotoV2,
                    official: info.official,
                    vip: info.vip,
                    liveRoom: info.liveRoom
                )
            }
            return info
        } catch {
            let cardEnvelope: SpaceCardEnvelopeDTO = try await HTTPClient.shared.get(
                "/x/web-interface/card",
                query: QueryEncoder.encode(["mid": "\(mid)", "photo": "true"])
            )
            if let card = cardEnvelope.card {
                let official = card.officialVerify.map { SpaceOfficialDTO(title: $0.desc, type: $0.type) }
                return SpaceInfoDTO(
                    mid: card.mid,
                    name: card.name,
                    face: card.face,
                    sign: card.sign,
                    level: card.levelInfo?.currentLevel,
                    topPhoto: cardEnvelope.space?.lImg ?? cardEnvelope.space?.sImg,
                    official: official
                )
            }
            throw error
        }
    }

    static func spaceVideos(
        mid: Int64,
        page: Int,
        pageSize: Int = 20,
        order: String = "pubdate"
    ) async throws -> (items: [VideoCard], hasMore: Bool, total: Int) {
        var params = spaceDMParams
        params["mid"] = "\(mid)"
        params["ps"] = "\(pageSize)"
        params["pn"] = "\(page)"
        params["order"] = order
        params["web_location"] = "1550101"
        let query = await WBISigner.shared.sign(params)
        do {
            let data: SpaceVideoListDTO = try await HTTPClient.shared.get(
                "/x/space/wbi/arc/search",
                query: query
            )
            let items = (data.list?.vlist ?? []).compactMap(\.card)
            let total = data.page?.count?.value ?? 0
            return (items, page * pageSize < total, total)
        } catch {
            var p = spaceAppParams
            p["vmid"] = "\(mid)"
            p["pn"] = "\(page)"
            p["ps"] = "\(pageSize)"
            p["qn"] = "80"
            p["order"] = order
            let appData: SpaceAppArchiveDTO = try await HTTPClient.shared.get(
                "/x/v2/space/archive/cursor",
                query: spaceQuery(p),
                base: spaceAppBase,
                headers: spaceAppHeaders
            )
            let items = (appData.item ?? []).compactMap { item -> VideoCard? in
                guard let bvid = item.bvid, !bvid.isEmpty else { return nil }
                return VideoCard(
                    bvid: bvid,
                    title: item.title ?? bvid,
                    coverURL: BiliURL.image(item.cover, thumbnailWidth: 640),
                    duration: item.duration?.value ?? 0,
                    ownerName: item.author ?? "",
                    ownerFaceURL: nil,
                    views: item.play?.value ?? 0,
                    danmakus: item.danmaku?.value ?? 0
                )
            }
            return (items, appData.hasNext ?? (items.count >= pageSize), items.count)
        }
    }

    static func spaceStat(mid: Int64) async throws -> SpaceStatDTO {
        try await HTTPClient.shared.get(
            "/x/relation/stat",
            query: QueryEncoder.encode(["mid": "\(mid)", "vmid": "\(mid)"])
        )
    }

    static func addWatchLater(bvid: String) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/v2/history/toview/add",
            form: ["bvid": bvid]
        )
    }

    static func removeWatchLater(aid: Int64) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/v2/history/toview/del",
            form: ["aid": "\(aid)"]
        )
    }
}

// Space endpoints return different, deeply nested payloads. Preserve every field so
// callers can adopt individual sections without silently discarding server data.
indirect enum SpaceJSON: Decodable, Sendable {
    case object([String: SpaceJSON]), array([SpaceJSON]), string(String)
    case integer(Int64), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(Bool.self) { self = .bool(v) }
        else if let v = try? value.decode(Int64.self) { self = .integer(v) }
        else if let v = try? value.decode(Double.self) { self = .number(v) }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode([String: SpaceJSON].self) { self = .object(v) }
        else { self = .array(try value.decode([SpaceJSON].self)) }
    }
}

enum SpaceContribution: String {
    case video = "/x/v2/space/archive/cursor"
    case charging = "/x/v2/space/archive/charging"
    case season = "/x/v2/space/season/videos"
    case series = "/x/v2/space/series"
    case bangumi = "/x/v2/space/bangumi"
    case comic = "/x/v2/space/comic"
}

extension BiliAPI {
    private static let spaceAppBase = "https://app.bilibili.com"
    private static let spaceAppHeaders = [
        "User-Agent": "Mozilla/5.0 BiliDroid/8.43.0 (bbcallen@gmail.com) os/android model/android mobi_app/android build/8430300 channel/master innerVer/8430300 osVer/15 network/2",
        "bili-http-engine": "cronet"
    ]
    private static let spaceAppParams = [
        "build": "8430300", "version": "8.43.0", "c_locale": "zh_CN",
        "channel": "master", "mobi_app": "android", "platform": "android",
        "s_locale": "zh_CN", "statistics": "{\"appId\":1,\"platform\":3,\"version\":\"8.43.0\",\"abtest\":\"\"}"
    ]
    private static let spaceDynamicFeatures = "itemOpusStyle,listOnlyfans,opusBigCover,onlyfansVote,decorationCard,onlyfansAssetsV2,forwardListHidden,ugcDelete,onlyfansQaCard,commentsNewVersion,avatarAutoTheme,sunflowerStyle,cardsEnhance,eva3CardOpus,eva3CardVideo,eva3CardComment,eva3CardVote,eva3CardUser"

    // Unlike WBI signing, ordinary query encoding must preserve punctuation.
    private static func spaceQuery(_ params: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func escape(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value }
        return params.sorted { $0.key < $1.key }.map { "\(escape($0.key))=\(escape($0.value))" }.joined(separator: "&")
    }

    private static func spaceGet(_ path: String, _ params: [String: String], base: String = HTTPClient.apiBase, app: Bool = false, signed: Bool = false, mid: Int64? = nil) async throws -> SpaceJSON {
        var headers = app ? spaceAppHeaders : [String: String]()
        if let mid, !app {
            headers["Origin"] = "https://space.bilibili.com"
            headers["Referer"] = "https://space.bilibili.com/\(mid)"
        }
        let query = signed ? await WBISigner.shared.sign(params) : spaceQuery(params)
        return try await HTTPClient.shared.get(path, query: query, base: base, headers: headers)
    }

    static func spaceHome(mid: Int64, fromViewAid: Int64? = nil) async throws -> SpaceJSON {
        var p = spaceAppParams; p["vmid"] = "\(mid)"; p["from_view_aid"] = fromViewAid.map(String.init)
        return try await spaceGet("/x/v2/space", p, base: spaceAppBase, app: true)
    }

    static func spaceContributions(mid: Int64, type: SpaceContribution, page: Int? = nil, next: Int? = nil, aid: String? = nil, order: String? = nil, sort: String? = nil, seasonID: Int? = nil, seriesID: Int? = nil, includeCursor: Bool? = nil) async throws -> SpaceJSON {
        var p = spaceAppParams
        p.merge(["vmid": "\(mid)", "ps": "20", "qn": type == .video ? "80" : "32"]) { _, new in new }
        p["pn"] = page.map(String.init); p["next"] = next.map(String.init); p["aid"] = aid
        p["order"] = order; p["sort"] = sort; p["season_id"] = seasonID.map(String.init); p["series_id"] = seriesID.map(String.init); p["include_cursor"] = includeCursor.map { $0 ? "true" : "false" }
        return try await spaceGet(type.rawValue, p, base: spaceAppBase, app: true)
    }

    static func spaceArticles(mid: Int64, page: Int) async throws -> SpaceJSON {
        var p = spaceAppParams; p.merge(["vmid": "\(mid)", "pn": "\(page)", "ps": "10"]) { _, new in new }
        return try await spaceGet("/x/v2/space/article", p, base: spaceAppBase, app: true)
    }

    static func spaceFavorites(mid: Int64) async throws -> SpaceJSON {
        var p = spaceAppParams; p["up_mid"] = "\(mid)"
        return try await spaceGet("/x/v3/fav/folder/space", p, app: true)
    }

    static func spaceSeasonSeries(mid: Int64, page: Int) async throws -> SpaceJSON {
        try await spaceGet("/x/polymer/web-space/seasons_series_list", ["mid": "\(mid)", "page_num": "\(page)", "page_size": "10"])
    }

    static func spaceSeasonArchives(mid: Int64, id: Int64, page: Int, pageSize: Int = 30, ascending: Bool = false) async throws -> SpaceJSON {
        try await spaceGet("/x/polymer/web-space/seasons_archives_list", ["mid": "\(mid)", "season_id": "\(id)", "page_num": "\(page)", "page_size": "\(pageSize)", "sort_reverse": ascending ? "true" : "false", "web_location": "333.1387"], mid: mid)
    }

    static func spaceSeriesArchives(mid: Int64, id: Int64, page: Int, pageSize: Int = 30, ascending: Bool = false) async throws -> SpaceJSON {
        try await spaceGet("/x/series/archives", ["mid": "\(mid)", "series_id": "\(id)", "pn": "\(page)", "ps": "\(pageSize)", "sort": ascending ? "asc" : "desc", "web_location": "333.1387"], mid: mid)
    }

    static func spaceAudio(mid: Int64, page: Int) async throws -> SpaceJSON {
        try await spaceGet("/audio/music-service/web/song/upper", ["uid": "\(mid)", "pn": "\(page)", "ps": "20", "order": "1", "web_location": "333.1387"])
    }

    static func spaceCheese(mid: Int64, page: Int) async throws -> SpaceJSON {
        try await spaceGet("/pugv/app/web/season/page", ["mid": "\(mid)", "pn": "\(page)", "ps": "30", "web_location": "333.1387"])
    }

    static func spaceDynamics(mid: Int64, offset: String = "") async throws -> SpaceJSON {
        var p = spaceDMParams
        p.merge(["host_mid": "\(mid)", "offset": offset, "timezone_offset": "-480", "features": spaceDynamicFeatures, "platform": "web", "web_location": "333.1387", "x-bili-device-req-json": "{\"platform\":\"web\",\"device\":\"pc\",\"spmid\":\"333.1387\"}"]) { _, new in new }
        return try await spaceGet("/x/polymer/web-dynamic/v1/feed/space", p, signed: true, mid: mid)
    }

    static func spaceDynamicSearch(mid: Int64, page: Int, offset: String = "", keyword: String) async throws -> SpaceJSON {
        try await spaceGet("/x/polymer/web-dynamic/v1/feed/space/search", ["host_mid": "\(mid)", "page": "\(page)", "offset": offset, "keyword": keyword, "features": spaceDynamicFeatures, "web_location": "333.1387"])
    }

    static func spaceOpus(mid: Int64, page: Int, offset: String = "", type: String = "all") async throws -> SpaceJSON {
        try await spaceGet("/x/polymer/web-dynamic/v1/opus/feed/space", ["host_mid": "\(mid)", "page": "\(page)", "offset": offset, "type": type, "web_location": "333.1387"], signed: true)
    }

    static func spaceCard(mid: Int64) async throws -> SpaceJSON {
        try await spaceGet("/x/web-interface/card", ["mid": "\(mid)", "photo": "false"])
    }

    static func spaceUpStat(mid: Int64) async throws -> SpaceJSON {
        try await spaceGet("/x/space/upstat", ["mid": "\(mid)"])
    }

    static func spaceCoinVideos(mid: Int64, page: Int) async throws -> SpaceJSON {
        try await spaceGet("/x/v2/space/coinarc", ["vmid": "\(mid)", "pn": "\(page)", "ps": "20"], base: spaceAppBase)
    }

    static func spaceLikedVideos(mid: Int64, page: Int) async throws -> SpaceJSON {
        try await spaceGet("/x/v2/space/likearc", ["vmid": "\(mid)", "pn": "\(page)", "ps": "20"], base: spaceAppBase)
    }

    static func spaceGuard(mid: Int64, page: Int) async throws -> SpaceJSON {
        try await spaceGet("/xlive/app-ucenter/v1/guard/MainGuardCardAll", ["ruid": "\(mid)", "page": "\(page)", "page_size": "20"], base: "https://api.live.bilibili.com")
    }

    static func spaceUpowerRank(mid: Int64, page: Int, privilegeType: Int? = nil) async throws -> SpaceJSON {
        var p = ["up_mid": "\(mid)", "pn": "\(page)", "ps": "100", "mobi_app": "web", "web_location": "333.1196"]
        p["privilege_type"] = privilegeType.map(String.init)
        return try await spaceGet("/x/upower/up/member/rank/v2", p)
    }

    static func spaceSearchVideos(mid: Int64, page: Int, pageSize: Int = 30, tid: Int = 0, keyword: String? = nil, specialType: String? = nil, order: String = "pubdate") async throws -> SpaceJSON {
        var p = spaceDMParams
        p.merge(["mid": "\(mid)", "pn": "\(page)", "ps": "\(pageSize)", "tid": "\(tid)", "order": order, "platform": "web", "web_location": "333.1387", "order_avoided": "true"]) { _, new in new }
        p["keyword"] = keyword; p["special_type"] = specialType
        return try await spaceGet("/x/space/wbi/arc/search", p, signed: true, mid: mid)
    }

    static func spaceShop(mid: Int64, accessKey: String? = nil) async throws -> SpaceJSON {
        guard let credentials = RequestSigningConfig.current.shop else {
            throw APIError.server(code: -1, message: "未配置商品接口")
        }
        var p = ["actionKey": "appkey", "build": "8430300", "mVersion": "309", "mallVersion": "8430300", "statistics": spaceAppParams["statistics"]!, "appkey": credentials.key, "ts": "\(Int(Date().timeIntervalSince1970))"]
        p["access_key"] = accessKey
        let digest = Insecure.MD5.hash(data: Data((spaceQuery(p) + credentials.secret).utf8))
        p["sign"] = digest.map { String(format: "%02x", $0) }.joined()
        let source = "cps_productTab_\(mid)"
        let body = try JSONSerialization.data(withJSONObject: ["from": source, "searchAfter": 0, "msource": source, "pageSize": 8, "upMid": "\(mid)"])
        return try await HTTPClient.shared.postJSON("/community-hub/small_shop/feed/tab/item", query: spaceQuery(p), body: body, base: "https://mall.bilibili.com")
    }
}
