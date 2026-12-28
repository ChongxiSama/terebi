import Foundation

struct LiveRoomCard: Identifiable, Hashable, Sendable {
    let roomId: Int64
    let uid: Int64?
    let title: String
    let coverURL: URL?
    let uname: String
    let faceURL: URL?
    let online: Int
    let areaName: String

    init(
        roomId: Int64,
        uid: Int64? = nil,
        title: String,
        coverURL: URL?,
        uname: String,
        faceURL: URL?,
        online: Int,
        areaName: String
    ) {
        self.roomId = roomId
        self.uid = uid
        self.title = title
        self.coverURL = coverURL
        self.uname = uname
        self.faceURL = faceURL
        self.online = online
        self.areaName = areaName
    }

    var id: Int64 { roomId }
}

struct LiveAreaGroup: Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
}

struct LiveQualityOption: Identifiable, Hashable, Sendable {
    let qn: Int
    let desc: String
    var id: Int { qn }
}

struct LiveStreamResult: Sendable, Equatable {
    let roomId: Int64
    let isLive: Bool
    let urls: [URL]
    let currentQn: Int
    let qualities: [LiveQualityOption]

    init(
        roomId: Int64 = 0,
        isLive: Bool = true,
        urls: [URL],
        currentQn: Int,
        qualities: [LiveQualityOption]
    ) {
        self.roomId = roomId
        self.isLive = isLive
        self.urls = urls
        self.currentQn = currentQn
        self.qualities = qualities
    }
}

struct LiveRoomDetail: Sendable, Equatable {
    let roomId: Int64
    let uid: Int64
    let title: String
    let uname: String
    let faceURL: URL?
    let coverURL: URL?
    let online: Int
    let areaName: String
    let isLive: Bool
}

struct LiveDanmakuHost: Sendable, Equatable {
    let host: String
    let port: Int
    let wssPort: Int
    let wsPort: Int
}

struct LiveDanmakuAuth: Sendable, Equatable {
    let token: String
    let hostList: [LiveDanmakuHost]
}

struct LiveEmoticon: Identifiable, Hashable, Sendable {
    let id: String
    let unique: String
    let emoji: String
    let url: URL?
    let pkgName: String
    let width: Int
    let height: Int
}

struct LiveSuperChat: Identifiable, Sendable, Equatable {
    let id: String
    let uid: Int64
    let nickname: String
    let faceURL: URL?
    let text: String
    let price: Int
    let backgroundColorHex: String
    let backgroundBottomColorHex: String
    let expiresAt: Date
}

struct LiveChatMessage: Identifiable, Sendable, Equatable {
    enum Source: Sendable, Equatable {
        case realtime, history, local
    }

    let id: String
    let hasServerID: Bool
    let timestamp: TimeInterval
    var source: Source
    let uid: Int64
    let nickname: String
    let text: String
    let timeText: String
    let colorHex: UInt32
    let isSuperChat: Bool
    let price: Int
    let medalName: String?
    let medalLevel: Int
    let unameColor: String?
    let emoticonURL: URL?
    let backgroundColorHex: String?
    var isSelf: Bool

    init(
        id: String?,
        uid: Int64 = 0,
        nickname: String,
        text: String,
        timeText: String = "",
        colorHex: UInt32 = 0xFFFFFF,
        isSuperChat: Bool = false,
        price: Int = 0,
        medalName: String? = nil,
        medalLevel: Int = 0,
        unameColor: String? = nil,
        emoticonURL: URL? = nil,
        backgroundColorHex: String? = nil,
        isSelf: Bool = false,
        timestamp: TimeInterval = Date().timeIntervalSince1970,
        source: Source = .realtime
    ) {
        if let id, !id.isEmpty {
            self.id = id
            hasServerID = true
        } else {
            self.id = source == .history
                ? "hist-\(uid)-\(timestamp)-\(text)-\(emoticonURL?.absoluteString ?? "")"
                : UUID().uuidString
            hasServerID = false
        }
        self.timestamp = timestamp
        self.source = source
        self.uid = uid
        self.nickname = nickname
        self.text = text
        self.timeText = timeText
        self.colorHex = colorHex
        self.isSuperChat = isSuperChat
        self.price = price
        self.medalName = medalName
        self.medalLevel = medalLevel
        self.unameColor = unameColor
        self.emoticonURL = emoticonURL
        self.backgroundColorHex = backgroundColorHex
        self.isSelf = isSelf
    }
}

struct BangumiCard: Identifiable, Hashable, Sendable {
    let seasonId: Int64
    let title: String
    let coverURL: URL?
    let indexShow: String
    let score: String?
    let badge: String?

    init(
        seasonId: Int64,
        title: String,
        coverURL: URL?,
        indexShow: String,
        score: String?,
        badge: String? = nil
    ) {
        self.seasonId = seasonId
        self.title = title
        self.coverURL = coverURL
        self.indexShow = indexShow
        self.score = score
        self.badge = badge
    }

    var id: Int64 { seasonId }
}

struct BangumiEpisode: Identifiable, Hashable, Sendable {
    let id: Int64
    let aid: Int64
    let cid: Int64
    let bvid: String
    let title: String
    let longTitle: String
    let badge: String?
    let coverURL: URL?

    init(
        id: Int64,
        aid: Int64,
        cid: Int64,
        bvid: String,
        title: String,
        longTitle: String,
        badge: String? = nil,
        coverURL: URL? = nil
    ) {
        self.id = id
        self.aid = aid
        self.cid = cid
        self.bvid = bvid
        self.title = title
        self.longTitle = longTitle
        self.badge = badge
        self.coverURL = coverURL
    }
}

struct BangumiSeasonRef: Identifiable, Hashable, Sendable {
    let seasonId: Int64
    let seasonTitle: String
    var id: Int64 { seasonId }
}

struct BangumiDetail: Sendable {
    let seasonId: Int64
    let title: String
    let coverURL: URL?
    let evaluate: String
    let score: Double?
    let ratingCount: Int?
    let indexShow: String?
    let seasons: [BangumiSeasonRef]
    let episodes: [BangumiEpisode]
}

struct BangumiTimelineDay: Identifiable, Sendable {
    let id: String
    let dateLabel: String
    let dayOfWeek: Int
    let isToday: Bool
    let episodes: [BangumiTimelineEpisode]
}

struct BangumiTimelineEpisode: Identifiable, Hashable, Sendable {
    let id: String
    let seasonId: Int64
    let title: String
    let coverURL: URL?
    let pubIndex: String
    let pubTime: String
}

struct BangumiPlaybackContext: Hashable, Sendable {
    let seasonId: Int64
    let seasonTitle: String
    let episodes: [BangumiEpisode]
    let initialEpisodeId: Int64
}

private struct LiveListResponseDTO: Decodable {
    let list: [LiveRoomDTO]?
    let hasMore: Int?

    enum CodingKeys: String, CodingKey {
        case list
        case hasMore = "has_more"
    }

    struct LiveRoomDTO: Decodable {
        let roomid: Int64?
        let uid: Int64?
        let title: String?
        let cover: String?
        let userCover: String?
        let systemCover: String?
        let areaV2Name: String?
        let uname: String?
        let face: String?
        let online: Int?
        let areaName: String?

        enum CodingKeys: String, CodingKey {
            case roomid, uid, title, cover, uname, face, online
            case userCover = "user_cover"
            case systemCover = "system_cover"
            case areaV2Name = "area_v2_name"
            case areaName = "area_name"
        }
    }
}

private struct LiveRoomPlayInfoDTO: Decodable {
    let roomId: Int64?
    let liveStatus: Int?
    let playurlInfo: PlayURLInfoDTO?

    enum CodingKeys: String, CodingKey {
        case roomId = "room_id"
        case liveStatus = "live_status"
        case playurlInfo = "playurl_info"
    }

    struct PlayURLInfoDTO: Decodable {
        let playurl: PlayURLDTO?
    }

    struct PlayURLDTO: Decodable {
        let stream: [StreamDTO]?
        let gQnDesc: [QnDescDTO]?

        enum CodingKeys: String, CodingKey {
            case stream
            case gQnDesc = "g_qn_desc"
        }
    }

    struct QnDescDTO: Decodable {
        let qn: Int
        let desc: String
    }

    struct StreamDTO: Decodable {
        let protocolName: String?
        let format: [FormatDTO]?

        enum CodingKeys: String, CodingKey {
            case protocolName = "protocol_name"
            case format
        }
    }

    struct FormatDTO: Decodable {
        let formatName: String?
        let codec: [CodecDTO]?

        enum CodingKeys: String, CodingKey {
            case formatName = "format_name"
            case codec
        }
    }

    struct CodecDTO: Decodable {
        let codecName: String?
        let currentQn: Int?
        let acceptQn: [Int]?
        let baseURL: String?
        let urlInfo: [URLInfoDTO]?

        enum CodingKeys: String, CodingKey {
            case codecName = "codec_name"
            case currentQn = "current_qn"
            case acceptQn = "accept_qn"
            case baseURL = "base_url"
            case urlInfo = "url_info"
        }
    }

    struct URLInfoDTO: Decodable {
        let host: String?
        let extra: String?
    }
}

private struct BangumiIndexResponseDTO: Decodable {
    let list: [ItemDTO]?
    let hasNext: Int?

    enum CodingKeys: String, CodingKey {
        case list
        case hasNext = "has_next"
    }

    struct ItemDTO: Decodable {
        let seasonId: Int64?
        let title: String?
        let cover: String?
        let indexShow: String?
        let score: String?

        enum CodingKeys: String, CodingKey {
            case title, cover, score
            case seasonId = "season_id"
            case indexShow = "index_show"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            seasonId = try container.decodeIfPresent(Int64.self, forKey: .seasonId)
            title = try container.decodeIfPresent(String.self, forKey: .title)
            cover = try container.decodeIfPresent(String.self, forKey: .cover)
            indexShow = try container.decodeIfPresent(String.self, forKey: .indexShow)
            if let text = try? container.decodeIfPresent(String.self, forKey: .score) {
                score = text
            } else if let number = try? container.decodeIfPresent(Double.self, forKey: .score) {
                score = String(number)
            } else if let integer = try? container.decodeIfPresent(Int.self, forKey: .score) {
                score = String(integer)
            } else {
                score = nil
            }
        }
    }
}

private struct BangumiDetailResponseDTO: Decodable {
    let seasonId: Int64?
    let title: String?
    let cover: String?
    let evaluate: String?
    let rating: RatingDTO?
    let newEp: NewEpDTO?
    let seasons: [SeasonRefDTO]?
    let episodes: [EpisodeDTO]?

    enum CodingKeys: String, CodingKey {
        case title, cover, evaluate, rating, seasons, episodes
        case seasonId = "season_id"
        case newEp = "new_ep"
    }

    struct RatingDTO: Decodable {
        let score: Double?
        let count: Int?
    }

    struct NewEpDTO: Decodable {
        let desc: String?
    }

    struct SeasonRefDTO: Decodable {
        let seasonId: Int64?
        let seasonTitle: String?

        enum CodingKeys: String, CodingKey {
            case seasonId = "season_id"
            case seasonTitle = "season_title"
        }
    }

    struct EpisodeDTO: Decodable {
        let id: Int64?
        let aid: Int64?
        let cid: Int64?
        let bvid: String?
        let title: String?
        let longTitle: String?
        let badge: String?
        let cover: String?

        enum CodingKeys: String, CodingKey {
            case id, aid, cid, bvid, title, badge, cover
            case longTitle = "long_title"
        }
    }
}

private struct SearchUsersResponseDTO: Decodable {
    let result: [UserDTO]?
    let page: Int?
    let numPages: Int?
    let numResults: Int?

    struct UserDTO: Decodable {
        let mid: Int64?
        let uname: String?
        let upic: String?
        let usign: String?
    }
}

private struct SearchBangumiResponseDTO: Decodable {
    let result: [ItemDTO]?
    let page: Int?
    let numPages: Int?
    let numResults: Int?

    struct ItemDTO: Decodable {
        let seasonId: Int64?
        let title: String?
        let cover: String?
        let indexShow: String?

        enum CodingKeys: String, CodingKey {
            case title, cover
            case seasonId = "season_id"
            case indexShow = "index_show"
        }
    }
}

private struct SuggestResponseDTO: Decodable {
    let result: ResultDTO?

    struct ResultDTO: Decodable {
        let tag: [TagDTO]?
    }

    struct TagDTO: Decodable {
        let value: String?
    }
}

extension BiliAPI {
    private static let liveBase = "https://api.live.bilibili.com"
    private static let liveHeaders = ["Referer": "https://live.bilibili.com/"]

    static func liveRooms(page: Int = 1) async throws -> [LiveRoomCard] {
        try await liveRoomsPage(page: page).items
    }

    static func liveRoomsPage(
        page: Int = 1,
        parentAreaId: Int = 0,
        areaId: Int = 0,
        client: HTTPClient = .shared,
        webID: LiveWebID = .shared,
        sign: @Sendable ([String: String]) async -> String = { await WBISigner.shared.sign($0) }
    ) async throws -> (items: [LiveRoomCard], hasMore: Bool) {
        guard page > 0, parentAreaId >= 0, areaId >= 0 else { throw APIError.invalidURL }
        try Task.checkCancellation()
        let headers = ["Referer": "https://live.bilibili.com/", "Origin": "https://live.bilibili.com"]
        let isRecommendation = parentAreaId == 0 && areaId == 0
        var didRefresh = false
        let dto: LiveListResponseDTO
        while true {
            let id = isRecommendation ? nil : try await webID.value()
            let path: String
            let query: String
            if let id {
                path = "/xlive/web-interface/v1/second/getList"
                query = await sign([
                    "platform": "web",
                    "parent_area_id": "\(parentAreaId)",
                    "area_id": "\(areaId)",
                    "sort_type": "online",
                    "page": "\(page)",
                    "vajra_business_key": "",
                    "web_location": "444.253",
                    "w_webid": id,
                ])
                guard query.contains("&w_rid=") else {
                    throw APIError.server(code: -1, message: "直播分区签名失败，请稍后重试")
                }
            } else {
                path = "/xlive/web-interface/v1/index/getListV2"
                query = QueryEncoder.encode(["platform": "web", "page": "\(page)", "web_location": "444.7"])
            }
            try Task.checkCancellation()
            do {
                dto = try await client.get(path, query: query, base: liveBase, headers: headers)
                break
            } catch APIError.server(code: -352, message: _) {
                try Task.checkCancellation()
                guard let id, !didRefresh else {
                    throw APIError.server(code: -352, message: "触发 B 站风控，请稍后重试（-352）")
                }
                didRefresh = true
                await webID.invalidate(id)
            }
        }
        let items = (dto.list ?? []).compactMap { item -> LiveRoomCard? in
            guard let roomId = item.roomid, roomId > 0 else { return nil }
            let cover = [item.cover, item.userCover, item.systemCover].compactMap { $0 }.first { !$0.isEmpty }
            return LiveRoomCard(
                roomId: roomId,
                uid: item.uid,
                title: item.title ?? "直播间",
                coverURL: BiliURL.image(cover, thumbnailWidth: 640),
                uname: item.uname ?? "主播",
                faceURL: BiliURL.image(item.face, thumbnailWidth: 96),
                online: item.online ?? 0,
                areaName: item.areaV2Name ?? item.areaName ?? ""
            )
        }
        let hasMore = !items.isEmpty && dto.hasMore == 1
        return (items, hasMore)
    }

    static func liveAreas() async -> [LiveAreaGroup] {
        struct GroupDTO: Decodable {
            let id: Int?
            let name: String?
        }
        struct WrappedResp: Decodable {
            let data: [GroupDTO]?
        }
        enum AreaPayload: Decodable {
            case array([GroupDTO])
            case wrapped([GroupDTO])

            init(from decoder: Decoder) throws {
                if let list = try? [GroupDTO](from: decoder) {
                    self = .array(list)
                } else {
                    let wrapped = try WrappedResp(from: decoder)
                    self = .wrapped(wrapped.data ?? [])
                }
            }

            var groups: [GroupDTO] {
                switch self {
                case .array(let list), .wrapped(let list): return list
                }
            }
        }
        guard let payload: AreaPayload = try? await HTTPClient.shared.get(
            "/xlive/web-interface/v1/index/getWebAreaList",
            query: QueryEncoder.encode(["source_id": "2"]),
            base: liveBase,
            headers: liveHeaders
        ) else { return [] }
        return payload.groups.compactMap { group in
            guard let id = group.id, let name = group.name, !name.isEmpty else { return nil }
            return LiveAreaGroup(id: id, name: name)
        }
    }

    static func followingLiveRooms() async -> [LiveRoomCard] {
        struct Resp: Decodable {
            let list: [ItemDTO]?
            struct ItemDTO: Decodable {
                let roomid: Int64?
                let uid: Int64?
                let uname: String?
                let title: String?
                let face: String?
                let liveStatus: Int?
                let areaNameV2: String?

                enum CodingKeys: String, CodingKey {
                    case roomid, uid, uname, title, face
                    case liveStatus = "live_status"
                    case areaNameV2 = "area_name_v2"
                }
            }
        }
        guard let dto: Resp = try? await HTTPClient.shared.get(
            "/xlive/web-ucenter/v1/xfetter/GetWebList",
            query: QueryEncoder.encode(["page": "1", "page_size": "20"]),
            base: liveBase,
            headers: liveHeaders
        ) else { return [] }
        return (dto.list ?? []).compactMap { item in
            guard let roomId = item.roomid, item.liveStatus == 1 else { return nil }
            return LiveRoomCard(
                roomId: roomId,
                uid: item.uid,
                title: item.title ?? "直播中",
                coverURL: nil,
                uname: item.uname ?? "主播",
                faceURL: BiliURL.image(item.face, thumbnailWidth: 96),
                online: 0,
                areaName: item.areaNameV2 ?? ""
            )
        }
    }

    static func liveRoomInfo(roomId: Int64) async throws -> LiveRoomDetail {
        struct Resp: Decodable {
            let roomInfo: RoomDTO?
            let anchorInfo: AnchorDTO?

            enum CodingKeys: String, CodingKey {
                case roomInfo = "room_info"
                case anchorInfo = "anchor_info"
            }

            struct RoomDTO: Decodable {
                let roomId: Int64?
                let uid: Int64?
                let title: String?
                let cover: String?
                let keyframe: String?
                let online: Int?
                let areaName: String?
                let liveStatus: Int?

                enum CodingKeys: String, CodingKey {
                    case uid, title, cover, keyframe, online
                    case roomId = "room_id"
                    case areaName = "area_name"
                    case liveStatus = "live_status"
                }
            }

            struct AnchorDTO: Decodable {
                let baseInfo: BaseDTO?
                enum CodingKeys: String, CodingKey {
                    case baseInfo = "base_info"
                }
                struct BaseDTO: Decodable {
                    let uname: String?
                    let face: String?
                }
            }
        }
        let dto: Resp = try await HTTPClient.shared.get(
            "/xlive/web-room/v1/index/getInfoByRoom",
            query: QueryEncoder.encode(["room_id": "\(roomId)"]),
            base: liveBase,
            headers: liveHeaders
        )
        let room = dto.roomInfo
        let anchor = dto.anchorInfo?.baseInfo
        return LiveRoomDetail(
            roomId: room?.roomId ?? roomId,
            uid: room?.uid ?? 0,
            title: room?.title ?? "直播间",
            uname: anchor?.uname ?? "主播",
            faceURL: BiliURL.image(anchor?.face, thumbnailWidth: 96),
            coverURL: BiliURL.image(room?.cover ?? room?.keyframe, thumbnailWidth: 640),
            online: room?.online ?? 0,
            areaName: room?.areaName ?? "",
            isLive: room?.liveStatus == 1
        )
    }

    static func livePlayURL(roomId: Int64) async throws -> URL? {
        try await livePlayStream(roomId: roomId).urls.first
    }

    static func livePlayURLs(roomId: Int64, qn: Int = 10000) async throws -> [URL] {
        try await livePlayStream(roomId: roomId, qn: qn).urls
    }

    static func livePlayStream(roomId: Int64, qn: Int = 10000) async throws -> LiveStreamResult {
        let query = QueryEncoder.encode([
            "room_id": "\(roomId)",
            "no_playurl": "0",
            "mask": "0",
            "qn": "\(qn)",
            "platform": "web",
            "protocol": "0,1",
            "format": "0,1,2",
            "codec": "0,1",
            "panorama": "1",
        ])
        let dto: LiveRoomPlayInfoDTO = try await HTTPClient.shared.get(
            "/xlive/web-room/v2/index/getRoomPlayInfo",
            query: query,
            base: liveBase,
            headers: liveHeaders
        )
        let resolvedRoomId = dto.roomId ?? roomId
        let isLive = dto.liveStatus.map { $0 == 1 } ?? true
        let playurl = dto.playurlInfo?.playurl
        let descMap = Dictionary(uniqueKeysWithValues: (playurl?.gQnDesc ?? []).map { ($0.qn, $0.desc) })
        let hlsFormats = (playurl?.stream ?? [])
            .filter { $0.protocolName == "http_hls" }
            .flatMap { $0.format ?? [] }

        let formatOrder: [String: Int] = ["fmp4": 0, "ts": 1]
        let codecOrder: [String: Int] = ["avc": 0, "hevc": 1]

        let sortedFormats = hlsFormats.sorted { lhs, rhs in
            let lRank = formatOrder[lhs.formatName ?? ""] ?? 99
            let rRank = formatOrder[rhs.formatName ?? ""] ?? 99
            return lRank < rRank
        }

        var urls: [URL] = []
        var seen = Set<String>()
        var currentQn = qn
        var acceptQn: [Int] = []
        var pickedMeta = false

        for format in sortedFormats {
            let codecs = (format.codec ?? []).sorted { lhs, rhs in
                let lRank = codecOrder[lhs.codecName ?? ""] ?? 99
                let rRank = codecOrder[rhs.codecName ?? ""] ?? 99
                return lRank < rRank
            }
            for codec in codecs {
                guard let baseURL = codec.baseURL else { continue }
                var addedFromCodec = false
                for info in codec.urlInfo ?? [] {
                    guard let host = info.host else { continue }
                    let raw = host + baseURL + (info.extra ?? "")
                    if seen.insert(raw).inserted, let url = URL(string: raw) {
                        urls.append(url)
                        addedFromCodec = true
                    }
                }
                if addedFromCodec && !pickedMeta {
                    pickedMeta = true
                    if let cur = codec.currentQn { currentQn = cur }
                    if let acc = codec.acceptQn, !acc.isEmpty { acceptQn = acc }
                }
            }
        }

        let options = acceptQn.map { q in
            LiveQualityOption(qn: q, desc: descMap[q] ?? "\(q)")
        }
        return LiveStreamResult(
            roomId: resolvedRoomId,
            isLive: isLive,
            urls: urls,
            currentQn: currentQn,
            qualities: options
        )
    }

    static func liveDanmakuInfo(roomId: Int64) async throws -> LiveDanmakuAuth {
        struct Resp: Decodable {
            let token: String?
            let hostList: [HostDTO]?

            enum CodingKeys: String, CodingKey {
                case token
                case hostList = "host_list"
            }

            struct HostDTO: Decodable {
                let host: String?
                let port: Int?
                let wssPort: Int?
                let wsPort: Int?

                enum CodingKeys: String, CodingKey {
                    case host, port
                    case wssPort = "wss_port"
                    case wsPort = "ws_port"
                }
            }
        }

        let query = await WBISigner.shared.sign([
            "id": "\(roomId)",
            "type": "0",
        ])
        let dto: Resp = try await HTTPClient.shared.get(
            "/xlive/web-room/v1/index/getDanmuInfo",
            query: query,
            base: liveBase,
            headers: liveHeaders
        )
        let hosts = (dto.hostList ?? []).compactMap { item -> LiveDanmakuHost? in
            guard let host = item.host, !host.isEmpty else { return nil }
            return LiveDanmakuHost(
                host: host,
                port: item.port ?? 2243,
                wssPort: item.wssPort ?? 443,
                wsPort: item.wsPort ?? 2244
            )
        }
        let resolvedHosts = hosts.isEmpty
            ? [LiveDanmakuHost(host: "broadcastlv.chat.bilibili.com", port: 2243, wssPort: 443, wsPort: 2244)]
            : hosts
        return LiveDanmakuAuth(token: dto.token ?? "", hostList: resolvedHosts)
    }

    static func liveEmoticons(roomId: Int64) async -> [LiveEmoticon] {
        struct Resp: Decodable {
            let data: [PackageDTO]?

            struct PackageDTO: Decodable {
                let pkgName: String?
                let emoticons: [EmoticonDTO]?

                enum CodingKeys: String, CodingKey {
                    case emoticons
                    case pkgName = "pkg_name"
                }
            }

            struct EmoticonDTO: Decodable {
                let emoji: String?
                let emoticonUnique: String?
                let url: String?
                let perm: Int?
                let width: Int?
                let height: Int?

                enum CodingKeys: String, CodingKey {
                    case emoji, url, perm, width, height
                    case emoticonUnique = "emoticon_unique"
                }
            }
        }

        guard let dto: Resp = try? await HTTPClient.shared.get(
            "/xlive/web-ucenter/v2/emoticon/GetEmoticons",
            query: QueryEncoder.encode(["platform": "pc", "room_id": "\(roomId)"]),
            base: liveBase,
            headers: liveHeaders
        ) else { return [] }

        var seen = Set<String>()
        var result: [LiveEmoticon] = []
        for pkg in dto.data ?? [] {
            let pkgName = pkg.pkgName ?? "表情"
            for item in pkg.emoticons ?? [] {
                guard let unique = item.emoticonUnique, !unique.isEmpty else { continue }
                if let perm = item.perm, perm == 0 { continue }
                guard seen.insert(unique).inserted else { continue }
                let resolvedURL = BiliURL.image(item.url, thumbnailWidth: 160)
                guard resolvedURL != nil else { continue }
                result.append(
                    LiveEmoticon(
                        id: unique,
                        unique: unique,
                        emoji: item.emoji ?? "",
                        url: resolvedURL,
                        pkgName: pkgName,
                        width: item.width ?? 64,
                        height: item.height ?? 64
                    )
                )
            }
        }
        return result
    }

    static func liveHistoryDanmaku(roomId: Int64) async -> [LiveChatMessage] {
        struct Resp: Decodable {
            let room: [SpaceJSON]?
        }
        guard let dto: Resp = try? await HTTPClient.shared.get(
            "/xlive/web-room/v1/dM/gethistory",
            query: QueryEncoder.encode(["roomid": "\(roomId)"]),
            base: liveBase,
            headers: liveHeaders
        ) else { return [] }
        return liveHistoryMessages(dto.room ?? [])
    }

    static func liveHistoryMessages(_ items: [SpaceJSON]) -> [LiveChatMessage] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return items.compactMap { item in
            let text = item["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let emoticonURL = BiliURL.image(item["emoticon"]?["url"]?.stringValue, thumbnailWidth: 160)
            guard !text.isEmpty || emoticonURL != nil else {
                return nil
            }
            let timeline = item["timeline"]?.stringValue ?? ""
            let timestamp = formatter.date(from: timeline)?.timeIntervalSince1970
                ?? TimeInterval(item["check_info"]?["ts"]?.int64Value ?? item["rnd"]?.int64Value ?? 0)
            let userColor = item["uname_color"]?.stringValue
            return LiveChatMessage(
                id: item["id_str"]?.stringValue,
                uid: item["uid"]?.int64Value ?? 0,
                nickname: item["nickname"]?.stringValue ?? "观众",
                text: text,
                timeText: timeline,
                unameColor: userColor?.isEmpty == false ? userColor : nil,
                emoticonURL: emoticonURL,
                timestamp: timestamp,
                source: .history
            )
        }
    }

    static func sendLiveDanmaku(roomId: Int64, message: String, isEmoticon: Bool = false) async throws -> String? {
        var form: [String: String] = [
            "bubble": "0",
            "msg": message,
            "color": "16777215",
            "mode": "1",
            "fontsize": "25",
            "rnd": "\(Int(Date().timeIntervalSince1970))",
            "roomid": "\(roomId)",
        ]
        if isEmoticon {
            form["dm_type"] = "1"
        }
        let response: BiliResponse<SpaceJSON> = try await HTTPClient.shared.postEnvelope(
            "/msg/send",
            form: form,
            base: liveBase,
            headers: liveHeaders
        )
        return try sentLiveDanmakuID(response)
    }

    static func sentLiveDanmakuID(_ response: BiliResponse<SpaceJSON>) throws -> String? {
        guard response.code == 0 else {
            throw APIError.server(code: response.code, message: response.message ?? "")
        }
        guard let extra = response.data?["mode_info"]?["extra"]?.stringValue,
              let payload = try? JSONDecoder().decode(SpaceJSON.self, from: Data(extra.utf8)) else { return nil }
        return payload["id_str"]?.stringValue
    }

    static func likeLiveRoom(roomId: Int64, anchorMid: Int64, uid: Int64, count: Int = 1) async {
        try? await HTTPClient.shared.postVoid(
            "/xlive/app-ucenter/v1/like_info_v3/like/likeReportV3",
            form: [
                "click_time": "\(max(1, count))",
                "room_id": "\(roomId)",
                "uid": "\(uid)",
                "anchor_id": "\(anchorMid)",
            ],
            base: liveBase,
            headers: liveHeaders
        )
    }

    static func pgcPlayURL(
        epId: Int64, cid: Int64, qn: Int = 80, fnval: Int = 4048, client: HTTPClient = .shared
    ) async throws -> PlayURL {
        struct PGCPlayEnvelope: Decodable {
            let videoInfo: PlayURL?
            let playViewBusinessInfo: BusinessDTO?

            enum CodingKeys: String, CodingKey {
                case videoInfo = "video_info"
                case playViewBusinessInfo = "play_view_business_info"
            }

            struct BusinessDTO: Decodable {
                let episodeInfo: EpInfoDTO?
                enum CodingKeys: String, CodingKey {
                    case episodeInfo = "episode_info"
                }
                struct EpInfoDTO: Decodable {
                    let epStatus: Int?
                    enum CodingKeys: String, CodingKey {
                        case epStatus = "ep_status"
                    }
                }
            }
        }
        let query = QueryEncoder.encode([
            "ep_id": "\(epId)",
            "cid": "\(cid)",
            "qn": "\(qn)",
            "fnval": "\(fnval)",
            "fnver": "0",
            "fourk": "1",
            "support_multi_audio": "true",
            "drm_tech_type": "2",
        ])
        let response: BiliResponse<PGCPlayEnvelope>? = try? await client.envelope("/pgc/player/web/v2/playurl", query: query)
        try Task.checkCancellation()
        if let response, response.code == 0, let info = (response.data ?? response.result)?.videoInfo {
            return info
        }
        do {
            return try await client.get("/pgc/player/web/playurl", query: query)
        } catch {
            try Task.checkCancellation()
            if let response, response.code != 0 {
                throw APIError.server(code: response.code, message: response.message ?? "")
            }
            throw error
        }
    }

    static func followBangumi(seasonId: Int64, follow: Bool) async throws {
        try await HTTPClient.shared.postVoid(
            follow ? "/pgc/web/follow/add" : "/pgc/web/follow/del",
            form: ["season_id": "\(seasonId)"]
        )
    }

    static func bangumiUserStatus(seasonId: Int64) async -> Bool {
        struct StatusDTO: Decodable {
            let follow: Int?
        }
        let query = QueryEncoder.encode(["season_id": "\(seasonId)"])
        guard let dto: StatusDTO = try? await HTTPClient.shared.get(
            "/pgc/view/web/season/user/status",
            query: query
        ) else { return false }
        return dto.follow == 1
    }

    static func myFollowedBangumi(mid: Int64, type: Int = 1, page: Int = 1) async throws -> (items: [BangumiCard], hasMore: Bool) {
        struct Resp: Decodable {
            let list: [ItemDTO]?
            let total: Int?

            struct ItemDTO: Decodable {
                let seasonId: Int64?
                let title: String?
                let cover: String?
                let progress: String?
                let newEp: NewEpDTO?
                let badge: String?

                enum CodingKeys: String, CodingKey {
                    case title, cover, progress, badge
                    case seasonId = "season_id"
                    case newEp = "new_ep"
                }

                struct NewEpDTO: Decodable {
                    let indexShow: String?
                    enum CodingKeys: String, CodingKey {
                        case indexShow = "index_show"
                    }
                }
            }
        }
        let pageSize = 20
        let query = QueryEncoder.encode([
            "vmid": "\(mid)",
            "type": "\(type)",
            "pn": "\(page)",
            "ps": "\(pageSize)",
        ])
        let dto: Resp = try await HTTPClient.shared.get("/x/space/bangumi/follow/list", query: query)
        let items = (dto.list ?? []).compactMap { item -> BangumiCard? in
            guard let id = item.seasonId else { return nil }
            let status = [item.progress, item.newEp?.indexShow]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            return BangumiCard(
                seasonId: id,
                title: item.title ?? "",
                coverURL: BiliURL.image(item.cover, thumbnailWidth: 480),
                indexShow: status,
                score: nil,
                badge: item.badge
            )
        }
        let total = dto.total ?? 0
        return (items, page * pageSize < total)
    }

    static func bangumiTimeline(types: Int = 1) async throws -> [BangumiTimelineDay] {
        struct DayDTO: Decodable {
            let date: String?
            let dayOfWeek: Int?
            let isToday: Int?
            let episodes: [EpDTO]?

            enum CodingKeys: String, CodingKey {
                case date, episodes
                case dayOfWeek = "day_of_week"
                case isToday = "is_today"
            }

            struct EpDTO: Decodable {
                let seasonId: Int64?
                let episodeId: Int64?
                let title: String?
                let squareCover: String?
                let cover: String?
                let pubIndex: String?
                let pubTime: String?

                enum CodingKeys: String, CodingKey {
                    case title, cover
                    case seasonId = "season_id"
                    case episodeId = "episode_id"
                    case squareCover = "square_cover"
                    case pubIndex = "pub_index"
                    case pubTime = "pub_time"
                }
            }
        }
        let query = QueryEncoder.encode([
            "types": "\(types)",
            "before": "2",
            "after": "6",
        ])
        let days: [DayDTO] = try await HTTPClient.shared.get("/pgc/web/timeline", query: query)
        let weekdays = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        return days.compactMap { day in
            guard let date = day.date else { return nil }
            let dow = day.dayOfWeek ?? 0
            let weekLabel = (dow >= 1 && dow <= 7) ? weekdays[dow] : ""
            let label = day.isToday == 1 ? "今天 \(date)" : "\(weekLabel) \(date)".trimmingCharacters(in: .whitespaces)
            let eps = (day.episodes ?? []).enumerated().compactMap { idx, ep -> BangumiTimelineEpisode? in
                guard let seasonId = ep.seasonId, let title = ep.title, !title.isEmpty else { return nil }
                return BangumiTimelineEpisode(
                    id: "\(date)-\(seasonId)-\(ep.episodeId ?? Int64(idx))",
                    seasonId: seasonId,
                    title: title,
                    coverURL: BiliURL.image(ep.squareCover ?? ep.cover, thumbnailWidth: 320),
                    pubIndex: ep.pubIndex ?? "",
                    pubTime: ep.pubTime ?? ""
                )
            }
            return BangumiTimelineDay(
                id: date,
                dateLabel: label,
                dayOfWeek: dow,
                isToday: day.isToday == 1,
                episodes: eps
            )
        }
    }

    static func bangumiIndex(
        page: Int = 1,
        seasonType: Int = 1,
        order: Int = 3
    ) async throws -> (items: [BangumiCard], hasMore: Bool) {
        let query = QueryEncoder.encode([
            "season_type": "\(seasonType)",
            "type": "1",
            "page": "\(page)",
            "pagesize": "20",
            "order": "\(order)",
            "sort": "0",
        ])
        let dto: BangumiIndexResponseDTO = try await HTTPClient.shared.get(
            "/pgc/season/index/result",
            query: query
        )
        let items = (dto.list ?? []).compactMap { item -> BangumiCard? in
            guard let id = item.seasonId else { return nil }
            return BangumiCard(
                seasonId: id,
                title: item.title ?? "",
                coverURL: BiliURL.image(item.cover, thumbnailWidth: 480),
                indexShow: item.indexShow ?? "",
                score: item.score
            )
        }
        let hasMore = (dto.hasNext ?? 0) != 0
        return (items, hasMore)
    }

    static func bangumiDetail(seasonId: Int64 = 0, episodeId: Int64? = nil) async throws -> BangumiDetail {
        let parameters: [String: String]
        if let episodeId, episodeId > 0 {
            parameters = ["ep_id": "\(episodeId)"]
        } else if seasonId > 0 {
            parameters = ["season_id": "\(seasonId)"]
        } else {
            throw APIError.invalidURL
        }
        let dto: BangumiDetailResponseDTO = try await HTTPClient.shared.get(
            "/pgc/view/web/season",
            query: QueryEncoder.encode(parameters)
        )
        let episodes = (dto.episodes ?? []).compactMap { ep -> BangumiEpisode? in
            guard let id = ep.id else { return nil }
            let bvid = ep.bvid ?? ""
            guard !bvid.isEmpty || (ep.cid ?? 0) > 0 else { return nil }
            return BangumiEpisode(
                id: id,
                aid: ep.aid ?? 0,
                cid: ep.cid ?? 0,
                bvid: bvid,
                title: ep.title ?? "",
                longTitle: ep.longTitle ?? "",
                badge: ep.badge,
                coverURL: BiliURL.image(ep.cover, thumbnailWidth: 320)
            )
        }
        let seasons = (dto.seasons ?? []).compactMap { s -> BangumiSeasonRef? in
            guard let id = s.seasonId, let title = s.seasonTitle, !title.isEmpty else { return nil }
            return BangumiSeasonRef(seasonId: id, seasonTitle: title)
        }
        return BangumiDetail(
            seasonId: dto.seasonId ?? seasonId,
            title: dto.title ?? "",
            coverURL: BiliURL.image(dto.cover, thumbnailWidth: 480),
            evaluate: dto.evaluate ?? "",
            score: dto.rating?.score,
            ratingCount: dto.rating?.count,
            indexShow: dto.newEp?.desc,
            seasons: seasons,
            episodes: episodes
        )
    }

    static func cleanSearchHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func searchLiveRoomsPage(
        keyword: String,
        page: Int = 1
    ) async throws -> (items: [LiveRoomCard], hasMore: Bool) {
        struct Resp: Decodable {
            let result: [ItemDTO]?
            let page: Int?
            let numPages: Int?

            struct ItemDTO: Decodable {
                let roomid: Int64?
                let uid: Int64?
                let title: String?
                let cover: String?
                let userCover: String?
                let uname: String?
                let uface: String?
                let online: Int?
                let cateName: String?

                enum CodingKeys: String, CodingKey {
                    case roomid, uid, title, cover, uname, uface, online
                    case userCover = "user_cover"
                    case cateName = "cate_name"
                }
            }
        }
        let query = await WBISigner.shared.sign([
            "search_type": "live_room",
            "keyword": keyword,
            "page": "\(page)",
            "page_size": "20",
        ])
        let dto: Resp = try await HTTPClient.shared.get("/x/web-interface/wbi/search/type", query: query)
        let items = (dto.result ?? []).compactMap { item -> LiveRoomCard? in
            guard let id = item.roomid else { return nil }
            return LiveRoomCard(
                roomId: id,
                uid: item.uid,
                title: cleanSearchHTML(item.title ?? "直播间"),
                coverURL: BiliURL.image(item.userCover ?? item.cover, thumbnailWidth: 640),
                uname: cleanSearchHTML(item.uname ?? "主播"),
                faceURL: BiliURL.image(item.uface, thumbnailWidth: 96),
                online: item.online ?? 0,
                areaName: item.cateName ?? ""
            )
        }
        let currentPage = dto.page ?? page
        let hasMore = dto.numPages.map { currentPage < $0 } ?? (items.count >= 20)
        return (items, hasMore)
    }

    static func searchMediaFTPage(
        keyword: String,
        page: Int = 1
    ) async throws -> (items: [BangumiCard], hasMore: Bool) {
        try await searchPGCPage(searchType: "media_ft", keyword: keyword, page: page)
    }

    private static func searchPGCPage(
        searchType: String,
        keyword: String,
        page: Int
    ) async throws -> (items: [BangumiCard], hasMore: Bool) {
        let query = await WBISigner.shared.sign([
            "search_type": searchType,
            "keyword": keyword,
            "page": "\(page)",
            "page_size": "20",
        ])
        let dto: SearchBangumiResponseDTO = try await HTTPClient.shared.get(
            "/x/web-interface/wbi/search/type",
            query: query
        )
        let items = (dto.result ?? []).compactMap { item -> BangumiCard? in
            guard let id = item.seasonId else { return nil }
            return BangumiCard(
                seasonId: id,
                title: cleanSearchHTML(item.title ?? ""),
                coverURL: BiliURL.image(item.cover, thumbnailWidth: 480),
                indexShow: item.indexShow ?? "",
                score: nil
            )
        }
        let currentPage = dto.page ?? page
        let hasMore = dto.numPages.map { currentPage < $0 } ?? (items.count >= 20)
        return (items, hasMore)
    }

    static func searchUsers(keyword: String, page: Int = 1) async throws -> [FollowingUser] {
        try await searchUsersPage(keyword: keyword, page: page).items
    }

    static func searchUsersPage(
        keyword: String,
        page: Int = 1
    ) async throws -> (items: [FollowingUser], hasMore: Bool) {
        let query = await WBISigner.shared.sign([
            "search_type": "bili_user",
            "keyword": keyword,
            "page": "\(page)",
            "page_size": "20",
        ])
        let dto: SearchUsersResponseDTO = try await HTTPClient.shared.get(
            "/x/web-interface/wbi/search/type",
            query: query
        )
        let items = (dto.result ?? []).compactMap { user -> FollowingUser? in
            guard let mid = user.mid else { return nil }
            return FollowingUser(
                mid: mid,
                uname: user.uname ?? "用户",
                face: user.upic,
                sign: user.usign
            )
        }
        let currentPage = dto.page ?? page
        let hasMore = dto.numPages.map { currentPage < $0 } ?? (items.count >= 20)
        return (items, hasMore)
    }

    static func searchBangumi(keyword: String, page: Int = 1) async throws -> [BangumiCard] {
        try await searchBangumiPage(keyword: keyword, page: page).items
    }

    static func searchBangumiPage(
        keyword: String,
        page: Int = 1
    ) async throws -> (items: [BangumiCard], hasMore: Bool) {
        try await searchPGCPage(searchType: "media_bangumi", keyword: keyword, page: page)
    }

    static func searchSuggestions(term: String) async -> [String] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: "https://s.search.bilibili.com/main/suggest")
        else { return [] }
        components.queryItems = [URLQueryItem(name: "term", value: trimmed)]
        guard let url = components.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let decoded = try? JSONDecoder().decode(SuggestResponseDTO.self, from: data)
        else { return [] }
        return (decoded.result?.tag ?? []).compactMap(\.value)
    }
}
