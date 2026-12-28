import Foundation

struct AccountProfile: Codable, Sendable, Equatable {
    let mid: Int64
    let uname: String
    let userid: String
    let sign: String
    let birthday: String
    let sex: String
    let nickFree: Bool
    let rank: String

    enum CodingKeys: String, CodingKey {
        case mid, uname, userid, sign, birthday, sex, rank
        case nickFree = "nick_free"
    }
}

enum UserSex: String, CaseIterable, Codable, Sendable {
    case male = "男"
    case female = "女"
    case secret = "保密"
}

enum SpacePrivacyField: String, CaseIterable, Codable, Sendable {
    case favVideo = "fav_video"
    case bangumi = "bangumi"
    case groups = "groups"
    case likesVideo = "likes_video"
    case coinsVideo = "coins_video"
    case tags = "tags"
    case userInfo = "user_info"
    case playedGame = "played_game"
    case channel = "channel"
}

struct SpacePrivacySettings: Codable, Sendable, Equatable {
    let favVideo: Bool
    let bangumi: Bool
    let groups: Bool
    let likesVideo: Bool
    let coinsVideo: Bool
    let tags: Bool
    let userInfo: Bool
    let playedGame: Bool
    let channel: Bool

    init(
        favVideo: Bool = true,
        bangumi: Bool = true,
        groups: Bool = true,
        likesVideo: Bool = true,
        coinsVideo: Bool = true,
        tags: Bool = true,
        userInfo: Bool = true,
        playedGame: Bool = true,
        channel: Bool = true
    ) {
        self.favVideo = favVideo
        self.bangumi = bangumi
        self.groups = groups
        self.likesVideo = likesVideo
        self.coinsVideo = coinsVideo
        self.tags = tags
        self.userInfo = userInfo
        self.playedGame = playedGame
        self.channel = channel
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys) -> Bool {
            (try? container.decodeIfPresent(Int.self, forKey: key)) != 0
        }
        favVideo = flag(.favVideo)
        bangumi = flag(.bangumi)
        groups = flag(.groups)
        likesVideo = flag(.likesVideo)
        coinsVideo = flag(.coinsVideo)
        tags = flag(.tags)
        userInfo = flag(.userInfo)
        playedGame = flag(.playedGame)
        channel = flag(.channel)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(favVideo ? 1 : 0, forKey: .favVideo)
        try container.encode(bangumi ? 1 : 0, forKey: .bangumi)
        try container.encode(groups ? 1 : 0, forKey: .groups)
        try container.encode(likesVideo ? 1 : 0, forKey: .likesVideo)
        try container.encode(coinsVideo ? 1 : 0, forKey: .coinsVideo)
        try container.encode(tags ? 1 : 0, forKey: .tags)
        try container.encode(userInfo ? 1 : 0, forKey: .userInfo)
        try container.encode(playedGame ? 1 : 0, forKey: .playedGame)
        try container.encode(channel ? 1 : 0, forKey: .channel)
    }

    enum CodingKeys: String, CodingKey {
        case favVideo = "fav_video"
        case bangumi
        case groups
        case likesVideo = "likes_video"
        case coinsVideo = "coins_video"
        case tags
        case userInfo = "user_info"
        case playedGame = "played_game"
        case channel
    }
}

struct DailyExpReward: Codable, Sendable, Equatable {
    let login: Bool
    let watch: Bool
    let coins: Int
    let share: Bool
    let email: Bool
    let tel: Bool
    let safeQuestion: Bool
    let identifyCard: Bool

    enum CodingKeys: String, CodingKey {
        case login, watch, coins, share, email, tel
        case safeQuestion = "safe_question"
        case identifyCard = "identify_card"
    }
}

struct CoinLogEntry: Codable, Sendable, Identifiable, Equatable {
    let time: String
    let delta: Double
    let reason: String

    var id: String { "\(time)|\(delta)|\(reason)" }
}

private struct AccountProfileDTO: Decodable {
    let mid: Int64?
    let uname: String?
    let userid: String?
    let sign: String?
    let birthday: String?
    let sex: String?
    let nickFree: Bool?
    let rank: String?

    enum CodingKeys: String, CodingKey {
        case mid, uname, userid, sign, birthday, sex, rank
        case nickFree = "nick_free"
    }
}

private struct DailyExpRewardDTO: Decodable {
    let login: Bool?
    let watch: Bool?
    let coins: Int?
    let share: Bool?
    let email: Bool?
    let tel: Bool?
    let safeQuestion: Bool?
    let identifyCard: Bool?

    enum CodingKeys: String, CodingKey {
        case login, watch, coins, share, email, tel
        case safeQuestion = "safe_question"
        case identifyCard = "identify_card"
    }
}

private struct CoinBalanceDTO: Decodable {
    let money: Double?
}

private struct CoinLogResponseDTO: Decodable {
    let list: [CoinLogEntry]?
}

private struct AccountStatusEnvelope: Decodable {
    let code: Int
    let message: String?
}

extension BiliAPI {
    private static let accountUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func accountProfile() async throws -> AccountProfile {
        let dto: AccountProfileDTO = try await HTTPClient.shared.get(
            "/x/member/web/account",
            query: ""
        )
        guard let mid = dto.mid, mid > 0 else {
            throw APIError.emptyData
        }
        return AccountProfile(
            mid: mid,
            uname: dto.uname ?? "",
            userid: dto.userid ?? "",
            sign: dto.sign ?? "",
            birthday: dto.birthday ?? "",
            sex: dto.sex ?? UserSex.secret.rawValue,
            nickFree: dto.nickFree ?? false,
            rank: dto.rank ?? ""
        )
    }

    static func updateAccountProfile(
        uname: String? = nil,
        usersign: String? = nil,
        sex: UserSex? = nil,
        birthday: String? = nil
    ) async throws {
        var form: [String: String] = [:]

        if let uname {
            let trimmed = uname.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw APIError.server(code: -1, message: "昵称不能为空")
            }
            form["uname"] = trimmed
        }

        if let usersign {
            let trimmed = usersign.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count <= 70 else {
                throw APIError.server(code: -1, message: "个性签名不能超过 70 字")
            }
            form["usersign"] = trimmed
        }

        if let sex {
            form["sex"] = sex.rawValue
        }

        if let birthday {
            let trimmed = birthday.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidBirthday(trimmed) else {
                throw APIError.server(code: -1, message: "生日格式应为 YYYY-MM-DD")
            }
            form["birthday"] = trimmed
        }

        guard !form.isEmpty else {
            throw APIError.server(code: -1, message: "至少需要修改一项资料")
        }

        try await HTTPClient.shared.postVoid(
            "/x/member/web/update",
            form: form
        )
    }

    static func updateAvatar(imageData: Data, fileName: String = "avatar.jpg") async throws {
        guard !imageData.isEmpty else {
            throw APIError.emptyData
        }

        let loginCookie = KeychainStore.load(.loginCookie)
        let anonymousCookie = UserDefaults.standard.string(forKey: "bili.cookie")
        guard let csrf = accountCookieValue("bili_jct", from: loginCookie), !csrf.isEmpty else {
            throw APIError.server(code: -101, message: "请先登录后再修改头像")
        }

        let query = QueryEncoder.encode(["csrf": csrf])
        guard let url = URL(string: "\(HTTPClient.apiBase)/x/member/web/face/update?\(query)") else {
            throw APIError.invalidURL
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        let safeFileName = fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "avatar.jpg" : fileName
        let mimeType = accountImageMimeType(for: safeFileName)

        var body = Data()
        appendAccountFormField(name: "dopost", value: "save", boundary: boundary, to: &body)
        appendAccountFormField(name: "Displayrank", value: "10000", boundary: boundary, to: &body)
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"face\"; filename=\"\(safeFileName)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(imageData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let cookieHeader = mergedAccountCookies(anonymous: anonymousCookie, login: loginCookie)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.httpBody = body
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(accountUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://account.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://account.bilibili.com", forHTTPHeaderField: "Origin")
        if !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        let responseData: Data
        let response: URLResponse
        do {
            (responseData, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw APIError.network(error)
        }

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.server(code: http.statusCode, message: "头像上传失败（\(http.statusCode)）")
        }

        let envelope: AccountStatusEnvelope
        do {
            envelope = try JSONDecoder().decode(AccountStatusEnvelope.self, from: responseData)
        } catch {
            throw APIError.decoding(error)
        }

        guard envelope.code == 0 else {
            throw APIError.server(code: envelope.code, message: envelope.message ?? "头像上传失败")
        }
    }

    static func spacePrivacy() async throws -> SpacePrivacySettings {
        try await HTTPClient.shared.get(
            "/x/space/privacy",
            query: ""
        )
    }

    static func updateSpacePrivacy(field: SpacePrivacyField, isPublic: Bool) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/space/privacy/modify",
            form: [
                "field": field.rawValue,
                "value": isPublic ? "1" : "0",
            ]
        )
    }

    static func editFavoriteFolder(
        mediaID: Int64,
        title: String,
        intro: String? = nil,
        cover: String? = nil,
        isPrivate: Bool = false
    ) async throws {
        guard mediaID > 0 else {
            throw APIError.server(code: -1, message: "收藏夹 ID 无效")
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw APIError.server(code: -1, message: "收藏夹名称不能为空")
        }

        var form: [String: String] = [
            "media_id": "\(mediaID)",
            "title": trimmedTitle,
            "privacy": isPrivate ? "1" : "0",
        ]
        if let intro {
            form["intro"] = intro.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let cover {
            let trimmedCover = cover.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedCover.isEmpty {
                form["cover"] = trimmedCover
            }
        }

        try await HTTPClient.shared.postVoid(
            "/x/v3/fav/folder/edit",
            form: form
        )
    }

    static func dailyExpReward() async throws -> DailyExpReward {
        let dto: DailyExpRewardDTO = try await HTTPClient.shared.get(
            "/x/member/web/exp/reward",
            query: ""
        )
        return DailyExpReward(
            login: dto.login ?? false,
            watch: dto.watch ?? false,
            coins: dto.coins ?? 0,
            share: dto.share ?? false,
            email: dto.email ?? false,
            tel: dto.tel ?? false,
            safeQuestion: dto.safeQuestion ?? false,
            identifyCard: dto.identifyCard ?? false
        )
    }

    static func coinBalance() async throws -> Double {
        let dto: CoinBalanceDTO = try await HTTPClient.shared.get(
            "/site/getCoin",
            query: "",
            base: "https://account.bilibili.com"
        )
        return dto.money ?? 0
    }

    static func coinLog() async throws -> [CoinLogEntry] {
        let dto: CoinLogResponseDTO = try await HTTPClient.shared.get(
            "/x/member/web/coin/log",
            query: ""
        )
        return dto.list ?? []
    }

    private static func isValidBirthday(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1900...2100).contains(year), (1...12).contains(month), (1...31).contains(day)
        else {
            return false
        }
        return true
    }

    private static func appendAccountFormField(name: String, value: String, boundary: String, to data: inout Data) {
        data.append(Data("--\(boundary)\r\n".utf8))
        data.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
        data.append(Data("\(value)\r\n".utf8))
    }

    private static func accountImageMimeType(for fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        default: return "image/jpeg"
        }
    }

    private static func accountCookieValue(_ key: String, from cookie: String?) -> String? {
        guard let cookie else { return nil }
        for pair in cookie.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0].trimmingCharacters(in: .whitespaces) == key {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func mergedAccountCookies(anonymous: String?, login: String?) -> String {
        var merged: [String: String] = [:]
        for source in [anonymous, login].compactMap({ $0 }) {
            for pair in source.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let name = parts[0].trimmingCharacters(in: .whitespaces)
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                merged[name] = value
            }
        }
        return merged
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
    }
}
