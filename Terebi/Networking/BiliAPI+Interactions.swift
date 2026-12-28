import Foundation

struct FollowingUser: Decodable, Identifiable, Sendable {
    let mid: Int64
    let uname: String
    let face: String?
    let sign: String?

    var id: Int64 { mid }

    var faceURL: URL? {
        BiliURL.image(face, thumbnailWidth: 96)
    }
}

struct FollowingListDTO: Decodable, Sendable {
    let list: [FollowingUser]?
    let total: Int?
}

struct UserLevelDTO: Decodable, Sendable {
    let currentLevel: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case currentLevel = "current_level"
    }
}

struct TripleResult: Sendable {
    let liked: Bool
    let coined: Bool
    let favorited: Bool
}

struct WatchLaterDTO: Decodable, Sendable {
    let list: [VideoItemDTO]?
    let count: FlexibleInt?
}

extension BiliAPI {
    static func hasLiked(bvid: String) async throws -> Bool {
        let value: FlexibleInt = try await HTTPClient.shared.get(
            "/x/web-interface/archive/has/like",
            query: QueryEncoder.encode(["bvid": bvid])
        )
        return value.value == 1
    }

    static func coinedCount(bvid: String) async throws -> Int {
        struct Coins: Decodable {
            let multiply: FlexibleInt?
        }
        let data: Coins = try await HTTPClient.shared.get(
            "/x/web-interface/archive/coins",
            query: QueryEncoder.encode(["bvid": bvid])
        )
        return data.multiply?.value ?? 0
    }

    static func tripleLike(bvid: String) async throws -> TripleResult {
        struct TripleDTO: Decodable {
            let like: Bool?
            let coin: Bool?
            let fav: Bool?
        }
        let dto: TripleDTO = try await HTTPClient.shared.post(
            "/x/web-interface/archive/like/triple",
            form: ["bvid": bvid]
        )
        return TripleResult(
            liked: dto.like ?? true,
            coined: dto.coin ?? false,
            favorited: dto.fav ?? false
        )
    }

    static func reportShare(bvid: String) async {
        try? await HTTPClient.shared.postVoid(
            "/x/web-interface/share/add",
            form: ["bvid": bvid]
        )
    }

    static func setLiked(bvid: String, liked: Bool) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/web-interface/archive/like",
            form: ["bvid": bvid, "like": liked ? "1" : "2"]
        )
    }

    static func addCoins(bvid: String, count: Int) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/web-interface/coin/add",
            form: [
                "bvid": bvid,
                "multiply": "\(max(1, min(count, 2)))",
                "select_like": "0",
            ]
        )
    }

    static func favorite(aid: Int64, add: [Int64], remove: [Int64] = []) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/v3/fav/resource/deal",
            form: [
                "rid": "\(aid)",
                "type": "2",
                "add_media_ids": add.map(String.init).joined(separator: ","),
                "del_media_ids": remove.map(String.init).joined(separator: ","),
            ]
        )
    }

    static func isFollowing(mid: Int64) async throws -> Bool {
        struct RelationData: Decodable {
            let attribute: FlexibleInt?
        }
        let data: RelationData = try await HTTPClient.shared.get(
            "/x/relation",
            query: QueryEncoder.encode(["fid": "\(mid)"])
        )
        let attribute = data.attribute?.value ?? 0
        return attribute == 2 || attribute == 6
    }

    static func setFollowing(mid: Int64, following: Bool) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/relation/modify",
            form: [
                "fid": "\(mid)",
                "act": following ? "1" : "2",
                "re_src": "11",
            ]
        )
    }

    static func watchLater(page: Int, pageSize: Int = 20) async throws -> [VideoCard] {
        let query = await WBISigner.shared.sign([
            "pn": "\(page)",
            "ps": "\(pageSize)",
            "viewed": "0",
            "key": "",
            "asc": "false",
            "need_split": "1",
            "web_location": "333.881",
        ])
        let data: WatchLaterDTO = try await HTTPClient.shared.get(
            "/x/v2/history/toview/web",
            query: query
        )
        return (data.list ?? []).compactMap(\.card)
    }

    static func clearWatchLater() async throws {
        try await HTTPClient.shared.postVoid("/x/v2/history/toview/clear", form: [:])
    }

    static func removeViewedWatchLater() async throws {
        try await HTTPClient.shared.postVoid("/x/v2/history/toview/del", form: ["viewed": "true"])
    }

    static func followers(mid: Int64, page: Int, pageSize: Int = 20) async throws -> [FollowingUser] {
        guard mid > 0 else { throw APIError.invalidURL }
        let data: FollowingListDTO = try await HTTPClient.shared.get(
            "/x/relation/followers",
            query: QueryEncoder.encode([
                "vmid": "\(mid)",
                "pn": "\(max(1, page))",
                "ps": "\(min(max(1, pageSize), 50))",
                "order": "desc",
            ])
        )
        return data.list ?? []
    }

    static func followings(
        mid: Int64,
        page: Int,
        pageSize: Int = 20
    ) async throws -> [FollowingUser] {
        let data: FollowingListDTO = try await HTTPClient.shared.get(
            "/x/relation/followings",
            query: QueryEncoder.encode([
                "vmid": "\(mid)",
                "pn": "\(page)",
                "ps": "\(pageSize)",
                "order": "desc",
                "order_type": "attention",
            ])
        )
        return data.list ?? []
    }
}
