import Foundation

struct MessageUnreadCount: Sendable, Equatable {
    let reply: Int
    let at: Int
    let like: Int
    let sysMsg: Int

    var total: Int {
        reply + at + like + sysMsg
    }

    static let zero = MessageUnreadCount(reply: 0, at: 0, like: 0, sysMsg: 0)
}

enum MessageNotificationKind: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case reply
    case at
    case like
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reply: return "回复我的"
        case .at: return "@我的"
        case .like: return "收到的赞"
        case .system: return "系统通知"
        }
    }

    var systemImage: String {
        switch self {
        case .reply: return "bubble.left.and.bubble.right"
        case .at: return "at"
        case .like: return "hand.thumbsup"
        case .system: return "bell.badge"
        }
    }

    var emptyTitle: String {
        switch self {
        case .reply: return "暂无回复"
        case .at: return "暂无 @ 我的消息"
        case .like: return "暂无收到的赞"
        case .system: return "暂无系统通知"
        }
    }

    var emptyDescription: String {
        switch self {
        case .reply: return "有人回复你的评论或动态时会显示在这里"
        case .at: return "有人在评论或动态中 @ 你时会显示在这里"
        case .like: return "收到其他用户的点赞时会显示在这里"
        case .system: return "来自哔哩哔哩官方的系统通知会显示在这里"
        }
    }

    func unreadCount(in unread: MessageUnreadCount) -> Int {
        switch self {
        case .reply: return unread.reply
        case .at: return unread.at
        case .like: return unread.like
        case .system: return unread.sysMsg
        }
    }
}

struct MessageNotificationItem: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let kind: MessageNotificationKind
    let senderMid: Int64?
    let senderName: String
    let senderFaceURL: URL?
    let actionSummary: String
    let contentText: String
    let sourceTitle: String?
    let sourceImageURL: URL?
    let targetBVID: String?
    let targetURI: URL?
    let timestamp: Date
    let isUnread: Bool
}

struct MessageCursorPage: Sendable, Equatable {
    let items: [MessageNotificationItem]
    let cursorID: Int64
    let cursorTime: Int64
    let hasMore: Bool
}

private struct FlexibleInt64: Decodable, Hashable, Sendable {
    let value: Int64

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int64 = try? container.decode(Int64.self) {
            value = int64
        } else if let int = try? container.decode(Int.self) {
            value = Int64(int)
        } else if let double = try? container.decode(Double.self) {
            value = Int64(exactly: double.rounded(.towardZero)) ?? 0
        } else if let string = try? container.decode(String.self) {
            value = Int64(string.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        } else {
            value = 0
        }
    }
}

private struct MessageUnreadDTO: Decodable, Sendable {
    let at: FlexibleInt?
    let like: FlexibleInt?
    let reply: FlexibleInt?
    let sysMsg: FlexibleInt?

    enum CodingKeys: String, CodingKey {
        case at, like, reply
        case sysMsg = "sys_msg"
    }
}

private struct MsgFeedCursorDTO: Decodable, Sendable {
    let isEnd: Bool?
    let id: FlexibleInt64?
    let time: FlexibleInt64?

    enum CodingKeys: String, CodingKey {
        case id, time
        case isEnd = "is_end"
    }
}

private struct MsgFeedUserDTO: Decodable, Sendable {
    let mid: FlexibleInt64?
    let nickname: String?
    let avatar: String?
}

private struct MsgFeedTargetDTO: Decodable, Sendable {
    let subjectID: FlexibleInt64?
    let itemID: FlexibleInt64?
    let type: String?
    let businessID: FlexibleInt?
    let business: String?
    let title: String?
    let desc: String?
    let image: String?
    let uri: String?
    let nativeURI: String?
    let sourceContent: String?
    let targetReplyContent: String?
    let rootReplyContent: String?

    enum CodingKeys: String, CodingKey {
        case type, business, title, desc, image, uri
        case subjectID = "subject_id"
        case itemID = "item_id"
        case businessID = "business_id"
        case nativeURI = "native_uri"
        case sourceContent = "source_content"
        case targetReplyContent = "target_reply_content"
        case rootReplyContent = "root_reply_content"
    }
}

private struct ReplyFeedResponseDTO: Decodable, Sendable {
    struct EntryDTO: Decodable, Sendable {
        let id: FlexibleInt64?
        let user: MsgFeedUserDTO?
        let item: MsgFeedTargetDTO?
        let counts: FlexibleInt?
        let replyTime: FlexibleInt64?

        enum CodingKeys: String, CodingKey {
            case id, user, item, counts
            case replyTime = "reply_time"
        }
    }

    let cursor: MsgFeedCursorDTO?
    let items: [EntryDTO]?
    let lastViewAt: FlexibleInt64?

    enum CodingKeys: String, CodingKey {
        case cursor, items
        case lastViewAt = "last_view_at"
    }
}

private struct AtFeedResponseDTO: Decodable, Sendable {
    struct EntryDTO: Decodable, Sendable {
        let id: FlexibleInt64?
        let user: MsgFeedUserDTO?
        let item: MsgFeedTargetDTO?
        let atTime: FlexibleInt64?

        enum CodingKeys: String, CodingKey {
            case id, user, item
            case atTime = "at_time"
        }
    }

    let cursor: MsgFeedCursorDTO?
    let items: [EntryDTO]?
    let lastViewAt: FlexibleInt64?

    enum CodingKeys: String, CodingKey {
        case cursor, items
        case lastViewAt = "last_view_at"
    }
}

private struct LikeFeedResponseDTO: Decodable, Sendable {
    struct EntryDTO: Decodable, Sendable {
        let id: FlexibleInt64?
        let users: [MsgFeedUserDTO]?
        let item: MsgFeedTargetDTO?
        let counts: FlexibleInt?
        let likeTime: FlexibleInt64?

        enum CodingKeys: String, CodingKey {
            case id, users, item, counts
            case likeTime = "like_time"
        }
    }

    struct LatestDTO: Decodable, Sendable {
        let items: [EntryDTO]?
        let lastViewAt: FlexibleInt64?

        enum CodingKeys: String, CodingKey {
            case items
            case lastViewAt = "last_view_at"
        }
    }

    struct TotalDTO: Decodable, Sendable {
        let cursor: MsgFeedCursorDTO?
        let items: [EntryDTO]?
    }

    let latest: LatestDTO?
    let total: TotalDTO?
}

private struct SystemNotifyResponseDTO: Decodable, Sendable {
    struct EntryDTO: Decodable, Sendable {
        let id: FlexibleInt64?
        let cursor: FlexibleInt64?
        let title: String?
        let content: String?
        let timeAt: String?
        let cardURI: String?
        let cardBrief: String?
        let cardMsgBrief: String?
        let cardCover: String?

        enum CodingKeys: String, CodingKey {
            case id, cursor, title, content
            case timeAt = "time_at"
            case cardURI = "card_uri"
            case cardBrief = "card_brief"
            case cardMsgBrief = "card_msg_brief"
            case cardCover = "card_cover"
        }
    }

    let cursor: FlexibleInt64?
    let systemNotifyList: [EntryDTO]?

    enum CodingKeys: String, CodingKey {
        case cursor
        case systemNotifyList = "system_notify_list"
    }
}

extension BiliAPI {
    private static let messageBase = "https://message.bilibili.com"
    private static let messageHeaders = [
        "Referer": "https://message.bilibili.com/",
        "Origin": "https://message.bilibili.com",
    ]
    private static let systemMessagePageSize = 20

    static func messageUnreadCount() async -> MessageUnreadCount {
        guard let dto: MessageUnreadDTO = try? await HTTPClient.shared.get(
            "/x/msgfeed/unread",
            query: QueryEncoder.encode([
                "build": "0",
                "mobi_app": "web",
            ]),
            headers: messageHeaders
        ) else {
            return .zero
        }
        return MessageUnreadCount(
            reply: max(0, dto.reply?.value ?? 0),
            at: max(0, dto.at?.value ?? 0),
            like: max(0, dto.like?.value ?? 0),
            sysMsg: max(0, dto.sysMsg?.value ?? 0)
        )
    }

    static func replyMessages(id: Int64 = 0, time: Int64 = 0) async throws -> MessageCursorPage {
        var params: [String: String] = [
            "build": "0",
            "mobi_app": "web",
        ]
        if id > 0 { params["id"] = "\(id)" }
        if time > 0 { params["reply_time"] = "\(time)" }

        let response: ReplyFeedResponseDTO
        do {
            response = try await HTTPClient.shared.get(
                "/x/msgfeed/reply",
                query: QueryEncoder.encode(params),
                headers: messageHeaders
            )
        } catch APIError.emptyData {
            return MessageCursorPage(items: [], cursorID: 0, cursorTime: 0, hasMore: false)
        }

        let lastViewAt = response.lastViewAt?.value ?? 0
        let rawItems = response.items ?? []
        let items: [MessageNotificationItem] = rawItems.compactMap { entry in
            let entryID = entry.id?.value ?? 0
            let replyTime = entry.replyTime?.value ?? 0
            let senderMid = entry.user?.mid?.value
            let senderName = nonEmpty(entry.user?.nickname) ?? "哔哩哔哩用户"
            let business = nonEmpty(entry.item?.business) ?? "评论"
            let counts = entry.counts?.value ?? 1
            let actionSummary = counts > 1 ? "等 \(counts) 人回复了你的\(business)" : "回复了你的\(business)"
            let contentText = nonEmpty(entry.item?.sourceContent)
                ?? nonEmpty(entry.item?.desc)
                ?? nonEmpty(entry.item?.title)
                ?? ""
            let sourceTitle = nonEmpty(entry.item?.title)
                ?? nonEmpty(entry.item?.targetReplyContent)
                ?? nonEmpty(entry.item?.rootReplyContent)
            let targetBVID = extractBVID(from: entry.item)
            let targetURI = normalizeWebURL(entry.item?.uri) ?? normalizeWebURL(entry.item?.nativeURI)
            let isUnread = id == 0 && time == 0 && lastViewAt > 0 && replyTime > lastViewAt

            return MessageNotificationItem(
                id: "reply-\(entryID)-\(replyTime)",
                kind: .reply,
                senderMid: senderMid.flatMap { $0 > 0 ? $0 : nil },
                senderName: senderName,
                senderFaceURL: BiliURL.image(entry.user?.avatar, thumbnailWidth: 120),
                actionSummary: actionSummary,
                contentText: contentText,
                sourceTitle: sourceTitle,
                sourceImageURL: BiliURL.image(entry.item?.image, thumbnailWidth: 240),
                targetBVID: targetBVID,
                targetURI: targetURI,
                timestamp: Date(timeIntervalSince1970: TimeInterval(max(0, replyTime))),
                isUnread: isUnread
            )
        }

        let nextID = response.cursor?.id?.value ?? 0
        let nextTime = response.cursor?.time?.value ?? 0
        let cursorAdvanced = nextID > 0 && (nextID != id || nextTime != time)
        let hasMore = !(response.cursor?.isEnd ?? true) && cursorAdvanced && !items.isEmpty
        return MessageCursorPage(
            items: items,
            cursorID: nextID,
            cursorTime: nextTime,
            hasMore: hasMore
        )
    }

    static func atMessages(id: Int64 = 0, time: Int64 = 0) async throws -> MessageCursorPage {
        var params: [String: String] = [
            "build": "0",
            "mobi_app": "web",
        ]
        if id > 0 { params["id"] = "\(id)" }
        if time > 0 { params["at_time"] = "\(time)" }

        let response: AtFeedResponseDTO
        do {
            response = try await HTTPClient.shared.get(
                "/x/msgfeed/at",
                query: QueryEncoder.encode(params),
                headers: messageHeaders
            )
        } catch APIError.emptyData {
            return MessageCursorPage(items: [], cursorID: 0, cursorTime: 0, hasMore: false)
        }

        let lastViewAt = response.lastViewAt?.value ?? 0
        let rawItems = response.items ?? []
        let items: [MessageNotificationItem] = rawItems.compactMap { entry in
            let entryID = entry.id?.value ?? 0
            let atTime = entry.atTime?.value ?? 0
            let senderMid = entry.user?.mid?.value
            let senderName = nonEmpty(entry.user?.nickname) ?? "哔哩哔哩用户"
            let business = nonEmpty(entry.item?.business) ?? "评论"
            let actionSummary = "在\(business)中 @ 了你"
            let contentText = nonEmpty(entry.item?.sourceContent)
                ?? nonEmpty(entry.item?.desc)
                ?? nonEmpty(entry.item?.title)
                ?? ""
            let sourceTitle = nonEmpty(entry.item?.title)
            let targetBVID = extractBVID(from: entry.item)
            let targetURI = normalizeWebURL(entry.item?.uri) ?? normalizeWebURL(entry.item?.nativeURI)
            let isUnread = id == 0 && time == 0 && lastViewAt > 0 && atTime > lastViewAt

            return MessageNotificationItem(
                id: "at-\(entryID)-\(atTime)",
                kind: .at,
                senderMid: senderMid.flatMap { $0 > 0 ? $0 : nil },
                senderName: senderName,
                senderFaceURL: BiliURL.image(entry.user?.avatar, thumbnailWidth: 120),
                actionSummary: actionSummary,
                contentText: contentText,
                sourceTitle: sourceTitle,
                sourceImageURL: BiliURL.image(entry.item?.image, thumbnailWidth: 240),
                targetBVID: targetBVID,
                targetURI: targetURI,
                timestamp: Date(timeIntervalSince1970: TimeInterval(max(0, atTime))),
                isUnread: isUnread
            )
        }

        let nextID = response.cursor?.id?.value ?? 0
        let nextTime = response.cursor?.time?.value ?? 0
        let cursorAdvanced = nextID > 0 && (nextID != id || nextTime != time)
        let hasMore = !(response.cursor?.isEnd ?? true) && cursorAdvanced && !items.isEmpty
        return MessageCursorPage(
            items: items,
            cursorID: nextID,
            cursorTime: nextTime,
            hasMore: hasMore
        )
    }

    static func likeMessages(id: Int64 = 0, time: Int64 = 0) async throws -> MessageCursorPage {
        var params: [String: String] = [
            "build": "0",
            "mobi_app": "web",
        ]
        if id > 0 { params["id"] = "\(id)" }
        if time > 0 { params["like_time"] = "\(time)" }

        let response: LikeFeedResponseDTO
        do {
            response = try await HTTPClient.shared.get(
                "/x/msgfeed/like",
                query: QueryEncoder.encode(params),
                headers: messageHeaders
            )
        } catch APIError.emptyData {
            return MessageCursorPage(items: [], cursorID: 0, cursorTime: 0, hasMore: false)
        }

        let lastViewAt = response.latest?.lastViewAt?.value ?? 0
        let isFirstPage = id == 0 && time == 0
        var seenIDs = Set<String>()
        var merged: [MessageNotificationItem] = []

        func convert(_ entry: LikeFeedResponseDTO.EntryDTO, forceUnread: Bool) -> MessageNotificationItem {
            let entryID = entry.id?.value ?? 0
            let likeTime = entry.likeTime?.value ?? 0
            let primaryUser = entry.users?.first
            let senderMid = primaryUser?.mid?.value
            let senderName = nonEmpty(primaryUser?.nickname) ?? "哔哩哔哩用户"
            let business = nonEmpty(entry.item?.business) ?? "内容"
            let counts = max(entry.counts?.value ?? 0, entry.users?.count ?? 0)
            let actionSummary = counts > 1 ? "等 \(counts) 人赞了你的\(business)" : "赞了你的\(business)"
            let contentText = nonEmpty(entry.item?.title)
                ?? nonEmpty(entry.item?.desc)
                ?? ""
            let sourceTitle = nonEmpty(entry.item?.title)
            let targetBVID = extractBVID(from: entry.item)
            let targetURI = normalizeWebURL(entry.item?.uri) ?? normalizeWebURL(entry.item?.nativeURI)
            let isUnread = forceUnread || (isFirstPage && lastViewAt > 0 && likeTime > lastViewAt)

            return MessageNotificationItem(
                id: "like-\(entryID)",
                kind: .like,
                senderMid: senderMid.flatMap { $0 > 0 ? $0 : nil },
                senderName: senderName,
                senderFaceURL: BiliURL.image(primaryUser?.avatar, thumbnailWidth: 120),
                actionSummary: actionSummary,
                contentText: contentText,
                sourceTitle: sourceTitle,
                sourceImageURL: BiliURL.image(entry.item?.image, thumbnailWidth: 240),
                targetBVID: targetBVID,
                targetURI: targetURI,
                timestamp: Date(timeIntervalSince1970: TimeInterval(max(0, likeTime))),
                isUnread: isUnread
            )
        }

        if isFirstPage {
            for entry in response.latest?.items ?? [] {
                let item = convert(entry, forceUnread: true)
                if seenIDs.insert(item.id).inserted {
                    merged.append(item)
                }
            }
        }

        let totalEntries = response.total?.items ?? []
        for entry in totalEntries {
            let item = convert(entry, forceUnread: false)
            if seenIDs.insert(item.id).inserted {
                merged.append(item)
            }
        }

        let cursor = response.total?.cursor
        let nextID = cursor?.id?.value ?? 0
        let nextTime = cursor?.time?.value ?? 0
        let cursorAdvanced = nextID > 0 && (nextID != id || nextTime != time)
        let hasMore = !(cursor?.isEnd ?? true) && cursorAdvanced && !totalEntries.isEmpty
        return MessageCursorPage(
            items: merged,
            cursorID: nextID,
            cursorTime: nextTime,
            hasMore: hasMore
        )
    }

    static func systemMessages(cursor: Int64 = 0) async throws -> MessageCursorPage {
        var params: [String: String] = [
            "page_size": "\(systemMessagePageSize)",
            "build": "0",
            "mobi_app": "web",
            "data_type": "1",
        ]
        if let csrf = loginCSRFToken(), !csrf.isEmpty {
            params["csrf"] = csrf
        }
        if cursor > 0 {
            params["cursor"] = "\(cursor)"
        }

        let response: SystemNotifyResponseDTO
        do {
            response = try await HTTPClient.shared.get(
                "/x/sys-msg/query_user_notify",
                query: QueryEncoder.encode(params),
                base: messageBase,
                headers: messageHeaders
            )
        } catch APIError.emptyData {
            return MessageCursorPage(items: [], cursorID: 0, cursorTime: 0, hasMore: false)
        }

        let rawItems = response.systemNotifyList ?? []
        let items: [MessageNotificationItem] = rawItems.enumerated().map { index, entry in
            let entryID = entry.id?.value ?? entry.cursor?.value ?? 0
            let stableID = entryID > 0 ? "system-\(entryID)" : "system-\(cursor)-\(index)-\(entry.timeAt ?? "")"
            let parsedContent = parseSystemContent(entry.content ?? "")
            let title = nonEmpty(entry.title) ?? "系统通知"
            let summary = nonEmpty(entry.cardMsgBrief) ?? nonEmpty(entry.cardBrief) ?? "官方通知"
            let rawLink = nonEmpty(entry.cardURI) ?? parsedContent.extractedRawURL
            let targetBVID = extractBVID(fromRawStrings: [entry.cardURI, parsedContent.extractedRawURL, entry.content])
            let targetURI = normalizeWebURL(rawLink)

            return MessageNotificationItem(
                id: stableID,
                kind: .system,
                senderMid: nil,
                senderName: title,
                senderFaceURL: nil,
                actionSummary: summary,
                contentText: parsedContent.cleanText,
                sourceTitle: title,
                sourceImageURL: BiliURL.image(entry.cardCover, thumbnailWidth: 240),
                targetBVID: targetBVID,
                targetURI: targetURI,
                timestamp: parseSystemDate(entry.timeAt),
                isUnread: false
            )
        }

        let nextCursor = response.cursor?.value
            ?? rawItems.last?.cursor?.value
            ?? rawItems.last?.id?.value
            ?? 0
        let hasMore = rawItems.count >= systemMessagePageSize && nextCursor > 0 && nextCursor != cursor
        return MessageCursorPage(
            items: items,
            cursorID: nextCursor,
            cursorTime: 0,
            hasMore: hasMore
        )
    }

    private static func loginCSRFToken() -> String? {
        guard let cookie = KeychainStore.load(.loginCookie), !cookie.isEmpty else {
            return nil
        }
        for pair in cookie.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0].trimmingCharacters(in: .whitespaces) == "bili_jct" {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func extractBVID(from target: MsgFeedTargetDTO?) -> String? {
        guard let target else { return nil }
        if let bvid = extractBVID(fromRawStrings: [target.uri, target.nativeURI]) {
            return bvid
        }
        let isVideoBusiness = target.businessID?.value == 1 || target.type == "video"
        if isVideoBusiness {
            if let subjectID = target.subjectID?.value, subjectID > 0,
               let bvid = BiliLinkParser.avToBV(UInt64(subjectID)) {
                return bvid
            }
            if let itemID = target.itemID?.value, itemID > 0,
               let bvid = BiliLinkParser.avToBV(UInt64(itemID)) {
                return bvid
            }
        }
        return nil
    }

    private static func extractBVID(fromRawStrings candidates: [String?]) -> String? {
        for raw in candidates.compactMap({ nonEmpty($0) }) {
            switch BiliLinkParser.parse(raw) {
            case .video(let bvid), .videoPage(let bvid, _): return bvid
            default: break
            }
            if let bvid = firstRegexCapture(
                in: raw,
                pattern: #"^bilibili://(?:video|bvid)/(BV1[0-9A-Za-z]{9})(?:[/?#]|$)"#
            ) {
                return bvid
            }
            if let aidString = firstRegexCapture(
                in: raw,
                pattern: #"(?i)(?:bilibili://(?:video|avid)/|/video/av|av)(\d{4,12})(?:\D|$)"#
            ),
            let aid = UInt64(aidString),
            let bvid = BiliLinkParser.avToBV(aid) {
                return bvid
            }
        }
        return nil
    }

    private static func normalizeWebURL(_ raw: String?) -> URL? {
        guard var value = nonEmpty(raw) else { return nil }
        if value.hasPrefix("//") {
            value = "https:" + value
        } else if value.hasPrefix("http://") {
            value = "https://" + value.dropFirst(7)
        }
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else {
            return nil
        }
        return url
    }

    private static func parseSystemContent(_ raw: String) -> (cleanText: String, extractedRawURL: String?) {
        var text = raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#39;", with: "'")
        var extractedURL: String?

        if let regex = try? NSRegularExpression(pattern: #"#\{([^}]+)\}\{([^}]+)\}"#) {
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
            for match in matches where extractedURL == nil {
                guard match.numberOfRanges >= 3,
                      let urlRange = Range(match.range(at: 2), in: text)
                else { continue }
                let candidate = String(text[urlRange])
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if !candidate.isEmpty {
                    extractedURL = candidate
                }
            }
            for match in matches.reversed() {
                guard match.numberOfRanges >= 3,
                      let fullRange = Range(match.range, in: text),
                      let labelRange = Range(match.range(at: 1), in: text)
                else { continue }
                let label = String(text[labelRange])
                text.replaceSubrange(fullRange, with: label)
            }
        }

        if extractedURL == nil {
            extractedURL = firstRegexCapture(in: text, pattern: #"(https?://[^\s\)\]\}>\"']+)"#)
        }

        return (text.trimmingCharacters(in: .whitespacesAndNewlines), extractedURL)
    }

    private static func parseSystemDate(_ raw: String?) -> Date {
        guard let value = nonEmpty(raw) else { return Date() }
        if let seconds = Double(value), seconds > 0 {
            return Date(timeIntervalSince1970: seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let date = formatter.date(from: value) {
            return date
        }
        if let isoDate = ISO8601DateFormatter().date(from: value) {
            return isoDate
        }
        return Date()
    }

    private static func firstRegexCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }
}
