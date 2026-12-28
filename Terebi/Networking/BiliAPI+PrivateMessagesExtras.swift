import Foundation

struct PrivateImageAttachment: Sendable, Equatable {
    let url: String
    let width: Int
    let height: Int
    let imageType: String
    let original: Int
    let size: Double

    init(
        url: String,
        width: Int,
        height: Int,
        imageType: String,
        original: Int = 1,
        size: Double
    ) {
        self.url = url
        self.width = width
        self.height = height
        self.imageType = imageType
        self.original = original
        self.size = size
    }
}

private struct PrivateImageMessagePayload: Encodable {
    let url: String
    let height: Int
    let width: Int
    let imageType: String
    let original: Int
    let size: Double
}

struct PrivateUnreadCount: Sendable, Equatable, Codable {
    let unfollowUnread: Int
    let followUnread: Int
    let unfollowPushMsg: Int
    let dustbinPushMsg: Int
    let dustbinUnread: Int
    let bizMsgUnfollowUnread: Int
    let bizMsgFollowUnread: Int

    var total: Int {
        unfollowUnread + followUnread + unfollowPushMsg + dustbinPushMsg + dustbinUnread + bizMsgUnfollowUnread + bizMsgFollowUnread
    }

    static let zero = PrivateUnreadCount(
        unfollowUnread: 0,
        followUnread: 0,
        unfollowPushMsg: 0,
        dustbinPushMsg: 0,
        dustbinUnread: 0,
        bizMsgUnfollowUnread: 0,
        bizMsgFollowUnread: 0
    )

    init(
        unfollowUnread: Int,
        followUnread: Int,
        unfollowPushMsg: Int,
        dustbinPushMsg: Int,
        dustbinUnread: Int,
        bizMsgUnfollowUnread: Int,
        bizMsgFollowUnread: Int
    ) {
        self.unfollowUnread = max(0, unfollowUnread)
        self.followUnread = max(0, followUnread)
        self.unfollowPushMsg = max(0, unfollowPushMsg)
        self.dustbinPushMsg = max(0, dustbinPushMsg)
        self.dustbinUnread = max(0, dustbinUnread)
        self.bizMsgUnfollowUnread = max(0, bizMsgUnfollowUnread)
        self.bizMsgFollowUnread = max(0, bizMsgFollowUnread)
    }

    init(_ json: SpaceJSON?) {
        self.init(
            unfollowUnread: json?["unfollow_unread"]?.intValue ?? 0,
            followUnread: json?["follow_unread"]?.intValue ?? 0,
            unfollowPushMsg: json?["unfollow_push_msg"]?.intValue ?? 0,
            dustbinPushMsg: json?["dustbin_push_msg"]?.intValue ?? 0,
            dustbinUnread: json?["dustbin_unread"]?.intValue ?? 0,
            bizMsgUnfollowUnread: json?["biz_msg_unfollow_unread"]?.intValue ?? 0,
            bizMsgFollowUnread: json?["biz_msg_follow_unread"]?.intValue ?? 0
        )
    }
}

extension BiliAPI {
    static func markPrivateSessionRead(
        peerID: Int64,
        ackSeqno: Int64,
        sessionType: Int = 1,
        account: SocialAccountContext
    ) async throws {
        guard peerID > 0, sessionType > 0, ackSeqno >= 0 else {
            throw APIError.server(code: -400, message: "参数无效")
        }
        let fields = [
            "talker_id": String(peerID),
            "session_type": String(sessionType),
            "ack_seqno": String(ackSeqno),
            "build": "0",
            "mobi_app": "web",
            "csrf": account.csrf,
            "csrf_token": account.csrf,
        ]
        let url = URL(string: "https://api.vc.bilibili.com/session_svr/v1/session_svr/update_ack")!
        _ = try await SocialRequest.send(
            url,
            account: account,
            body: SocialRequest.form(fields),
            contentType: "application/x-www-form-urlencoded"
        )
    }

    static func setPrivateSessionPinned(
        peerID: Int64,
        pinned: Bool,
        sessionType: Int = 1,
        account: SocialAccountContext
    ) async throws {
        guard peerID > 0, sessionType > 0 else {
            throw APIError.server(code: -400, message: "参数无效")
        }
        let fields = [
            "talker_id": String(peerID),
            "session_type": String(sessionType),
            "op_type": pinned ? "0" : "1",
            "build": "0",
            "mobi_app": "web",
            "csrf": account.csrf,
            "csrf_token": account.csrf,
        ]
        let url = URL(string: "https://api.vc.bilibili.com/session_svr/v1/session_svr/set_top")!
        _ = try await SocialRequest.send(
            url,
            account: account,
            body: SocialRequest.form(fields),
            contentType: "application/x-www-form-urlencoded"
        )
    }

    static func setPrivateSessionDoNotDisturb(
        peerID: Int64,
        enabled: Bool,
        account: SocialAccountContext
    ) async throws {
        guard peerID > 0, peerID != account.mid else {
            throw APIError.server(code: -400, message: "请选择其他用户")
        }
        let fields = [
            "uid": String(account.mid),
            "dnd_uid": String(peerID),
            "setting": enabled ? "1" : "0",
            "csrf": account.csrf,
            "csrf_token": account.csrf,
        ]
        let url = URL(string: "https://api.vc.bilibili.com/link_setting/v1/link_setting/set_msg_dnd")!
        _ = try await SocialRequest.send(
            url,
            account: account,
            body: SocialRequest.form(fields),
            contentType: "application/x-www-form-urlencoded"
        )
    }

    static func removePrivateSession(
        peerID: Int64,
        sessionType: Int = 1,
        account: SocialAccountContext
    ) async throws {
        guard peerID > 0, sessionType > 0 else {
            throw APIError.server(code: -400, message: "参数无效")
        }
        let fields = [
            "talker_id": String(peerID),
            "session_type": String(sessionType),
            "build": "0",
            "mobi_app": "web",
            "csrf": account.csrf,
            "csrf_token": account.csrf,
        ]
        let url = URL(string: "https://api.vc.bilibili.com/session_svr/v1/session_svr/remove_session")!
        _ = try await SocialRequest.send(
            url,
            account: account,
            body: SocialRequest.form(fields),
            contentType: "application/x-www-form-urlencoded"
        )
    }

    static func recallPrivateMessage(
        msgKey: String,
        peerID: Int64,
        account: SocialAccountContext
    ) async throws {
        let trimmedKey = msgKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard peerID > 0, peerID != account.mid, !trimmedKey.isEmpty else {
            throw APIError.server(code: -400, message: "参数无效")
        }
        let timestamp = Int64(Date().timeIntervalSince1970)
        let fields = [
            "msg[sender_uid]": String(account.mid),
            "msg[receiver_id]": String(peerID),
            "msg[receiver_type]": "1",
            "msg[msg_type]": "5",
            "msg[msg_status]": "0",
            "msg[dev_id]": UUID().uuidString,
            "msg[timestamp]": String(timestamp),
            "msg[new_face_version]": "1",
            "msg[content]": trimmedKey,
            "csrf": account.csrf,
            "csrf_token": account.csrf,
            "build": "0",
            "mobi_app": "web",
        ]
        let url = URL(string: "https://api.vc.bilibili.com/web_im/v1/web_im/send_msg")!
        _ = try await SocialRequest.send(
            url,
            account: account,
            body: SocialRequest.form(fields),
            contentType: "application/x-www-form-urlencoded"
        )
    }

    static func privateImagePayload(_ image: PrivateImageAttachment) throws -> Data {
        guard let safeURL = PrivateMessage.safeImageURL(image.url) else {
            throw APIError.server(code: -400, message: "图片地址无效")
        }
        guard image.width >= 0, image.height >= 0, image.size >= 0 else {
            throw APIError.server(code: -400, message: "图片参数无效")
        }
        let rawType = image.imageType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedType = rawType == "jpg" ? "jpeg" : rawType
        guard !normalizedType.isEmpty else {
            throw APIError.server(code: -400, message: "图片格式无效")
        }
        let payload = PrivateImageMessagePayload(
            url: safeURL.absoluteString,
            height: image.height,
            width: image.width,
            imageType: normalizedType,
            original: image.original == 0 ? 0 : 1,
            size: image.size
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(payload)
    }

    static func sendPrivateImage(
        _ image: PrivateImageAttachment,
        peerID: Int64,
        account: SocialAccountContext
    ) async throws -> PrivateMessage {
        guard peerID > 0, peerID != account.mid else {
            throw APIError.server(code: -400, message: "请选择其他用户")
        }
        guard let safeURL = PrivateMessage.safeImageURL(image.url) else {
            throw APIError.server(code: -400, message: "图片地址无效")
        }
        let content = try privateImagePayload(image)
        let timestamp = Int64(Date().timeIntervalSince1970)
        let fields = [
            "msg[sender_uid]": String(account.mid),
            "msg[receiver_id]": String(peerID),
            "msg[receiver_type]": "1",
            "msg[msg_type]": "2",
            "msg[msg_status]": "0",
            "msg[dev_id]": UUID().uuidString,
            "msg[timestamp]": String(timestamp),
            "msg[new_face_version]": "1",
            "msg[content]": String(decoding: content, as: UTF8.self),
            "csrf": account.csrf,
            "csrf_token": account.csrf,
            "build": "0",
            "mobi_app": "web",
        ]
        let url = URL(string: "https://api.vc.bilibili.com/web_im/v1/web_im/send_msg")!
        let data = try await SocialRequest.send(
            url,
            account: account,
            body: SocialRequest.form(fields),
            contentType: "application/x-www-form-urlencoded"
        )
        guard let id = data?["msg_key"]?.stringValue else {
            throw APIError.server(code: -1, message: "发送结果无法确认，请刷新会话后再决定是否重发")
        }
        return PrivateMessage(
            id: id,
            sequence: 0,
            senderID: account.mid,
            text: "[图片消息]",
            timestamp: timestamp,
            imageURL: safeURL
        )
    }

    static func sendPrivateImage(
        data: Data,
        fileName: String,
        peerID: Int64,
        account: SocialAccountContext
    ) async throws -> PrivateMessage {
        guard !data.isEmpty else {
            throw APIError.emptyData
        }
        guard peerID > 0, peerID != account.mid else {
            throw APIError.server(code: -400, message: "请选择其他用户")
        }
        let uploaded = try await uploadCommentImage(data: data, fileName: fileName)
        let ext = (fileName as NSString).pathExtension.lowercased()
        let imageType: String
        switch ext {
        case "png", "webp", "gif", "heic", "jpeg":
            imageType = ext
        case "jpg":
            imageType = "jpeg"
        default:
            imageType = "jpeg"
        }
        let attachment = PrivateImageAttachment(
            url: uploaded.imageURL,
            width: uploaded.imageWidth,
            height: uploaded.imageHeight,
            imageType: imageType,
            original: 1,
            size: uploaded.imageSize
        )
        return try await sendPrivateImage(attachment, peerID: peerID, account: account)
    }

    static func privateUnreadCount(account: SocialAccountContext) async throws -> PrivateUnreadCount {
        let fields = [
            "build": "0",
            "mobi_app": "web",
            "unread_type": "0",
            "show_unfollow_list": "1",
        ]
        let url = URL(string: "https://api.vc.bilibili.com/session_svr/v1/session_svr/single_unread?" + QueryEncoder.encode(fields))!
        let data = try await SocialRequest.send(url, account: account)
        return PrivateUnreadCount(data)
    }

    @discardableResult
    static func clearAllPrivateUnread(account: SocialAccountContext) async throws -> Int {
        var cleared = 0
        var before: Int64?
        for _ in 0..<10 {
            var fields = [
                "session_type": "4",
                "group_fold": "0",
                "unfollow_fold": "0",
                "sort_rule": "2",
                "size": "50",
                "build": "0",
                "mobi_app": "web",
            ]
            if let before { fields["end_ts"] = String(before) }
            let url = URL(string: "https://api.vc.bilibili.com/session_svr/v1/session_svr/get_sessions?" + QueryEncoder.encode(fields))!
            let data = try await SocialRequest.send(url, account: account)
            let sessions = data?["session_list"]?.arrayValue ?? []
            for session in sessions {
                let unread = session["unread_count"]?.intValue ?? 0
                let talkerID = session["talker_id"]?.int64Value ?? 0
                let sessionType = session["session_type"]?.intValue ?? 1
                let maxSeqno = session["max_seqno"]?.int64Value ?? 0
                if unread > 0, talkerID > 0, sessionType > 0, maxSeqno > 0 {
                    try await markPrivateSessionRead(
                        peerID: talkerID,
                        ackSeqno: maxSeqno,
                        sessionType: sessionType,
                        account: account
                    )
                    cleared += 1
                }
            }
            let hasMore = data?["has_more"]?.boolValue ?? false
            let nextCursor = sessions.compactMap { $0["session_ts"]?.int64Value }.filter { $0 > 0 }.min()
            guard hasMore, let nextCursor, nextCursor != before else { break }
            before = nextCursor
        }
        return cleared
    }
}
