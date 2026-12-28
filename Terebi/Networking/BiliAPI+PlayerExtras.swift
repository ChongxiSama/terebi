import Foundation

struct SubtitleTrack: Identifiable, Sendable, Equatable {
    let id: String
    let language: String
    let title: String
    let url: URL
}

struct SubtitleCue: Sendable {
    let from: Double
    let to: Double
    let content: String
}

struct VideoChapter: Identifiable, Sendable, Equatable {
    let id: String
    let from: Double
    let to: Double
    let content: String
    let imgURL: URL?
}

struct VideoShotData: Sendable {
    let imageURLs: [URL]
    let xLen: Int
    let yLen: Int
    let xSize: Int
    let ySize: Int
    let timestamps: [Double]

    func frame(at seconds: Double) -> (url: URL, normalizedRect: CGRect)? {
        guard !imageURLs.isEmpty, xLen > 0, yLen > 0, !timestamps.isEmpty else { return nil }
        var low = 0
        var high = timestamps.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if timestamps[mid] <= seconds {
                low = mid
            } else {
                high = mid - 1
            }
        }
        let perSheet = xLen * yLen
        let sheetIndex = low / perSheet
        guard sheetIndex >= 0, sheetIndex < imageURLs.count else { return nil }
        let indexInSheet = low % perSheet
        let col = indexInSheet % xLen
        let row = indexInSheet / xLen
        let rect = CGRect(
            x: CGFloat(col) / CGFloat(xLen),
            y: CGFloat(row) / CGFloat(yLen),
            width: 1.0 / CGFloat(xLen),
            height: 1.0 / CGFloat(yLen)
        )
        return (imageURLs[sheetIndex], rect)
    }
}

struct VideoTag: Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
}

struct VideoAISummary: Sendable, Equatable {
    struct Point: Identifiable, Sendable, Equatable {
        let id: String
        let timestamp: Double
        let content: String
    }

    struct Section: Identifiable, Sendable, Equatable {
        let id: String
        let title: String
        let timestamp: Double
        let points: [Point]
    }

    let summary: String
    let sections: [Section]
}

struct PlayerExtras: Sendable {
    let subtitles: [SubtitleTrack]
    let chapters: [VideoChapter]
    let lastPlayTimeSeconds: Double?
    let lastPlayCid: Int64?

    static let empty = PlayerExtras(
        subtitles: [],
        chapters: [],
        lastPlayTimeSeconds: nil,
        lastPlayCid: nil
    )
}

private struct PlayerV2Response: Decodable {
    let subtitle: SubtitleContainer?
    let viewPoints: [ViewPointItem]?
    let lastPlayTime: Int64?
    let lastPlayCid: Int64?

    enum CodingKeys: String, CodingKey {
        case subtitle
        case viewPoints = "view_points"
        case lastPlayTime = "last_play_time"
        case lastPlayCid = "last_play_cid"
    }

    struct SubtitleContainer: Decodable {
        let subtitles: [SubtitleItem]?
    }

    struct SubtitleItem: Decodable {
        let id: Int64?
        let lan: String?
        let lanDoc: String?
        let subtitleURL: String?

        enum CodingKeys: String, CodingKey {
            case id
            case lan
            case lanDoc = "lan_doc"
            case subtitleURL = "subtitle_url"
        }
    }

    struct ViewPointItem: Decodable {
        let type: Int?
        let from: Double?
        let to: Double?
        let content: String?
        let imgUrl: String?
    }
}

private struct SubtitleBodyResponse: Decodable {
    let body: [CueDTO]?

    struct CueDTO: Decodable {
        let from: Double?
        let to: Double?
        let content: String?
    }
}

extension BiliAPI {
    static func playerExtras(bvid: String, cid: Int64) async -> PlayerExtras {
        let query = await WBISigner.shared.sign([
            "bvid": bvid,
            "cid": "\(cid)",
        ])
        guard let resp: PlayerV2Response = try? await HTTPClient.shared.get("/x/player/wbi/v2", query: query) else {
            return .empty
        }
        let subtitles: [SubtitleTrack] = (resp.subtitle?.subtitles ?? []).compactMap { item in
            guard var raw = item.subtitleURL, !raw.isEmpty else { return nil }
            if raw.hasPrefix("//") {
                raw = "https:" + raw
            }
            guard let url = URL(string: raw) else { return nil }
            let lan = item.lan ?? UUID().uuidString
            let title = item.lanDoc ?? lan
            return SubtitleTrack(id: "\(item.id ?? 0)-\(lan)", language: lan, title: title, url: url)
        }
        let chapters: [VideoChapter] = (resp.viewPoints ?? []).compactMap { item in
            guard let from = item.from,
                  let to = item.to,
                  to > from,
                  let content = item.content?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !content.isEmpty
            else { return nil }
            return VideoChapter(
                id: "\(from)-\(to)-\(content)",
                from: from,
                to: to,
                content: content,
                imgURL: BiliURL.image(item.imgUrl, thumbnailWidth: 320)
            )
        }
        .sorted { $0.from < $1.from }
        let lastPlayTimeSeconds = resp.lastPlayTime.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil }
        return PlayerExtras(
            subtitles: subtitles,
            chapters: chapters,
            lastPlayTimeSeconds: lastPlayTimeSeconds,
            lastPlayCid: resp.lastPlayCid
        )
    }

    static func onlineCount(bvid: String, cid: Int64) async -> String? {
        struct OnlineDTO: Decodable {
            let total: String?
        }
        let query = QueryEncoder.encode([
            "bvid": bvid,
            "cid": "\(cid)",
        ])
        guard let dto: OnlineDTO = try? await HTTPClient.shared.get("/x/player/online/total", query: query),
              let total = dto.total?.trimmingCharacters(in: .whitespacesAndNewlines),
              !total.isEmpty
        else { return nil }
        return total
    }

    static func videoShot(bvid: String, cid: Int64) async -> VideoShotData? {
        struct VideoShotDTO: Decodable {
            let image: [String]?
            let imgXLen: Int?
            let imgYLen: Int?
            let imgXSize: Int?
            let imgYSize: Int?
            let index: [Double]?

            enum CodingKeys: String, CodingKey {
                case image, index
                case imgXLen = "img_x_len"
                case imgYLen = "img_y_len"
                case imgXSize = "img_x_size"
                case imgYSize = "img_y_size"
            }
        }
        let query = QueryEncoder.encode([
            "bvid": bvid,
            "cid": "\(cid)",
            "index": "1",
        ])
        guard let dto: VideoShotDTO = try? await HTTPClient.shared.get("/x/player/videoshot", query: query) else {
            return nil
        }
        let urls: [URL] = (dto.image ?? []).compactMap { raw in
            var s = raw
            if s.hasPrefix("//") { s = "https:" + s }
            else if s.hasPrefix("http://") { s = "https://" + s.dropFirst(7) }
            return URL(string: s)
        }
        let timestamps = dto.index ?? []
        let xLen = dto.imgXLen ?? 10
        let yLen = dto.imgYLen ?? 10
        guard !urls.isEmpty, !timestamps.isEmpty, xLen > 0, yLen > 0 else { return nil }
        return VideoShotData(
            imageURLs: urls,
            xLen: xLen,
            yLen: yLen,
            xSize: dto.imgXSize ?? 160,
            ySize: dto.imgYSize ?? 90,
            timestamps: timestamps
        )
    }

    static func videoTags(bvid: String) async -> [VideoTag] {
        struct TagDTO: Decodable {
            let tagId: Int64?
            let tagName: String?

            enum CodingKeys: String, CodingKey {
                case tagId = "tag_id"
                case tagName = "tag_name"
            }
        }
        let query = QueryEncoder.encode(["bvid": bvid])
        guard let list: [TagDTO] = try? await HTTPClient.shared.get("/x/web-interface/view/detail/tag", query: query) else {
            return []
        }
        var seen = Set<String>()
        return list.compactMap { item in
            guard let name = item.tagName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty,
                  seen.insert(name).inserted
            else { return nil }
            return VideoTag(id: item.tagId ?? Int64(name.hashValue), name: name)
        }
    }

    static func aiSummary(bvid: String, cid: Int64, upMid: Int64) async -> VideoAISummary? {
        struct ConclusionDTO: Decodable {
            let code: Int?
            let modelResult: ModelResultDTO?

            enum CodingKeys: String, CodingKey {
                case code
                case modelResult = "model_result"
            }

            struct ModelResultDTO: Decodable {
                let summary: String?
                let outline: [OutlineDTO]?
            }

            struct OutlineDTO: Decodable {
                let title: String?
                let timestamp: Double?
                let partOutline: [PartDTO]?

                enum CodingKeys: String, CodingKey {
                    case title, timestamp
                    case partOutline = "part_outline"
                }
            }

            struct PartDTO: Decodable {
                let timestamp: Double?
                let content: String?
            }
        }

        let query = await WBISigner.shared.sign([
            "bvid": bvid,
            "cid": "\(cid)",
            "up_mid": "\(upMid)",
        ])
        guard let dto: ConclusionDTO = try? await HTTPClient.shared.get(
            "/x/web-interface/wbi/view/conclusion/get",
            query: query
        ),
        dto.code == 0,
        let result = dto.modelResult
        else { return nil }

        let summary = (result.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sections: [VideoAISummary.Section] = (result.outline ?? []).enumerated().compactMap { idx, item in
            let title = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let points: [VideoAISummary.Point] = (item.partOutline ?? []).enumerated().compactMap { pIdx, p in
                let text = (p.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                return VideoAISummary.Point(
                    id: "\(idx)-\(pIdx)",
                    timestamp: p.timestamp ?? 0,
                    content: text
                )
            }
            guard !title.isEmpty || !points.isEmpty else { return nil }
            return VideoAISummary.Section(
                id: "\(idx)-\(title)",
                title: title,
                timestamp: item.timestamp ?? points.first?.timestamp ?? 0,
                points: points
            )
        }
        guard !summary.isEmpty || !sections.isEmpty else { return nil }
        return VideoAISummary(summary: summary, sections: sections)
    }

    static func clearAccountHistory() async throws {
        try await HTTPClient.shared.postVoid("/x/v2/history/clear", form: [:])
    }

    static func searchAccountHistory(keyword: String, page: Int = 1) async throws -> (items: [AccountHistoryItem], hasMore: Bool) {
        struct SearchHistoryDTO: Decodable {
            let list: [AccountHistoryResponseDTO.ItemDTO]?
            let hasMore: Bool?

            enum CodingKeys: String, CodingKey {
                case list
                case hasMore = "has_more"
            }
        }
        let query = QueryEncoder.encode([
            "pn": "\(page)",
            "keyword": keyword,
            "business": "all",
        ])
        let dto: SearchHistoryDTO = try await HTTPClient.shared.get("/x/web-interface/history/search", query: query)
        let items: [AccountHistoryItem] = (dto.list ?? []).compactMap { item in
            guard let bvid = item.history?.bvid, !bvid.isEmpty else { return nil }
            let card = VideoCard(
                bvid: bvid,
                title: item.title ?? bvid,
                coverURL: BiliURL.image(item.cover, thumbnailWidth: 640),
                duration: item.duration ?? 0,
                ownerName: item.authorName ?? "",
                ownerFaceURL: BiliURL.image(item.authorFace, thumbnailWidth: 96),
                views: 0,
                danmakus: 0
            )
            let deleteKid: String? = item.kid.map { kid in
                let business = item.history?.business ?? "archive"
                return "\(business)_\(kid)"
            }
            return AccountHistoryItem(
                id: item.kid.map(String.init) ?? bvid,
                deleteKid: deleteKid,
                card: card,
                progress: Double(item.progress ?? 0),
                viewAt: item.viewAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? Date()
            )
        }
        return (items, dto.hasMore ?? false)
    }

    static func subtitleCues(from url: URL) async -> [SubtitleCue] {
        var request = URLRequest(url: url)
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let decoded = try? JSONDecoder().decode(SubtitleBodyResponse.self, from: data)
        else {
            return []
        }
        return (decoded.body ?? []).compactMap { dto in
            guard let from = dto.from, let to = dto.to,
                  let text = dto.content?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty
            else { return nil }
            return SubtitleCue(from: from, to: to, content: text)
        }
        .sorted { $0.from < $1.from }
    }

    static func accountHistory(max: Int64 = 0, viewAt: Int64 = 0, ps: Int = 20) async throws -> AccountHistoryPage {
        let query = QueryEncoder.encode([
            "max": "\(max)",
            "view_at": "\(viewAt)",
            "ps": "\(ps)",
            "type": "archive",
        ])
        let dto: AccountHistoryResponseDTO = try await HTTPClient.shared.get("/x/web-interface/history/cursor", query: query)
        let items: [AccountHistoryItem] = (dto.list ?? []).compactMap { item in
            guard let bvid = item.history?.bvid, !bvid.isEmpty else { return nil }
            let card = VideoCard(
                bvid: bvid,
                title: item.title ?? bvid,
                coverURL: BiliURL.image(item.cover, thumbnailWidth: 640),
                duration: item.duration ?? 0,
                ownerName: item.authorName ?? "",
                ownerFaceURL: BiliURL.image(item.authorFace, thumbnailWidth: 96),
                views: 0,
                danmakus: 0
            )
            let deleteKid: String? = item.kid.map { kid in
                let business = item.history?.business ?? "archive"
                return "\(business)_\(kid)"
            }
            return AccountHistoryItem(
                id: item.kid.map(String.init) ?? bvid,
                deleteKid: deleteKid,
                card: card,
                progress: Double(item.progress ?? 0),
                viewAt: item.viewAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? Date()
            )
        }
        return AccountHistoryPage(
            items: items,
            max: dto.cursor?.max ?? 0,
            viewAt: dto.cursor?.viewAt ?? 0,
            hasMore: (dto.cursor?.max ?? 0) > 0 && !items.isEmpty
        )
    }

    static func reportHistory(aid: Int64, cid: Int64, progress: Int) async {
        try? await HTTPClient.shared.postVoid(
            "/x/v2/history/report",
            form: [
                "aid": "\(aid)",
                "cid": "\(cid)",
                "progress": "\(max(0, progress))",
                "platform": "ios",
            ]
        )
    }

    static func deleteAccountHistory(kid: String) async throws {
        try await HTTPClient.shared.postVoid("/x/v2/history/delete", form: ["kid": kid])
    }

    static func highEnergyCurve(cid: Int64) async -> [Double] {
        guard cid > 0, let url = URL(string: "https://bvc.bilivideo.com/pbp/data?cid=\(cid)") else {
            return []
        }

        struct HighEnergyDTO: Decodable {
            let events: EventsDTO?

            struct EventsDTO: Decodable {
                let values: [Double]?

                enum CodingKeys: String, CodingKey {
                    case values = "default"
                }
            }
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(HighEnergyDTO.self, from: data),
              let raw = decoded.events?.values,
              raw.count >= 2
        else {
            return []
        }

        let sanitized = raw.map { $0.isFinite ? max(0, $0) : 0 }
        let targetCount = min(100, sanitized.count)
        var resampled = [Double](repeating: 0, count: targetCount)

        if sanitized.count == targetCount {
            resampled = sanitized
        } else {
            let step = Double(sanitized.count) / Double(targetCount)
            for i in 0..<targetCount {
                let start = Int(floor(Double(i) * step))
                let end = max(start + 1, min(sanitized.count, Int(ceil(Double(i + 1) * step))))
                var sum = 0.0
                for j in start..<end {
                    sum += sanitized[j]
                }
                resampled[i] = sum / Double(end - start)
            }
        }

        if resampled.count >= 3 {
            var smoothed = resampled
            for i in 1..<(resampled.count - 1) {
                smoothed[i] = resampled[i - 1] * 0.2 + resampled[i] * 0.6 + resampled[i + 1] * 0.2
            }
            resampled = smoothed
        }

        guard let minVal = resampled.min(), let maxVal = resampled.max(), maxVal > 0 else {
            return []
        }

        let span = maxVal - minVal
        if span <= 1e-6 {
            return resampled.map { _ in 0.2 }
        }
        return resampled.map { min(1, max(0, ($0 - minVal) / span)) }
    }

    static func likeDanmaku(cid: Int64, dmid: Int64, liked: Bool) async throws {
        guard cid > 0, dmid > 0 else { return }
        try await HTTPClient.shared.postVoid(
            "/x/v2/dm/thumbup/add",
            form: [
                "oid": "\(cid)",
                "dmid": "\(dmid)",
                "op": liked ? "1" : "2",
                "platform": "web",
            ]
        )
    }
}

struct AccountHistoryItem: Identifiable, Sendable {
    let id: String
    let deleteKid: String?
    let card: VideoCard
    let progress: Double
    let viewAt: Date
}

struct AccountHistoryPage: Sendable {
    let items: [AccountHistoryItem]
    let max: Int64
    let viewAt: Int64
    let hasMore: Bool
}

private struct AccountHistoryResponseDTO: Decodable {
    let cursor: CursorDTO?
    let list: [ItemDTO]?

    struct CursorDTO: Decodable {
        let max: Int64?
        let viewAt: Int64?

        enum CodingKeys: String, CodingKey {
            case max
            case viewAt = "view_at"
        }
    }

    struct ItemDTO: Decodable {
        let title: String?
        let cover: String?
        let duration: Int?
        let progress: Int?
        let viewAt: Int64?
        let authorName: String?
        let authorFace: String?
        let kid: Int64?
        let history: HistoryRefDTO?

        enum CodingKeys: String, CodingKey {
            case title, cover, duration, progress, kid, history
            case viewAt = "view_at"
            case authorName = "author_name"
            case authorFace = "author_face"
        }
    }

    struct HistoryRefDTO: Decodable {
        let bvid: String?
        let business: String?
    }
}
