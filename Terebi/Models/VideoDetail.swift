import Foundation

struct VideoDetail: Decodable, Sendable {
    let bvid: String
    let aid: Int64
    let cid: Int64
    let pic: String?
    let title: String
    let desc: String?
    let pubdate: FlexibleInt?
    let duration: FlexibleInt?
    let owner: OwnerDTO?
    let stat: StatDTO?
    let pages: [VideoPageDTO]?
    let ugcSeason: UGCSeasonDTO?
    let dimension: VideoDimensionDTO?
    let pubLocation: String?

    enum CodingKeys: String, CodingKey {
        case bvid, aid, cid, pic, title, desc, pubdate, duration, owner, stat, pages, dimension
        case ugcSeason = "ugc_season"
        case pubLocation = "pub_location"
    }

    var coverURL: URL? { BiliURL.image(pic) }
    var publishedAt: Date? {
        guard let timestamp = pubdate?.value, timestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(timestamp))
    }
    var displayPubLocation: String? { Formatters.ipLocation(pubLocation) }
}

struct UGCSeasonDTO: Decodable, Sendable {
    let id: Int64
    let title: String
    let cover: String?
    let epCount: Int?
    let sections: [UGCSeasonSectionDTO]?

    enum CodingKeys: String, CodingKey {
        case id, title, cover, sections
        case epCount = "ep_count"
    }

    var allEpisodes: [UGCSeasonEpisodeDTO] {
        (sections ?? []).flatMap { $0.episodes ?? [] }
    }
}

struct UGCSeasonSectionDTO: Decodable, Sendable {
    let id: Int64?
    let title: String?
    let episodes: [UGCSeasonEpisodeDTO]?
}

struct UGCSeasonEpisodeDTO: Decodable, Identifiable, Sendable, Hashable {
    let id: Int64
    let aid: Int64?
    let cid: Int64?
    let bvid: String
    let title: String
    let arc: UGCSeasonArcDTO?

    var videoCard: VideoCard {
        VideoCard(
            bvid: bvid,
            title: title,
            coverURL: BiliURL.image(arc?.pic, thumbnailWidth: 640),
            duration: arc?.duration?.value ?? 0,
            ownerName: "",
            ownerFaceURL: nil,
            views: arc?.stat?.view?.value ?? 0,
            danmakus: arc?.stat?.danmaku?.value ?? 0,
            aid: aid
        )
    }
}

struct UGCSeasonArcDTO: Decodable, Sendable, Hashable {
    let pic: String?
    let duration: FlexibleInt?
    let stat: UGCSeasonStatDTO?
}

struct UGCSeasonStatDTO: Decodable, Sendable, Hashable {
    let view: FlexibleInt?
    let danmaku: FlexibleInt?
}

struct VideoDimensionDTO: Decodable, Sendable, Hashable {
    let width: Int?
    let height: Int?
    let rotate: Int?

    var aspectRatio: CGFloat? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        if rotate == 1 {
            return CGFloat(height) / CGFloat(width)
        }
        return CGFloat(width) / CGFloat(height)
    }
}

struct VideoPageDTO: Decodable, Sendable {
    let cid: Int64
    let page: Int?
    let part: String?
    let duration: FlexibleInt?
    let dimension: VideoDimensionDTO?
}

struct RecommendFeedDTO: Decodable, Sendable {
    let item: [VideoItemDTO]?
}

struct PopularFeedDTO: Decodable, Sendable {
    let list: [VideoItemDTO]?
    let noMore: Bool?

    enum CodingKeys: String, CodingKey {
        case list
        case noMore = "no_more"
    }
}
