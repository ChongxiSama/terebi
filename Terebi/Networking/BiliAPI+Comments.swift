import Foundation

struct CommentEmoteItem: Identifiable, Hashable, Sendable {
    let id: Int64
    let text: String
    let url: URL?
    let type: Int
}

struct CommentEmotePackage: Identifiable, Hashable, Sendable {
    let id: Int64
    let text: String
    let url: URL?
    let type: Int
    let emotes: [CommentEmoteItem]
}

struct UploadedCommentImage: Identifiable, Hashable, Sendable {
    let imageURL: String
    let imageWidth: Int
    let imageHeight: Int
    let imageSize: Double

    var id: String { imageURL }
}

enum CommentVisibilityResult: Sendable, Equatable {
    case visible
    case hidden
    case indeterminate
}

private struct AddCommentResponseDTO: Decodable {
    let rpid: Int64?
    let rpidStr: String?
    let reply: NestedReplyDTO?

    struct NestedReplyDTO: Decodable {
        let rpid: Int64?
    }

    enum CodingKeys: String, CodingKey {
        case rpid, reply
        case rpidStr = "rpid_str"
    }

    var resolvedRPID: Int64? {
        if let rpid, rpid > 0 { return rpid }
        if let rpidStr, let parsed = Int64(rpidStr), parsed > 0 { return parsed }
        if let nested = reply?.rpid, nested > 0 { return nested }
        return nil
    }
}

private struct EmotePanelResponseDTO: Decodable {
    let packages: [PackageDTO]?

    struct PackageDTO: Decodable {
        let id: Int64?
        let text: String?
        let url: String?
        let type: Int?
        let emote: [ItemDTO]?
    }

    struct ItemDTO: Decodable {
        let id: Int64?
        let text: String?
        let url: String?
        let type: Int?
    }
}

private struct UploadBFSResponseDTO: Decodable {
    let imageURL: String?
    let imageWidth: Int?
    let imageHeight: Int?
    let imgSize: Double?

    enum CodingKeys: String, CodingKey {
        case imageURL = "image_url"
        case imageWidth = "image_width"
        case imageHeight = "image_height"
        case imgSize = "img_size"
    }
}

extension BiliAPI {
    private static let commentUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func comments(
        aid: Int64,
        type: Int = 1,
        page: Int = 1,
        sort: Int,
        offset: String = ""
    ) async throws -> CommentListDTO {
        let paginationStr: String
        if let data = try? JSONSerialization.data(withJSONObject: ["offset": offset]),
           let json = String(data: data, encoding: .utf8) {
            paginationStr = json
        } else {
            paginationStr = #"{"offset":""}"#
        }
        let params: [String: String] = [
            "oid": "\(aid)",
            "type": "\(type)",
            "mode": sort == 0 ? "2" : "3",
            "pagination_str": paginationStr,
            "plat": "1",
            "seek_rpid": "",
            "web_location": "1315875",
        ]
        let signed = await WBISigner.shared.sign(params)
        return try await HTTPClient.shared.get("/x/v2/reply/wbi/main", query: signed)
    }

    static func deleteComment(aid: Int64, rpid: Int64, type: Int = 1) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/v2/reply/del",
            form: [
                "oid": "\(aid)",
                "type": "\(type)",
                "rpid": "\(rpid)",
            ]
        )
    }

    @discardableResult
    static func addComment(
        aid: Int64,
        message: String,
        type: Int = 1,
        pictures: [UploadedCommentImage] = []
    ) async throws -> Int64? {
        var form: [String: String] = [
            "oid": "\(aid)",
            "type": "\(type)",
            "message": message,
            "plat": "1",
        ]
        if let picturesJSON = encodeCommentPictures(pictures) {
            form["pictures"] = picturesJSON
        }
        let envelope: BiliResponse<AddCommentResponseDTO> = try await HTTPClient.shared.postEnvelope(
            "/x/v2/reply/add",
            form: form
        )
        guard envelope.code == 0 else {
            throw APIError.server(code: envelope.code, message: envelope.message ?? "")
        }
        return envelope.data?.resolvedRPID
    }

    @discardableResult
    static func addReply(
        aid: Int64,
        root: Int,
        parent: Int,
        message: String,
        type: Int = 1,
        pictures: [UploadedCommentImage] = []
    ) async throws -> Int64? {
        var form: [String: String] = [
            "oid": "\(aid)",
            "type": "\(type)",
            "message": message,
            "plat": "1",
            "root": "\(root)",
            "parent": "\(parent)",
        ]
        if let picturesJSON = encodeCommentPictures(pictures) {
            form["pictures"] = picturesJSON
        }
        let envelope: BiliResponse<AddCommentResponseDTO> = try await HTTPClient.shared.postEnvelope(
            "/x/v2/reply/add",
            form: form
        )
        guard envelope.code == 0 else {
            throw APIError.server(code: envelope.code, message: envelope.message ?? "")
        }
        return envelope.data?.resolvedRPID
    }

    static func replies(
        aid: Int64,
        root: Int64,
        page: Int,
        pageSize: Int = 20,
        type: Int = 1
    ) async throws -> CommentListDTO {
        let query = QueryEncoder.encode([
            "oid": "\(aid)",
            "type": "\(type)",
            "root": "\(root)",
            "pn": "\(page)",
            "ps": "\(pageSize)",
        ])
        return try await HTTPClient.shared.get("/x/v2/reply/reply", query: query)
    }

    static func setCommentLiked(aid: Int64, rpid: Int64, liked: Bool, type: Int = 1) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/v2/reply/action",
            form: [
                "oid": "\(aid)",
                "type": "\(type)",
                "rpid": "\(rpid)",
                "action": liked ? "1" : "0",
            ]
        )
    }

    static func dislikeComment(oid: Int64, rpid: Int64, type: Int = 1, disliked: Bool) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/v2/reply/hate",
            form: [
                "oid": "\(oid)",
                "type": "\(type)",
                "rpid": "\(rpid)",
                "action": disliked ? "1" : "0",
            ]
        )
    }

    static func commentEmotePackages() async -> [CommentEmotePackage] {
        let query = QueryEncoder.encode(["business": "reply"])
        guard let response: EmotePanelResponseDTO = try? await HTTPClient.shared.get(
            "/x/emote/user/panel/web",
            query: query
        ) else {
            return []
        }

        return (response.packages ?? []).compactMap { pkg in
            guard let id = pkg.id,
                  let title = pkg.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty
            else { return nil }
            let pkgType = pkg.type ?? 1
            var seen = Set<String>()
            let items: [CommentEmoteItem] = (pkg.emote ?? []).compactMap { emote in
                guard let text = emote.text, !text.isEmpty, seen.insert(text).inserted else {
                    return nil
                }
                let itemType = emote.type ?? pkgType
                let url = itemType == 4 ? nil : BiliURL.image(emote.url, thumbnailWidth: 96)
                return CommentEmoteItem(
                    id: emote.id ?? Int64(text.hashValue),
                    text: text,
                    url: url,
                    type: itemType
                )
            }
            guard !items.isEmpty else { return nil }
            return CommentEmotePackage(
                id: id,
                text: title,
                url: BiliURL.image(pkg.url, thumbnailWidth: 96),
                type: pkgType,
                emotes: items
            )
        }
    }

    static func uploadCommentImage(data: Data, fileName: String) async throws -> UploadedCommentImage {
        guard !data.isEmpty else {
            throw APIError.emptyData
        }
        guard let url = URL(string: HTTPClient.apiBase + "/x/dynamic/feed/draw/upload_bfs") else {
            throw APIError.invalidURL
        }

        let loginCookie = KeychainStore.load(.loginCookie)
        let anonymousCookie = UserDefaults.standard.string(forKey: "bili.cookie")
        let csrf = extractCookieValue("bili_jct", from: loginCookie) ?? ""
        let cookieHeader = mergedCookieHeader(anonymous: anonymousCookie, login: loginCookie)

        let boundary = "Boundary-\(UUID().uuidString)"
        let safeFileName = fileName.isEmpty ? "comment.jpg" : fileName
        let mimeType = inferredImageMimeType(for: safeFileName)

        var body = Data()
        appendFormField(name: "biz", value: "new_dyn", boundary: boundary, to: &body)
        appendFormField(name: "category", value: "daily", boundary: boundary, to: &body)
        if !csrf.isEmpty {
            appendFormField(name: "csrf", value: csrf, boundary: boundary, to: &body)
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file_up\"; filename=\"\(safeFileName)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.httpBody = body
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(commentUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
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
            throw APIError.server(code: http.statusCode, message: "图片上传失败（\(http.statusCode)）")
        }

        let envelope: BiliResponse<UploadBFSResponseDTO>
        do {
            envelope = try JSONDecoder().decode(BiliResponse<UploadBFSResponseDTO>.self, from: responseData)
        } catch {
            throw APIError.decoding(error)
        }

        guard envelope.code == 0 else {
            throw APIError.server(code: envelope.code, message: envelope.message ?? "图片上传失败")
        }
        guard let payload = envelope.data,
              let imageURL = payload.imageURL,
              !imageURL.isEmpty
        else {
            throw APIError.emptyData
        }

        return UploadedCommentImage(
            imageURL: imageURL,
            imageWidth: payload.imageWidth ?? 0,
            imageHeight: payload.imageHeight ?? 0,
            imageSize: payload.imgSize ?? (Double(data.count) / 1024.0)
        )
    }

    static func verifyCommentPublicVisibility(
        oid: Int64,
        type: Int = 1,
        rpid: Int64,
        root: Int64? = nil
    ) async -> CommentVisibilityResult {
        guard oid > 0, rpid > 0 else { return .indeterminate }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        let guestSession = URLSession(configuration: config)
        defer { guestSession.invalidateAndCancel() }

        if let root, root > 0 {
            let query = QueryEncoder.encode([
                "oid": "\(oid)",
                "type": "\(type)",
                "root": "\(root)",
                "pn": "1",
                "ps": "20",
            ])
            if let result = await fetchGuestCommentList(
                session: guestSession,
                path: "/x/v2/reply/reply",
                query: query,
                targetRPID: rpid
            ) {
                return result
            }
            return .indeterminate
        }

        let legacyQuery = QueryEncoder.encode([
            "oid": "\(oid)",
            "type": "\(type)",
            "mode": "2",
            "ps": "20",
            "next": "0",
        ])
        if let result = await fetchGuestCommentList(
            session: guestSession,
            path: "/x/v2/reply/main",
            query: legacyQuery,
            targetRPID: rpid
        ) {
            return result
        }

        let wbiQuery = await WBISigner.shared.sign([
            "oid": "\(oid)",
            "type": "\(type)",
            "mode": "2",
            "pagination_str": #"{"offset":""}"#,
            "plat": "1",
            "seek_rpid": "",
            "web_location": "1315875",
        ])
        if let result = await fetchGuestCommentList(
            session: guestSession,
            path: "/x/v2/reply/wbi/main",
            query: wbiQuery,
            targetRPID: rpid
        ) {
            return result
        }

        return .indeterminate
    }

    private static func fetchGuestCommentList(
        session: URLSession,
        path: String,
        query: String,
        targetRPID: Int64
    ) async -> CommentVisibilityResult? {
        guard let url = URL(string: "\(HTTPClient.apiBase)\(path)?\(query)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue(commentUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let envelope = try? JSONDecoder().decode(BiliResponse<CommentListDTO>.self, from: data),
              envelope.code == 0,
              let list = envelope.data
        else {
            return nil
        }

        var ids = Set<Int64>()
        if let topID = list.top?.rpid?.value { ids.insert(Int64(topID)) }
        if let upperTop = list.upper?.top?.rpid?.value { ids.insert(Int64(upperTop)) }
        for item in list.topReplies ?? [] {
            if let id = item.rpid?.value { ids.insert(Int64(id)) }
        }
        for item in list.replies ?? [] {
            if let id = item.rpid?.value { ids.insert(Int64(id)) }
        }

        if ids.contains(targetRPID) {
            return .visible
        }
        return .hidden
    }

    private static func encodeCommentPictures(_ pictures: [UploadedCommentImage]) -> String? {
        guard !pictures.isEmpty else { return nil }
        let payload: [[String: Any]] = pictures.map { pic in
            [
                "img_src": pic.imageURL,
                "img_width": pic.imageWidth,
                "img_height": pic.imageHeight,
                "img_size": pic.imageSize,
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return json
    }

    private static func appendFormField(name: String, value: String, boundary: String, to data: inout Data) {
        data.append(Data("--\(boundary)\r\n".utf8))
        data.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
        data.append(Data("\(value)\r\n".utf8))
    }

    private static func inferredImageMimeType(for fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        default: return "image/jpeg"
        }
    }

    private static func extractCookieValue(_ key: String, from cookie: String?) -> String? {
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

    private static func mergedCookieHeader(anonymous: String?, login: String?) -> String {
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
