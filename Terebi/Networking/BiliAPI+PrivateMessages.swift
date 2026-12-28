import Foundation

struct SocialAccountContext: Sendable {
    let sessionID: UUID
    let mid: Int64
    let cookie: String
    let csrf: String

    @MainActor
    static func capture() throws -> Self {
        guard let profile = AuthStore.shared.profile,
              let cookie = KeychainStore.load(.loginCookie),
              let csrf = cookie.split(separator: ";").compactMap({ pair -> String? in
                  let parts = pair.split(separator: "=", maxSplits: 1)
                  guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "bili_jct" else { return nil }
                  return parts[1].trimmingCharacters(in: .whitespaces)
              }).first, !csrf.isEmpty else {
            throw APIError.server(code: -101, message: "请先登录")
        }
        return Self(sessionID: AuthStore.shared.sessionID, mid: profile.mid, cookie: cookie, csrf: csrf)
    }

    @MainActor
    func validate() throws {
        try Task.checkCancellation()
        guard AuthStore.shared.sessionID == sessionID, AuthStore.shared.profile?.mid == mid else { throw CancellationError() }
    }
}

enum SocialRequest {
    static func send(_ url: URL, account: SocialAccountContext, body: Data? = nil, contentType: String? = nil) async throws -> SpaceJSON? {
        try await account.validate()
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.timeoutInterval = 30
        request.httpShouldHandleCookies = false
        request.setValue(account.cookie, forHTTPHeaderField: "Cookie")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("https://message.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        try await account.validate()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError.server(code: (response as? HTTPURLResponse)?.statusCode ?? -1, message: "请求失败，请稍后重试")
        }
        let envelope = try JSONDecoder().decode(BiliResponse<SpaceJSON>.self, from: data)
        guard envelope.code == 0 else { throw APIError.server(code: envelope.code, message: envelope.message ?? "请求失败") }
        return envelope.data ?? envelope.result
    }

    static func form(_ fields: [String: String]) -> Data {
        Data(QueryEncoder.encode(fields).utf8)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

struct PrivateMessage: Identifiable, Hashable, Sendable {
    let id: String
    let sequence: Int64
    let senderID: Int64
    let text: String
    let timestamp: Int64
    let imageURL: URL?

    init(id: String, sequence: Int64, senderID: Int64, text: String, timestamp: Int64, imageURL: URL? = nil) {
        self.id = id
        self.sequence = sequence
        self.senderID = senderID
        self.text = text
        self.timestamp = timestamp
        self.imageURL = imageURL
    }

    static func safeImageURL(_ raw: String?) -> URL? {
        guard let raw, var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(),
              ["hdslb.com", "biliimg.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              components.user == nil, components.password == nil,
              components.port == nil || components.port == (scheme == "https" ? 443 : 80)
        else { return nil }
        components.scheme = "https"
        components.port = nil
        return components.url
    }

    static func parse(_ value: SpaceJSON) -> Self? {
        guard let key = value["msg_key"]?.stringValue, let sender = value["sender_uid"]?.int64Value else { return nil }
        let kind = value["msg_type"]?.intValue ?? 0
        let withdrawn = value["msg_status"]?.intValue == 1 || kind == 5
        let content = value["content"]?.stringValue ?? ""
        let object = content.data(using: .utf8).flatMap { try? JSONDecoder().decode(SpaceJSON.self, from: $0) }
        let imageURL = !withdrawn && kind == 2 ? safeImageURL(object?["url"]?.stringValue) : nil
        let text: String
        if withdrawn { text = "消息已撤回" }
        else if kind == 1 { text = object?["content"]?.stringValue ?? "[无法读取的文本消息]" }
        else if kind == 2 { text = "[图片消息]" }
        else { text = object?["title"]?.stringValue ?? "[暂不支持的消息类型]" }
        return Self(id: key, sequence: value["msg_seqno"]?.int64Value ?? 0, senderID: sender, text: text, timestamp: value["timestamp"]?.int64Value ?? 0, imageURL: imageURL)
    }
}

struct PrivateProfile: Sendable {
    let name: String?
    let faceURL: URL?

    init(_ info: SpaceJSON?) {
        let value = info?["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        name = value.isEmpty ? nil : value
        let face = info?["pic_url"]?.stringValue ?? info?["face"]?.stringValue
        faceURL = face.flatMap { PrivateMessage.safeImageURL($0.hasPrefix("//") ? "https:" + $0 : $0) }
    }
}

struct PrivateConversation: Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    let preview: String
    let unread: Int
    let timestamp: Int64
    let faceURL: URL?

    var date: Date? {
        guard timestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(timestamp) / 1_000_000)
    }

    static func parse(_ value: SpaceJSON) -> Self? {
        guard value["session_type"]?.intValue == 1, let mid = value["talker_id"]?.int64Value, mid > 0 else { return nil }
        let profile = PrivateProfile(value["account_info"])
        return Self(
            id: mid,
            name: profile.name ?? "UID \(mid)",
            preview: value["last_msg"].flatMap(PrivateMessage.parse)?.text ?? "暂无消息",
            unread: max(0, value["unread_count"]?.intValue ?? 0),
            timestamp: value["session_ts"]?.int64Value ?? 0,
            faceURL: profile.faceURL
        )
    }
}

struct PrivateConversationsPage: Sendable {
    let items: [PrivateConversation]
    let cursor: Int64?
    let hasMore: Bool
}

struct PrivateMessagesPage: Sendable {
    let items: [PrivateMessage]
    let cursor: Int64?
    let hasMore: Bool
}

extension BiliAPI {
    @MainActor private static var privateProfiles: [Int64: (sessionID: UUID, expires: Date, profile: PrivateProfile?)] = [:]

    @MainActor
    static func privateProfile(mid: Int64, sessionID: UUID) async -> PrivateProfile? {
        guard mid > 0, sessionID == AuthStore.shared.sessionID, !Task.isCancelled else { return nil }
        if let cached = privateProfiles[mid], cached.sessionID == sessionID, cached.expires > .now {
            return cached.profile
        }
        let response = try? await spaceCard(mid: mid)
        guard sessionID == AuthStore.shared.sessionID, !Task.isCancelled else { return nil }
        let card = response?["card"]
        let profile = card?["mid"]?.int64Value == mid ? PrivateProfile(card) : nil
        if privateProfiles.count >= 256 {
            privateProfiles = privateProfiles.filter { $0.value.sessionID == sessionID && $0.value.expires > .now }
            if privateProfiles.count >= 256, let oldest = privateProfiles.min(by: { $0.value.expires < $1.value.expires }) {
                privateProfiles.removeValue(forKey: oldest.key)
            }
        }
        privateProfiles[mid] = (sessionID, Date.now.addingTimeInterval(profile == nil ? 60 : 900), profile)
        return profile
    }

    static func privateConversations(account: SocialAccountContext, before: Int64? = nil) async throws -> PrivateConversationsPage {
        var fields = ["session_type": "4", "group_fold": "1", "unfollow_fold": "0", "sort_rule": "2", "size": "30", "build": "0", "mobi_app": "web"]
        if let before { fields["end_ts"] = String(before) }
        let url = URL(string: "https://api.vc.bilibili.com/session_svr/v1/session_svr/get_sessions?" + QueryEncoder.encode(fields))!
        let data = try await SocialRequest.send(url, account: account)
        let raw = data?["session_list"]?.arrayValue ?? []
        let items = raw.compactMap(PrivateConversation.parse)
        return PrivateConversationsPage(items: items, cursor: raw.compactMap { $0["session_ts"]?.int64Value }.filter { $0 > 0 }.min(), hasMore: data?["has_more"]?.boolValue ?? false)
    }

    static func privateMessages(peerID: Int64, account: SocialAccountContext, before: Int64? = nil) async throws -> PrivateMessagesPage {
        guard peerID > 0 else { throw APIError.invalidURL }
        var fields = ["talker_id": String(peerID), "session_type": "1", "size": "30", "sender_device_id": "1", "build": "0", "mobi_app": "web"]
        if let before { fields["begin_seqno"] = String(before) }
        let url = URL(string: "https://api.vc.bilibili.com/svr_sync/v1/svr_sync/fetch_session_msgs?" + QueryEncoder.encode(fields))!
        let data: SpaceJSON?
        do { data = try await SocialRequest.send(url, account: account) }
        catch APIError.server(let code, _) where code == 1000004 { return PrivateMessagesPage(items: [], cursor: nil, hasMore: false) }
        let raw = data?["messages"]?.arrayValue ?? []
        return PrivateMessagesPage(items: raw.compactMap(PrivateMessage.parse).sorted { $0.sequence < $1.sequence }, cursor: raw.compactMap { $0["msg_seqno"]?.int64Value }.filter { $0 > 0 }.min(), hasMore: data?["has_more"]?.boolValue ?? false)
    }

    static func privateTextPayload(_ text: String) throws -> Data {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError.server(code: -400, message: "请输入消息")
        }
        let data = try JSONSerialization.data(withJSONObject: ["content": text], options: [.withoutEscapingSlashes])
        guard data.count <= 2000 else { throw APIError.server(code: -400, message: "消息过长，编码后最多 2000 字节") }
        return data
    }

    static func sendPrivateText(_ text: String, peerID: Int64, account: SocialAccountContext) async throws -> PrivateMessage {
        guard peerID > 0, peerID != account.mid else { throw APIError.server(code: -400, message: "请选择其他用户") }
        let content = try privateTextPayload(text)
        let timestamp = Int64(Date().timeIntervalSince1970)
        let fields = ["msg[sender_uid]": String(account.mid), "msg[receiver_id]": String(peerID), "msg[receiver_type]": "1", "msg[msg_type]": "1", "msg[msg_status]": "0", "msg[dev_id]": UUID().uuidString, "msg[timestamp]": String(timestamp), "msg[new_face_version]": "1", "msg[content]": String(decoding: content, as: UTF8.self), "csrf": account.csrf, "csrf_token": account.csrf, "build": "0", "mobi_app": "web"]
        let data = try await SocialRequest.send(URL(string: "https://api.vc.bilibili.com/web_im/v1/web_im/send_msg")!, account: account, body: SocialRequest.form(fields), contentType: "application/x-www-form-urlencoded")
        guard let id = data?["msg_key"]?.stringValue else { throw APIError.server(code: -1, message: "发送结果无法确认，请刷新会话后再决定是否重发") }
        return PrivateMessage(id: id, sequence: 0, senderID: account.mid, text: text, timestamp: timestamp)
    }
}
