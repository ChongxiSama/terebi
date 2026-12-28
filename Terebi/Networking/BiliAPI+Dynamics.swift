import Foundation

struct DynamicOrigPost: Sendable, Hashable {
    let id: String?
    let authorMid: Int64?
    let authorName: String
    let text: String
    let video: VideoCard?
    let pictures: [URL]
    let opusID: String?
    let articleID: Int64?
    let articleTitle: String?

    init(
        id: String? = nil,
        authorMid: Int64? = nil,
        authorName: String,
        text: String,
        video: VideoCard? = nil,
        pictures: [URL] = [],
        opusID: String? = nil,
        articleID: Int64? = nil,
        articleTitle: String? = nil
    ) {
        self.id = id
        self.authorMid = authorMid
        self.authorName = authorName
        self.text = text
        self.video = video
        self.pictures = pictures
        self.opusID = opusID
        self.articleID = articleID
        self.articleTitle = articleTitle
    }

    var hasReadableArticle: Bool {
        articleTitle != nil || articleID != nil
    }
}

struct DynamicPost: Identifiable, Sendable, Hashable {
    let id: String
    let authorMid: Int64?
    let authorName: String
    let authorAvatar: URL?
    let pubTimeText: String
    let text: String
    let video: VideoCard?
    let pictures: [URL]
    let orig: DynamicOrigPost?
    var likeCount: Int
    var isLiked: Bool
    let commentCount: Int
    let forwardCount: Int
    let commentIDStr: String?
    let commentType: Int
    let opusID: String?
    let articleID: Int64?
    let articleTitle: String?
    let isCommerce: Bool

    var commentOID: Int64? {
        if let commentIDStr, let value = Int64(commentIDStr), value > 0 {
            return value
        }
        if let value = Int64(id), value > 0 {
            return value
        }
        return nil
    }

    var hasReadableArticle: Bool {
        articleTitle != nil || articleID != nil
    }

    var shareURL: URL? {
        URL(string: "https://t.bilibili.com/\(id)")
    }
}

struct DynamicPortalUP: Identifiable, Hashable, Sendable {
    let mid: Int64
    let uname: String
    let faceURL: URL?
    let hasUpdate: Bool
    let isLive: Bool
    let roomId: Int64?

    var id: Int64 { mid }
}

struct DynamicsPage: Sendable, Equatable {
    let items: [DynamicPost]
    let offset: String
    let hasMore: Bool
}

enum ArticleBlock: Identifiable, Equatable, Sendable {
    case heading(id: String, text: String)
    case paragraph(id: String, text: String)
    case quote(id: String, text: String)
    case image(id: String, url: URL, caption: String?)
    case divider(id: String)

    var id: String {
        switch self {
        case .heading(let id, _),
             .paragraph(let id, _),
             .quote(let id, _),
             .image(let id, _, _),
             .divider(let id):
            return id
        }
    }
}

struct ArticleDocument: Identifiable, Equatable, Sendable {
    let id: String
    let opusID: String?
    let cvid: Int64?
    let title: String
    let authorMid: Int64?
    let authorName: String
    let authorAvatar: URL?
    let pubTimeText: String
    let coverURL: URL?
    let blocks: [ArticleBlock]
    let commentIDStr: String?
    let commentType: Int
    var likeCount: Int
    var isLiked: Bool
    let commentCount: Int
    let shareURL: URL?

    var commentOID: Int64? {
        if let commentIDStr, let value = Int64(commentIDStr), value > 0 {
            return value
        }
        if let cvid, cvid > 0 {
            return cvid
        }
        if let opusID, let value = Int64(opusID), value > 0 {
            return value
        }
        return nil
    }
}

extension SpaceJSON {
    subscript(_ key: String) -> SpaceJSON? {
        guard case .object(let dict) = self else { return nil }
        return dict[key]
    }

    var stringValue: String? {
        switch self {
        case .string(let v): return v
        case .integer(let v): return String(v)
        case .number(let v):
            guard v.isFinite else { return nil }
            if let integer = Int64(exactly: v) { return String(integer) }
            return String(v)
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .integer(let v): return Int(exactly: v)
        case .number(let v): return Int(exactly: v.rounded(.towardZero))
        case .string(let v): return Int(v)
        default: return nil
        }
    }

    var int64Value: Int64? {
        switch self {
        case .integer(let v): return v
        case .number(let v): return Int64(exactly: v.rounded(.towardZero))
        case .string(let v): return Int64(v)
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let v): return v
        case .integer(let v): return v != 0
        case .number(let v): return v.isFinite ? v != 0 : nil
        case .string(let v): return v == "true" || v == "1"
        default: return nil
        }
    }

    var arrayValue: [SpaceJSON] {
        guard case .array(let list) = self else { return [] }
        return list
    }

    var objectValue: [String: SpaceJSON] {
        guard case .object(let dict) = self else { return [:] }
        return dict
    }
}

private final class DynamicsItemDTO: Decodable {
    let idStr: String?
    let type: String?
    let basic: BasicDTO?
    let modules: ModulesDTO?
    let orig: DynamicsItemDTO?

    enum CodingKeys: String, CodingKey {
        case idStr = "id_str"
        case type
        case basic
        case modules
        case orig
    }

    struct BasicDTO: Decodable {
        let commentIDStr: String?
        let commentType: FlexibleInt?

        enum CodingKeys: String, CodingKey {
            case commentIDStr = "comment_id_str"
            case commentType = "comment_type"
        }
    }

    struct ModulesDTO: Decodable {
        let moduleAuthor: AuthorDTO?
        let moduleDynamic: DynamicBodyDTO?
        let moduleStat: ModuleStatDTO?

        enum CodingKeys: String, CodingKey {
            case moduleAuthor = "module_author"
            case moduleDynamic = "module_dynamic"
            case moduleStat = "module_stat"
        }
    }

    struct ModuleStatDTO: Decodable {
        let like: LikeStatDTO?
        let comment: CountStatDTO?
        let forward: CountStatDTO?

        struct LikeStatDTO: Decodable {
            let count: Int?
            let status: Bool?
        }

        struct CountStatDTO: Decodable {
            let count: Int?
        }
    }

    struct AuthorDTO: Decodable {
        let mid: Int64?
        let name: String?
        let face: String?
        let pubTime: String?
        let pubAction: String?
        let pubLocationText: String?

        enum CodingKeys: String, CodingKey {
            case mid, name, face
            case pubTime = "pub_time"
            case pubAction = "pub_action"
            case pubLocationText = "pub_location_text"
        }
    }

    struct DynamicBodyDTO: Decodable {
        let desc: TextNodeDTO?
        let major: MajorDTO?
        let additional: AdditionalDTO?
    }

    struct AdditionalDTO: Decodable {
        let type: String?
    }

    struct TextNodeDTO: Decodable {
        let text: String?
    }

    struct MajorDTO: Decodable {
        let type: String?
        let archive: ArchiveDTO?
        let draw: DrawDTO?
        let opus: OpusDTO?
        let article: ArticleDTO?
    }

    struct ArchiveDTO: Decodable {
        let aid: FlexibleInt?
        let bvid: String?
        let title: String?
        let cover: String?
        let durationText: String?
        let stat: StatDTO?

        enum CodingKeys: String, CodingKey {
            case aid, bvid, title, cover, stat
            case durationText = "duration_text"
        }
    }

    struct StatDTO: Decodable {
        let play: String?
        let danmaku: String?
    }

    struct DrawDTO: Decodable {
        let items: [DrawItemDTO]?
    }

    struct DrawItemDTO: Decodable {
        let src: String?
    }

    struct OpusDTO: Decodable {
        let jumpURL: String?
        let title: String?
        let summary: TextNodeDTO?
        let pics: [OpusPicDTO]?

        enum CodingKeys: String, CodingKey {
            case jumpURL = "jump_url"
            case title, summary, pics
        }
    }

    struct OpusPicDTO: Decodable {
        let url: String?
    }

    struct ArticleDTO: Decodable {
        let id: FlexibleInt?
        let title: String?
        let desc: String?
        let covers: [String]?
        let jumpURL: String?

        enum CodingKeys: String, CodingKey {
            case id, title, desc, covers
            case jumpURL = "jump_url"
        }
    }
}

private struct DynamicsFeedDTO: Decodable {
    let hasMore: Bool?
    let offset: String?
    let items: [DynamicsItemDTO]?

    enum CodingKeys: String, CodingKey {
        case hasMore = "has_more"
        case offset
        case items
    }
}

private struct DynamicDetailDTO: Decodable {
    let item: DynamicsItemDTO?
}

extension BiliAPI {
    private static let opusFeatures = "itemOpusStyle,opusBigCover,onlyfansVote,decorationCard,onlyfansAssetsV2,forwardListHidden,ugcDelete,onlyfansQaCard,commentsNewVersion,avatarAutoTheme,sunflowerStyle,cardsEnhance"

    static func dynamicsFeed(type: String = "all", offset: String = "", hostMid: Int64? = nil) async throws -> DynamicsPage {
        var params: [String: String] = [
            "type": type,
            "timezone_offset": "-480",
            "features": "itemOpusStyle",
        ]
        if let hostMid {
            params["host_mid"] = "\(hostMid)"
        }
        if !offset.isEmpty {
            params["offset"] = offset
        }
        let dto: DynamicsFeedDTO = try await HTTPClient.shared.get(
            "/x/polymer/web-dynamic/v1/feed/all",
            query: QueryEncoder.encode(params)
        )
        return mapDynamics(dto)
    }

    static func spaceDynamicPosts(mid: Int64, offset: String = "") async throws -> DynamicsPage {
        var params: [String: String] = [
            "host_mid": "\(mid)",
            "timezone_offset": "-480",
            "features": "itemOpusStyle",
        ]
        if !offset.isEmpty {
            params["offset"] = offset
        }
        let query = await WBISigner.shared.sign(params)
        let dto: DynamicsFeedDTO = try await HTTPClient.shared.get(
            "/x/polymer/web-dynamic/v1/feed/space",
            query: query
        )
        return mapDynamics(dto)
    }

    static func dynamicDetail(id: String) async throws -> DynamicPost {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw APIError.invalidURL
        }
        let query = QueryEncoder.encode([
            "id": trimmed,
            "timezone_offset": "-480",
            "features": "itemOpusStyle",
        ])
        let dto: DynamicDetailDTO = try await HTTPClient.shared.get(
            "/x/polymer/web-dynamic/v1/detail",
            query: query
        )
        guard let item = dto.item, let post = mapDynamicItem(item) else {
            throw APIError.emptyData
        }
        return post
    }

    static func dynamicPortal() async -> [DynamicPortalUP] {
        struct PortalDTO: Decodable {
            let upList: [UpItem]?
            let liveUsers: LiveUsersDTO?

            enum CodingKeys: String, CodingKey {
                case upList = "up_list"
                case liveUsers = "live_users"
            }

            struct UpItem: Decodable {
                let mid: Int64?
                let uname: String?
                let face: String?
                let hasUpdate: Bool?

                enum CodingKeys: String, CodingKey {
                    case mid, uname, face
                    case hasUpdate = "has_update"
                }
            }

            struct LiveUsersDTO: Decodable {
                let items: [LiveItem]?

                struct LiveItem: Decodable {
                    let mid: Int64?
                    let uname: String?
                    let face: String?
                    let roomId: Int64?

                    enum CodingKeys: String, CodingKey {
                        case mid, uname, face
                        case roomId = "room_id"
                    }
                }
            }
        }
        guard let dto: PortalDTO = try? await HTTPClient.shared.get(
            "/x/polymer/web-dynamic/v1/portal",
            query: ""
        ) else { return [] }

        var liveMap: [Int64: Int64] = [:]
        for live in dto.liveUsers?.items ?? [] {
            if let mid = live.mid, let roomId = live.roomId {
                liveMap[mid] = roomId
            }
        }

        var result: [DynamicPortalUP] = []
        var seen = Set<Int64>()
        for live in dto.liveUsers?.items ?? [] {
            guard let mid = live.mid, let name = live.uname, seen.insert(mid).inserted else { continue }
            result.append(DynamicPortalUP(
                mid: mid,
                uname: name,
                faceURL: BiliURL.image(live.face, thumbnailWidth: 96),
                hasUpdate: true,
                isLive: true,
                roomId: live.roomId
            ))
        }
        for up in dto.upList ?? [] {
            guard let mid = up.mid, let name = up.uname, seen.insert(mid).inserted else { continue }
            result.append(DynamicPortalUP(
                mid: mid,
                uname: name,
                faceURL: BiliURL.image(up.face, thumbnailWidth: 96),
                hasUpdate: up.hasUpdate ?? false,
                isLive: liveMap[mid] != nil,
                roomId: liveMap[mid]
            ))
        }
        return result
    }

    static func likeDynamic(id: String, liked: Bool) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/dynamic/feed/dyn/thumb",
            form: [
                "dyn_id_str": id,
                "up": liked ? "1" : "2",
            ]
        )
    }

    static func publishTextDynamic(text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2000 else {
            throw APIError.server(code: -400, message: "请输入 1 到 2000 字的动态内容")
        }
        let csrf = try requireDynamicCSRFToken()
        let payload: [String: Any] = [
            "dyn_req": [
                "content": [
                    "contents": [
                        [
                            "raw_text": trimmed,
                            "type": 1,
                            "biz_id": "",
                        ],
                    ],
                ],
                "scene": 1,
                "meta": [
                    "app_meta": [
                        "from": "create.dynamic.web",
                        "mobi_app": "web",
                    ],
                ],
            ],
        ]
        try await postDynamicJSON("/x/dynamic/feed/create/dyn", csrf: csrf, payload: payload)
    }

    static func repostDynamic(id: String, text: String) async throws {
        let targetID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetID.isEmpty else {
            throw APIError.invalidURL
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2000 else {
            throw APIError.server(code: -400, message: "转发内容不能超过 2000 字")
        }
        let csrf = try requireDynamicCSRFToken()
        let contentText = trimmed.isEmpty ? "转发动态" : trimmed
        let payload: [String: Any] = [
            "dyn_req": [
                "content": [
                    "contents": [
                        [
                            "raw_text": contentText,
                            "type": 1,
                            "biz_id": "",
                        ],
                    ],
                ],
                "scene": 4,
                "meta": [
                    "app_meta": [
                        "from": "create.dynamic.web",
                        "mobi_app": "web",
                    ],
                ],
            ],
            "web_repost_src": [
                "dyn_id_str": targetID,
            ],
        ]
        try await postDynamicJSON("/x/dynamic/feed/create/dyn", csrf: csrf, payload: payload)
    }

    static func deleteDynamic(id: String) async throws {
        let targetID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetID.isEmpty else {
            throw APIError.invalidURL
        }
        let csrf = try requireDynamicCSRFToken()
        let payload: [String: Any] = [
            "dyn_id_str": targetID,
        ]
        try await postDynamicJSON("/x/dynamic/feed/remove/dyn", csrf: csrf, payload: payload)
    }

    static func opusDetail(id: String) async throws -> ArticleDocument {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw APIError.invalidURL
        }
        let query = QueryEncoder.encode([
            "id": trimmed,
            "timezone_offset": "-480",
            "features": opusFeatures,
        ])
        let json: SpaceJSON = try await HTTPClient.shared.get(
            "/x/polymer/web-dynamic/v1/opus/detail",
            query: query,
            headers: [
                "Referer": "https://www.bilibili.com/opus/\(trimmed)",
                "Origin": "https://www.bilibili.com",
            ]
        )
        return try parseOpusDocument(json, requestedID: trimmed, fallbackCVID: extractCVID(from: trimmed))
    }

    static func articleDetail(cvid: Int64) async throws -> ArticleDocument {
        guard cvid > 0 else {
            throw APIError.invalidURL
        }
        if let opus = try? await opusDetail(id: "cv\(cvid)") {
            return opus
        }
        let info: SpaceJSON = try await HTTPClient.shared.get(
            "/x/article/viewinfo",
            query: QueryEncoder.encode(["id": "\(cvid)"])
        )
        let title = info["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "专栏 cv\(cvid)"
        let authorName = info["author_name"]?.stringValue ?? "UP主"
        let authorMid = info["mid"]?.int64Value
        let coverURL = BiliURL.image(info["banner_url"]?.stringValue ?? info["image_urls"]?.arrayValue.first?.stringValue, thumbnailWidth: 1200)
        var blocks: [ArticleBlock] = []
        if let summary = info["summary"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            blocks.append(.paragraph(id: "cv-summary-\(cvid)", text: summary))
        }
        for (idx, item) in (info["image_urls"]?.arrayValue ?? []).enumerated() {
            if let url = BiliURL.image(item.stringValue, thumbnailWidth: 1200) {
                blocks.append(.image(id: "cv-img-\(cvid)-\(idx)", url: url, caption: nil))
            }
        }
        let stats = info["stats"]
        let isLiked = (info["like"]?.intValue ?? 0) == 1
        return ArticleDocument(
            id: "cv\(cvid)",
            opusID: nil,
            cvid: cvid,
            title: title,
            authorMid: authorMid,
            authorName: authorName,
            authorAvatar: nil,
            pubTimeText: "",
            coverURL: coverURL,
            blocks: blocks,
            commentIDStr: "\(cvid)",
            commentType: 12,
            likeCount: stats?["like"]?.intValue ?? 0,
            isLiked: isLiked,
            commentCount: stats?["reply"]?.intValue ?? 0,
            shareURL: URL(string: "https://www.bilibili.com/read/cv\(cvid)")
        )
    }

    static func parseSpaceDynamicPage(from json: SpaceJSON) -> DynamicsPage {
        let items = (json["items"]?.arrayValue ?? []).compactMap(parseDynamicPostFromSpaceJSON)
        let offset = json["offset"]?.stringValue ?? ""
        let hasMore = json["has_more"]?.boolValue ?? false
        return DynamicsPage(items: items, offset: offset, hasMore: hasMore)
    }

    private static func requireDynamicCSRFToken() throws -> String {
        guard let cookie = KeychainStore.load(.loginCookie) else {
            throw APIError.server(code: -101, message: "请先登录")
        }
        for pair in cookie.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0].trimmingCharacters(in: .whitespaces) == "bili_jct" {
                let token = parts[1].trimmingCharacters(in: .whitespaces)
                if !token.isEmpty { return token }
            }
        }
        throw APIError.server(code: -101, message: "登录凭证缺失，请重新登录")
    }

    private static func postDynamicJSON(_ path: String, csrf: String, payload: [String: Any]) async throws {
        let body = try JSONSerialization.data(withJSONObject: payload)
        let query = QueryEncoder.encode(["csrf": csrf])
        do {
            let _: EmptyPayload = try await HTTPClient.shared.postJSON(
                path,
                query: query,
                body: body,
                base: HTTPClient.apiBase
            )
        } catch APIError.emptyData {
            // HTTPClient.postJSON verifies code == 0 before unwrapping; remove/create endpoints may return null data.
        }
    }

    private static func mapDynamics(_ dto: DynamicsFeedDTO) -> DynamicsPage {
        let posts = (dto.items ?? []).compactMap(mapDynamicItem)
        return DynamicsPage(
            items: posts,
            offset: dto.offset ?? "",
            hasMore: dto.hasMore ?? false
        )
    }

    private static func mapDynamicItem(_ item: DynamicsItemDTO) -> DynamicPost? {
        guard let id = item.idStr, !id.isEmpty else { return nil }
        let author = item.modules?.moduleAuthor
        let dyn = item.modules?.moduleDynamic
        let stat = item.modules?.moduleStat
        let authorName = author?.name ?? "UP主"
        let authorAvatar = BiliURL.image(author?.face, thumbnailWidth: 96)

        let video = mapArchive(dyn?.major?.archive, authorName: authorName, authorAvatar: authorAvatar)

        let drawPics = (dyn?.major?.draw?.items ?? []).compactMap { BiliURL.image($0.src, thumbnailWidth: 640) }
        let opusPics = (dyn?.major?.opus?.pics ?? []).compactMap { BiliURL.image($0.url, thumbnailWidth: 640) }
        let articlePics = (dyn?.major?.article?.covers ?? []).compactMap { BiliURL.image($0, thumbnailWidth: 640) }
        let pictures = !drawPics.isEmpty ? drawPics : (!opusPics.isEmpty ? opusPics : articlePics)

        let rawText = dyn?.desc?.text
            ?? dyn?.major?.opus?.summary?.text
            ?? dyn?.major?.article?.desc
            ?? ""
        let baseTime = [author?.pubTime, author?.pubAction]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let timeLabel = [baseTime, Formatters.ipLocation(author?.pubLocationText)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        let articleID: Int64? = {
            if let v = dyn?.major?.article?.id?.value, v > 0 { return Int64(v) }
            if let cv = extractCVID(from: dyn?.major?.opus?.jumpURL) { return cv }
            if let cv = extractCVID(from: dyn?.major?.article?.jumpURL) { return cv }
            return nil
        }()

        let opusID: String? = {
            if let opus = dyn?.major?.opus {
                if let extracted = extractOpusID(from: opus.jumpURL) {
                    return extracted
                }
                return id
            }
            if let article = dyn?.major?.article {
                if let extracted = extractOpusID(from: article.jumpURL) {
                    return extracted
                }
                if let aid = article.id?.value, aid > 0 {
                    return "cv\(aid)"
                }
            }
            return nil
        }()

        let articleTitle: String? = {
            let candidates = [dyn?.major?.article?.title, dyn?.major?.opus?.title]
            for raw in candidates {
                if let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                    return trimmed
                }
            }
            return nil
        }()

        let directCommerce = isCommerceAdditionalType(dyn?.additional?.type)
        let origCommerce = isCommerceAdditionalType(item.orig?.modules?.moduleDynamic?.additional?.type)

        let orig: DynamicOrigPost? = item.orig.flatMap { origItem in
            let origAuthor = origItem.modules?.moduleAuthor?.name ?? "UP主"
            let origAvatar = BiliURL.image(origItem.modules?.moduleAuthor?.face, thumbnailWidth: 96)
            let origDyn = origItem.modules?.moduleDynamic
            let origText = (origDyn?.desc?.text ?? origDyn?.major?.opus?.summary?.text ?? origDyn?.major?.article?.desc ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let origVideo = mapArchive(origDyn?.major?.archive, authorName: origAuthor, authorAvatar: origAvatar)
            let origDrawPics = (origDyn?.major?.draw?.items ?? []).compactMap { BiliURL.image($0.src, thumbnailWidth: 480) }
            let origOpusPics = (origDyn?.major?.opus?.pics ?? []).compactMap { BiliURL.image($0.url, thumbnailWidth: 480) }
            let origArticlePics = (origDyn?.major?.article?.covers ?? []).compactMap { BiliURL.image($0, thumbnailWidth: 480) }
            let origPictures = !origDrawPics.isEmpty ? origDrawPics : (!origOpusPics.isEmpty ? origOpusPics : origArticlePics)
            let origArticleID: Int64? = {
                if let v = origDyn?.major?.article?.id?.value, v > 0 { return Int64(v) }
                if let cv = extractCVID(from: origDyn?.major?.opus?.jumpURL) { return cv }
                return nil
            }()
            let origOpusID: String? = {
                if let opus = origDyn?.major?.opus {
                    return extractOpusID(from: opus.jumpURL) ?? origItem.idStr
                }
                if let aid = origArticleID {
                    return "cv\(aid)"
                }
                return nil
            }()
            let origArticleTitle: String? = {
                for raw in [origDyn?.major?.article?.title, origDyn?.major?.opus?.title] {
                    if let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                        return trimmed
                    }
                }
                return nil
            }()
            guard !origText.isEmpty || origVideo != nil || !origPictures.isEmpty || origArticleTitle != nil else { return nil }
            return DynamicOrigPost(
                id: origItem.idStr,
                authorMid: origItem.modules?.moduleAuthor?.mid,
                authorName: origAuthor,
                text: origText,
                video: origVideo,
                pictures: origPictures,
                opusID: origOpusID,
                articleID: origArticleID,
                articleTitle: origArticleTitle
            )
        }

        return DynamicPost(
            id: id,
            authorMid: author?.mid,
            authorName: authorName,
            authorAvatar: authorAvatar,
            pubTimeText: timeLabel,
            text: rawText.trimmingCharacters(in: .whitespacesAndNewlines),
            video: video,
            pictures: pictures,
            orig: orig,
            likeCount: stat?.like?.count ?? 0,
            isLiked: stat?.like?.status ?? false,
            commentCount: stat?.comment?.count ?? 0,
            forwardCount: stat?.forward?.count ?? 0,
            commentIDStr: item.basic?.commentIDStr,
            commentType: item.basic?.commentType?.value ?? 17,
            opusID: opusID,
            articleID: articleID,
            articleTitle: articleTitle,
            isCommerce: directCommerce || origCommerce
        )
    }

    private static func parseDynamicPostFromSpaceJSON(_ item: SpaceJSON) -> DynamicPost? {
        guard let id = item["id_str"]?.stringValue, !id.isEmpty else { return nil }
        let modules = item["modules"]
        let author = modules?["module_author"]
        let dyn = modules?["module_dynamic"]
        let stat = modules?["module_stat"]
        let basic = item["basic"]

        let authorName = author?["name"]?.stringValue ?? "UP主"
        let authorAvatar = BiliURL.image(author?["face"]?.stringValue, thumbnailWidth: 96)
        let baseTime = [author?["pub_time"]?.stringValue, author?["pub_action"]?.stringValue]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let timeLabel = [baseTime, Formatters.ipLocation(author?["pub_location_text"]?.stringValue)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        let major = dyn?["major"]
        let video = mapArchiveFromSpaceJSON(major?["archive"], authorName: authorName, authorAvatar: authorAvatar)

        let drawPics = (major?["draw"]?["items"]?.arrayValue ?? []).compactMap {
            BiliURL.image($0["src"]?.stringValue, thumbnailWidth: 640)
        }
        let opusPics = (major?["opus"]?["pics"]?.arrayValue ?? []).compactMap {
            BiliURL.image($0["url"]?.stringValue, thumbnailWidth: 640)
        }
        let articlePics = (major?["article"]?["covers"]?.arrayValue ?? []).compactMap {
            BiliURL.image($0.stringValue, thumbnailWidth: 640)
        }
        let pictures = !drawPics.isEmpty ? drawPics : (!opusPics.isEmpty ? opusPics : articlePics)

        let rawText = dyn?["desc"]?["text"]?.stringValue
            ?? major?["opus"]?["summary"]?["text"]?.stringValue
            ?? major?["article"]?["desc"]?.stringValue
            ?? ""

        let articleID: Int64? = {
            if let v = major?["article"]?["id"]?.int64Value, v > 0 { return v }
            if let cv = extractCVID(from: major?["opus"]?["jump_url"]?.stringValue) { return cv }
            if let cv = extractCVID(from: major?["article"]?["jump_url"]?.stringValue) { return cv }
            return nil
        }()

        let opusID: String? = {
            if let opus = major?["opus"] {
                return extractOpusID(from: opus["jump_url"]?.stringValue) ?? id
            }
            if let article = major?["article"] {
                if let extracted = extractOpusID(from: article["jump_url"]?.stringValue) {
                    return extracted
                }
                if let aid = article["id"]?.int64Value, aid > 0 {
                    return "cv\(aid)"
                }
            }
            return nil
        }()

        let articleTitle: String? = {
            for raw in [major?["article"]?["title"]?.stringValue, major?["opus"]?["title"]?.stringValue] {
                if let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                    return trimmed
                }
            }
            return nil
        }()

        let directCommerce = isCommerceAdditionalType(dyn?["additional"]?["type"]?.stringValue)
        let origItem = item["orig"]
        let origCommerce = isCommerceAdditionalType(origItem?["modules"]?["module_dynamic"]?["additional"]?["type"]?.stringValue)

        let orig: DynamicOrigPost? = origItem.flatMap { rawOrig in
            let oModules = rawOrig["modules"]
            let oAuthor = oModules?["module_author"]
            let oDyn = oModules?["module_dynamic"]
            let oMajor = oDyn?["major"]
            let oName = oAuthor?["name"]?.stringValue ?? "UP主"
            let oAvatar = BiliURL.image(oAuthor?["face"]?.stringValue, thumbnailWidth: 96)
            let oText = (oDyn?["desc"]?["text"]?.stringValue
                ?? oMajor?["opus"]?["summary"]?["text"]?.stringValue
                ?? oMajor?["article"]?["desc"]?.stringValue
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let oVideo = mapArchiveFromSpaceJSON(oMajor?["archive"], authorName: oName, authorAvatar: oAvatar)
            let oDraw = (oMajor?["draw"]?["items"]?.arrayValue ?? []).compactMap { BiliURL.image($0["src"]?.stringValue, thumbnailWidth: 480) }
            let oOpus = (oMajor?["opus"]?["pics"]?.arrayValue ?? []).compactMap { BiliURL.image($0["url"]?.stringValue, thumbnailWidth: 480) }
            let oPics = !oDraw.isEmpty ? oDraw : oOpus
            let oArticleID = oMajor?["article"]?["id"]?.int64Value ?? extractCVID(from: oMajor?["opus"]?["jump_url"]?.stringValue)
            let oOpusID: String? = {
                if let opus = oMajor?["opus"] {
                    return extractOpusID(from: opus["jump_url"]?.stringValue) ?? rawOrig["id_str"]?.stringValue
                }
                return oArticleID.map { "cv\($0)" }
            }()
            let oTitle = [oMajor?["article"]?["title"]?.stringValue, oMajor?["opus"]?["title"]?.stringValue]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            guard !oText.isEmpty || oVideo != nil || !oPics.isEmpty || oTitle != nil else { return nil }
            return DynamicOrigPost(
                id: rawOrig["id_str"]?.stringValue,
                authorMid: oAuthor?["mid"]?.int64Value,
                authorName: oName,
                text: oText,
                video: oVideo,
                pictures: oPics,
                opusID: oOpusID,
                articleID: oArticleID,
                articleTitle: oTitle
            )
        }

        return DynamicPost(
            id: id,
            authorMid: author?["mid"]?.int64Value,
            authorName: authorName,
            authorAvatar: authorAvatar,
            pubTimeText: timeLabel,
            text: rawText.trimmingCharacters(in: .whitespacesAndNewlines),
            video: video,
            pictures: pictures,
            orig: orig,
            likeCount: stat?["like"]?["count"]?.intValue ?? 0,
            isLiked: stat?["like"]?["status"]?.boolValue ?? false,
            commentCount: stat?["comment"]?["count"]?.intValue ?? 0,
            forwardCount: stat?["forward"]?["count"]?.intValue ?? 0,
            commentIDStr: basic?["comment_id_str"]?.stringValue,
            commentType: basic?["comment_type"]?.intValue ?? 17,
            opusID: opusID,
            articleID: articleID,
            articleTitle: articleTitle,
            isCommerce: directCommerce || origCommerce
        )
    }

    private static func mapArchiveFromSpaceJSON(_ arc: SpaceJSON?, authorName: String, authorAvatar: URL?) -> VideoCard? {
        guard let arc, let bvid = arc["bvid"]?.stringValue, !bvid.isEmpty else { return nil }
        return VideoCard(
            bvid: bvid,
            title: arc["title"]?.stringValue ?? bvid,
            coverURL: BiliURL.image(arc["cover"]?.stringValue, thumbnailWidth: 640),
            duration: parseDuration(arc["duration_text"]?.stringValue),
            ownerName: authorName,
            ownerFaceURL: authorAvatar,
            views: parseCompactCount(arc["stat"]?["play"]?.stringValue),
            danmakus: parseCompactCount(arc["stat"]?["danmaku"]?.stringValue),
            aid: arc["aid"]?.int64Value
        )
    }

    private static func parseOpusDocument(_ json: SpaceJSON, requestedID: String, fallbackCVID: Int64?) throws -> ArticleDocument {
        guard let item = json["item"] else {
            throw APIError.emptyData
        }
        let idStr = item["id_str"]?.stringValue ?? requestedID
        let basic = item["basic"]
        let modules = item["modules"]?.arrayValue ?? []

        var title = basic?["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var authorMid: Int64?
        var authorName = "UP主"
        var authorAvatar: URL?
        var pubTimeText = ""
        var coverURL: URL?
        var blocks: [ArticleBlock] = []
        var likeCount = 0
        var isLiked = false
        var commentCount = 0

        for module in modules {
            let moduleType = module["module_type"]?.stringValue ?? ""
            switch moduleType {
            case "MODULE_TYPE_TITLE":
                if let text = module["module_title"]?["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    title = text
                }
            case "MODULE_TYPE_AUTHOR":
                let author = module["module_author"]
                authorMid = author?["mid"]?.int64Value
                if let name = author?["name"]?.stringValue, !name.isEmpty {
                    authorName = name
                }
                authorAvatar = BiliURL.image(author?["face"]?.stringValue, thumbnailWidth: 96)
                pubTimeText = [author?["pub_time"]?.stringValue, author?["pub_action"]?.stringValue]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            case "MODULE_TYPE_TOP":
                let pics = module["module_top"]?["display"]?["album"]?["pics"]?.arrayValue ?? []
                if coverURL == nil, let first = pics.first?["url"]?.stringValue {
                    coverURL = BiliURL.image(first, thumbnailWidth: 1200)
                }
                if pics.count > 1 {
                    for (idx, pic) in pics.dropFirst().enumerated() {
                        if let url = BiliURL.image(pic["url"]?.stringValue, thumbnailWidth: 1200) {
                            blocks.append(.image(id: "top-pic-\(idx)", url: url, caption: nil))
                        }
                    }
                }
            case "MODULE_TYPE_CONTENT":
                let paragraphs = module["module_content"]?["paragraphs"]?.arrayValue ?? []
                for (index, para) in paragraphs.enumerated() {
                    let paraType = para["para_type"]?.intValue ?? 1
                    switch paraType {
                    case 1:
                        let extracted = extractParagraphText(from: para["text"])
                        if !extracted.text.isEmpty {
                            if extracted.isHeading {
                                blocks.append(.heading(id: "p-\(index)", text: extracted.text))
                            } else {
                                blocks.append(.paragraph(id: "p-\(index)", text: extracted.text))
                            }
                        }
                    case 2:
                        let pics = para["pic"]?["pics"]?.arrayValue ?? []
                        if !pics.isEmpty {
                            for (picIdx, pic) in pics.enumerated() {
                                if let url = BiliURL.image(pic["url"]?.stringValue, thumbnailWidth: 1200) {
                                    let caption = pic["caption"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                                    blocks.append(.image(
                                        id: "p-\(index)-img-\(picIdx)",
                                        url: url,
                                        caption: (caption?.isEmpty == false) ? caption : nil
                                    ))
                                }
                            }
                        } else if let single = BiliURL.image(para["pic"]?["url"]?.stringValue, thumbnailWidth: 1200) {
                            blocks.append(.image(id: "p-\(index)-img", url: single, caption: nil))
                        }
                    case 3:
                        blocks.append(.divider(id: "p-\(index)-div"))
                    case 4:
                        let quoteSource = para["blockquote"] ?? para["text"]
                        let quoteText = extractParagraphText(from: quoteSource).text
                        if !quoteText.isEmpty {
                            blocks.append(.quote(id: "p-\(index)-quote", text: quoteText))
                        }
                    case 5:
                        let listItems = para["list"]?["items"]?.arrayValue ?? []
                        let style = para["list"]?["style"]?.intValue ?? 2
                        for (itemIdx, listItem) in listItems.enumerated() {
                            let itemText = extractNodesText(listItem["nodes"]?.arrayValue ?? []).text
                            if !itemText.isEmpty {
                                let prefix = style == 1 ? "\(itemIdx + 1). " : "• "
                                blocks.append(.paragraph(id: "p-\(index)-li-\(itemIdx)", text: prefix + itemText))
                            }
                        }
                    case 6:
                        let card = para["link_card"]?["card"]
                        let cardTitle = card?["ugc"]?["title"]?.stringValue
                            ?? card?["common"]?["title"]?.stringValue
                            ?? card?["opus"]?["title"]?.stringValue
                        if let cardTitle, !cardTitle.isEmpty {
                            blocks.append(.quote(id: "p-\(index)-card", text: cardTitle))
                        }
                    case 7:
                        if let code = para["code"]?["content"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
                            blocks.append(.quote(id: "p-\(index)-code", text: code))
                        }
                    default:
                        let fallback = extractParagraphText(from: para["text"]).text
                        if !fallback.isEmpty {
                            blocks.append(.paragraph(id: "p-\(index)-other", text: fallback))
                        }
                    }
                }
            case "MODULE_TYPE_STAT":
                let stat = module["module_stat"]
                likeCount = stat?["like"]?["count"]?.intValue ?? likeCount
                isLiked = stat?["like"]?["status"]?.boolValue ?? isLiked
                commentCount = stat?["comment"]?["count"]?.intValue ?? commentCount
            default:
                break
            }
        }

        let resolvedCVID = fallbackCVID ?? extractCVID(from: basic?["jump_url"]?.stringValue)
        let resolvedOpusID = idStr.hasPrefix("cv") ? nil : idStr
        let shareURL: URL? = {
            if let resolvedOpusID, !resolvedOpusID.isEmpty {
                return URL(string: "https://www.bilibili.com/opus/\(resolvedOpusID)")
            }
            if let resolvedCVID {
                return URL(string: "https://www.bilibili.com/read/cv\(resolvedCVID)")
            }
            return nil
        }()

        let commentIDStr = basic?["comment_id_str"]?.stringValue ?? resolvedCVID.map(String.init) ?? resolvedOpusID
        let commentType = basic?["comment_type"]?.intValue ?? (resolvedCVID != nil ? 12 : 11)

        return ArticleDocument(
            id: idStr,
            opusID: resolvedOpusID,
            cvid: resolvedCVID,
            title: title,
            authorMid: authorMid,
            authorName: authorName,
            authorAvatar: authorAvatar,
            pubTimeText: pubTimeText,
            coverURL: coverURL,
            blocks: blocks,
            commentIDStr: commentIDStr,
            commentType: commentType,
            likeCount: likeCount,
            isLiked: isLiked,
            commentCount: commentCount,
            shareURL: shareURL
        )
    }

    private static func extractParagraphText(from textNode: SpaceJSON?) -> (text: String, isHeading: Bool) {
        guard let textNode else { return ("", false) }
        if let nodes = textNode["nodes"]?.arrayValue, !nodes.isEmpty {
            return extractNodesText(nodes)
        }
        if let raw = textNode["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return (raw, false)
        }
        return ("", false)
    }

    private static func extractNodesText(_ nodes: [SpaceJSON]) -> (text: String, isHeading: Bool) {
        var chunks: [String] = []
        var maxFontSize = 0
        var hasBold = false
        for node in nodes {
            if let word = node["word"] {
                if let words = word["words"]?.stringValue {
                    chunks.append(words)
                }
                if let size = word["font_size"]?.intValue {
                    maxFontSize = max(maxFontSize, size)
                }
                if word["style"]?["bold"]?.boolValue == true {
                    hasBold = true
                }
            } else if let rich = node["rich"] {
                if let text = rich["text"]?.stringValue ?? rich["orig_text"]?.stringValue {
                    chunks.append(text)
                }
            } else if let link = node["link"] {
                if let text = link["show_text"]?.stringValue ?? link["link"]?.stringValue {
                    chunks.append(text)
                }
            } else if let emote = node["emote"] {
                if let text = emote["text"]?.stringValue {
                    chunks.append(text)
                }
            } else if let formula = node["formula"] {
                if let latex = formula["latex_content"]?.stringValue {
                    chunks.append(latex)
                }
            }
        }
        let joined = chunks.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        let isHeading = maxFontSize >= 20 || (maxFontSize >= 18 && hasBold && joined.count <= 40)
        return (joined, isHeading)
    }

    private static func isCommerceAdditionalType(_ type: String?) -> Bool {
        guard let upper = type?.uppercased(), !upper.isEmpty else { return false }
        return upper.contains("GOODS") || upper.contains("COMMON")
    }

    private static func extractOpusID(from urlString: String?) -> String? {
        guard let urlString, !urlString.isEmpty else { return nil }
        if let range = urlString.range(of: #"/opus/(\d+)"#, options: .regularExpression) {
            let match = urlString[range]
            if let last = match.split(separator: "/").last {
                return String(last)
            }
        }
        return nil
    }

    private static func extractCVID(from raw: String?) -> Int64? {
        guard let raw, !raw.isEmpty else { return nil }
        if let range = raw.range(of: #"cv(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
            let digits = raw[range].dropFirst(2)
            return Int64(digits)
        }
        return nil
    }

    private static func mapArchive(_ arc: DynamicsItemDTO.ArchiveDTO?, authorName: String, authorAvatar: URL?) -> VideoCard? {
        guard let arc, let bvid = arc.bvid, !bvid.isEmpty else { return nil }
        return VideoCard(
            bvid: bvid,
            title: arc.title ?? bvid,
            coverURL: BiliURL.image(arc.cover, thumbnailWidth: 640),
            duration: parseDuration(arc.durationText),
            ownerName: authorName,
            ownerFaceURL: authorAvatar,
            views: parseCompactCount(arc.stat?.play),
            danmakus: parseCompactCount(arc.stat?.danmaku),
            aid: arc.aid.map { Int64($0.value) }
        )
    }

    private static func parseDuration(_ text: String?) -> Int {
        MediaDurationParser.seconds(from: text)
    }

    private static func parseCompactCount(_ text: String?) -> Int {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return 0
        }
        let cleaned = raw.replacingOccurrences(of: ",", with: "")
        if cleaned.hasSuffix("亿"), let val = Double(cleaned.dropLast()) {
            return Int(exactly: (val * 100_000_000).rounded(.towardZero)) ?? 0
        }
        if cleaned.hasSuffix("万"), let val = Double(cleaned.dropLast()) {
            return Int(exactly: (val * 10_000).rounded(.towardZero)) ?? 0
        }
        return Int(cleaned) ?? 0
    }
}
