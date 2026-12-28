import Foundation

struct FavoriteFolder: Identifiable, Hashable, Decodable, Sendable {
    let id: Int64
    let title: String
    let mediaCount: Int
    let favState: Int?
    let attr: Int?

    var isPrivate: Bool {
        ((attr ?? 0) & 1) == 1
    }

    init(id: Int64, title: String, mediaCount: Int, favState: Int? = nil, attr: Int? = nil) {
        self.id = id
        self.title = title
        self.mediaCount = mediaCount
        self.favState = favState
        self.attr = attr
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case mediaCount = "media_count"
        case favState = "fav_state"
        case attr
    }
}

struct VideoRelationDTO: Decodable, Sendable {
    let favorite: Bool?
    let like: Bool?
    let coin: FlexibleInt?
}

struct FavoriteFolderListDTO: Decodable, Sendable {
    let count: Int?
    let list: [FavoriteFolder]?
}

struct FavoriteMediaDTO: Decodable, Sendable {
    let id: FlexibleInt?
    let bvid: String?
    let title: String?
    let cover: String?
    let duration: FlexibleInt?
    let type: Int?
    let upper: OwnerDTO?
    let cntInfo: FavoriteCountDTO?

    enum CodingKeys: String, CodingKey {
        case id, bvid, title, cover, duration, type, upper
        case cntInfo = "cnt_info"
    }

    var card: VideoCard? {
        guard let bvid, !bvid.isEmpty, let title, !title.isEmpty else { return nil }
        return VideoCard(
            bvid: bvid,
            title: title,
            coverURL: BiliURL.image(cover),
            duration: duration?.value ?? 0,
            ownerName: upper?.name ?? "",
            ownerFaceURL: BiliURL.image(upper?.face, thumbnailWidth: 96),
            views: cntInfo?.play?.value ?? 0,
            danmakus: cntInfo?.danmaku?.value ?? 0,
            aid: id.map { Int64($0.value) }
        )
    }
}

struct FavoriteCountDTO: Decodable, Sendable {
    let play: FlexibleInt?
    let danmaku: FlexibleInt?
    let collect: FlexibleInt?
}

struct FavoriteFeedDTO: Decodable, Sendable {
    let medias: [FavoriteMediaDTO]?
    let hasMore: Bool?

    enum CodingKeys: String, CodingKey {
        case medias
        case hasMore = "has_more"
    }
}
