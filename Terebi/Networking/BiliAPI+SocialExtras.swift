import Foundation

struct FollowGroup: Decodable, Identifiable, Hashable, Sendable {
    let tagid: Int64
    let name: String
    let count: Int
    let tip: String?

    var id: Int64 { tagid }
}

enum DanmakuFilterType: Int, Codable, Hashable, Sendable, CaseIterable {
    case keyword = 0
    case regex = 1
    case userHash = 2
}

struct DanmakuFilterRule: Decodable, Identifiable, Hashable, Sendable {
    let id: Int64
    let mid: Int64?
    let type: Int
    let filter: String
    let comment: String?
    let ctime: Int64?
    let mtime: Int64?

    var filterType: DanmakuFilterType? {
        DanmakuFilterType(rawValue: type)
    }
}

enum CommentReportReason: Int, Hashable, Sendable, CaseIterable {
    case other = 0
    case spam = 1
    case porn = 2
    case flood = 3
    case flame = 4
    case spoiler = 5
    case politics = 6
    case personalAttack = 7
    case irrelevant = 8
    case illegal = 9
    case vulgar = 10
    case illegalSite = 11
    case gamblingFraud = 12
    case misinformation = 13
    case incitement = 14
    case privacy = 15
    case floorGrab = 16
    case minorHarm = 17
}

enum DanmakuReportReason: Int, Hashable, Sendable, CaseIterable {
    case illegal = 1
    case porn = 2
    case gamblingFraud = 3
    case personalAttack = 4
    case privacy = 5
    case spam = 6
    case flame = 7
    case spoiler = 8
    case flood = 9
    case irrelevant = 10
    case other = 11
    case minorHarm = 12
}

extension BiliAPI {
    private static func requireValidInput(_ condition: Bool, message: String) throws {
        guard condition else {
            throw APIError.server(code: -400, message: message)
        }
    }

    static func followGroups() async throws -> [FollowGroup] {
        try await HTTPClient.shared.get("/x/relation/tags", query: "")
    }

    static func followUserGroupIDs(fid: Int64) async throws -> [Int64] {
        try requireValidInput(fid > 0, message: "用户ID无效")

        let envelope: BiliResponse<FollowUserGroupMap> = try await HTTPClient.shared.envelope(
            "/x/relation/tag/user",
            query: QueryEncoder.encode(["fid": "\(fid)"])
        )
        guard envelope.code == 0 else {
            throw APIError.server(code: envelope.code, message: envelope.message ?? "")
        }
        guard let ids = envelope.data?.tagIDs else {
            return []
        }
        return ids
    }

    static func followGroupUsers(
        tagID: Int64,
        page: Int = 1,
        pageSize: Int = 20
    ) async throws -> [FollowingUser] {
        try await HTTPClient.shared.get(
            "/x/relation/tag",
            query: QueryEncoder.encode([
                "tagid": "\(tagID)",
                "pn": "\(max(1, page))",
                "ps": "\(min(max(1, pageSize), 50))",
            ])
        )
    }

    static func createFollowGroup(name: String) async throws -> Int64 {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try requireValidInput(!trimmed.isEmpty, message: "分组名称不能为空")
        try requireValidInput(trimmed.count <= 16, message: "分组名称不能超过16个字符")

        struct CreatedGroupDTO: Decodable {
            let tagid: Int64
        }

        let data: CreatedGroupDTO = try await HTTPClient.shared.post(
            "/x/relation/tag/create",
            form: ["tag": trimmed]
        )
        return data.tagid
    }

    static func renameFollowGroup(tagID: Int64, name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try requireValidInput(tagID > 0, message: "分组ID无效")
        try requireValidInput(!trimmed.isEmpty, message: "分组名称不能为空")
        try requireValidInput(trimmed.count <= 16, message: "分组名称不能超过16个字符")

        try await HTTPClient.shared.postVoid(
            "/x/relation/tag/update",
            form: [
                "tagid": "\(tagID)",
                "name": trimmed,
            ]
        )
    }

    static func deleteFollowGroup(tagID: Int64) async throws {
        try requireValidInput(tagID > 0, message: "分组ID无效")

        try await HTTPClient.shared.postVoid(
            "/x/relation/tag/del",
            form: ["tagid": "\(tagID)"]
        )
    }

    static func assignFollowGroups(fids: [Int64], tagIDs: [Int64]) async throws {
        let validFids = fids.filter { $0 > 0 }
        try requireValidInput(!validFids.isEmpty, message: "用户ID列表不能为空")

        let tagValue = tagIDs.isEmpty
            ? "0"
            : tagIDs.map(String.init).joined(separator: ",")

        try await HTTPClient.shared.postVoid(
            "/x/relation/tags/addUsers",
            form: [
                "fids": validFids.map(String.init).joined(separator: ","),
                "tagids": tagValue,
            ]
        )
    }

    static func danmakuFilters() async throws -> [DanmakuFilterRule] {
        struct DanmakuFilterListDTO: Decodable {
            let rule: [DanmakuFilterRule]?
        }

        let data: DanmakuFilterListDTO = try await HTTPClient.shared.get(
            "/x/dm/filter/user",
            query: ""
        )
        return data.rule ?? []
    }

    static func addDanmakuFilter(
        type: DanmakuFilterType,
        filter: String
    ) async throws -> DanmakuFilterRule {
        let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        try requireValidInput(!trimmed.isEmpty, message: "屏蔽规则不能为空")

        return try await HTTPClient.shared.post(
            "/x/dm/filter/user/add",
            form: [
                "type": "\(type.rawValue)",
                "filter": trimmed,
            ]
        )
    }

    static func deleteDanmakuFilter(id: Int64) async throws {
        try await deleteDanmakuFilters(ids: [id])
    }

    static func deleteDanmakuFilters(ids: [Int64]) async throws {
        let validIDs = ids.filter { $0 > 0 }
        try requireValidInput(!validIDs.isEmpty, message: "屏蔽规则ID无效")

        try await HTTPClient.shared.postVoid(
            "/x/dm/filter/user/del",
            form: ["ids": validIDs.map(String.init).joined(separator: ",")]
        )
    }

    static func reportComment(
        oid: Int64,
        rpid: Int64,
        reason: CommentReportReason,
        type: Int = 1,
        content: String = ""
    ) async throws {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        try requireValidInput(oid > 0, message: "目标ID无效")
        try requireValidInput(rpid > 0, message: "评论ID无效")
        try requireValidInput(type > 0, message: "评论区类型无效")
        try requireValidInput(
            reason != .other || !trimmed.isEmpty,
            message: "选择其他原因时请填写说明"
        )

        var form: [String: String] = [
            "oid": "\(oid)",
            "rpid": "\(rpid)",
            "type": "\(type)",
            "reason": "\(reason.rawValue)",
        ]
        if !trimmed.isEmpty {
            form["content"] = trimmed
        }

        try await HTTPClient.shared.postVoid("/x/v2/reply/report", form: form)
    }

    static func reportDanmaku(
        cid: Int64,
        dmid: Int64,
        reason: DanmakuReportReason,
        content: String = ""
    ) async throws {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        try requireValidInput(cid > 0, message: "视频CID无效")
        try requireValidInput(dmid > 0, message: "弹幕ID无效")

        var form: [String: String] = [
            "cid": "\(cid)",
            "dmid": "\(dmid)",
            "reason": "\(reason.rawValue)",
        ]
        if !trimmed.isEmpty {
            form["content"] = trimmed
        }

        try await HTTPClient.shared.postVoid("/x/dm/report/add", form: form)
    }

    static func reportVideo(
        aid: Int64,
        tid: Int,
        description: String,
        attach: String = ""
    ) async throws {
        let trimmedDesc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAttach = attach.trimmingCharacters(in: .whitespacesAndNewlines)
        try requireValidInput(aid > 0, message: "稿件AID无效")
        try requireValidInput(tid > 0, message: "举报类型ID无效")
        try requireValidInput(!trimmedDesc.isEmpty, message: "举报说明不能为空")

        var form: [String: String] = [
            "aid": "\(aid)",
            "tid": "\(tid)",
            "desc": trimmedDesc,
        ]
        if !trimmedAttach.isEmpty {
            form["attach"] = trimmedAttach
        }

        try await HTTPClient.shared.postVoid("/x/web-interface/appeal/v2/submit", form: form)
    }
}

private struct FollowUserGroupMap: Decodable {
    let tagIDs: [Int64]

    init(from decoder: Decoder) throws {
        if let keyed = try? decoder.singleValueContainer().decode([String: String].self) {
            tagIDs = keyed.keys.compactMap(Int64.init).filter { $0 != 0 }.sorted()
            return
        }
        if let array = try? decoder.singleValueContainer().decode([Int64].self) {
            tagIDs = array.filter { $0 != 0 }.sorted()
            return
        }
        if let container = try? decoder.singleValueContainer(), container.decodeNil() {
            tagIDs = []
            return
        }
        let empty = try decoder.singleValueContainer().decode([String].self)
        guard empty.isEmpty else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Unexpected /x/relation/tag/user payload")
            )
        }
        tagIDs = []
    }
}
