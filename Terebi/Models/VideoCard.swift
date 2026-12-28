import Foundation

struct VideoCard: Identifiable, Hashable, Sendable {
    let bvid: String
    let title: String
    let coverURL: URL?
    let duration: Int
    let ownerName: String
    let ownerFaceURL: URL?
    let views: Int
    let danmakus: Int
    var aid: Int64? = nil
    var ownerMid: Int64? = nil
    var dislikeTrackID: String? = nil
    var dislikeGoto: String? = nil

    var id: String { bvid }
}

struct OwnerDTO: Decodable, Sendable {
    let mid: Int64?
    let name: String?
    let face: String?
}

struct StatDTO: Decodable, Sendable {
    let view: FlexibleInt?
    let danmaku: FlexibleInt?
    let like: FlexibleInt?
    let reply: FlexibleInt?
    let favorite: FlexibleInt?
    let coin: FlexibleInt?
    let share: FlexibleInt?
}

struct FlexibleInt: Decodable, Hashable, Sendable {
    let value: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = Int(exactly: double.rounded(.towardZero)) ?? 0
        } else if let string = try? container.decode(String.self) {
            value = Int(string) ?? 0
        } else {
            value = 0
        }
    }
}

struct VideoItemDTO: Decodable, Sendable {
    let aid: FlexibleInt?
    let bvid: String?
    let cid: FlexibleInt?
    let goto: String?
    let pic: String?
    let title: String?
    let duration: FlexibleInt?
    let owner: OwnerDTO?
    let stat: StatDTO?

    var card: VideoCard? {
        guard let bvid, !bvid.isEmpty, let title, !title.isEmpty else { return nil }
        return VideoCard(
            bvid: bvid,
            title: title,
            coverURL: BiliURL.image(pic),
            duration: duration?.value ?? 0,
            ownerName: owner?.name ?? "",
            ownerFaceURL: BiliURL.image(owner?.face, thumbnailWidth: 96),
            views: stat?.view?.value ?? 0,
            danmakus: stat?.danmaku?.value ?? 0,
            aid: aid.map { Int64($0.value) },
            ownerMid: owner?.mid,
            dislikeGoto: goto
        )
    }
}

enum BiliURL {
    static func image(_ string: String?, thumbnailWidth: Int? = nil) -> URL? {
        guard var raw = string, !raw.isEmpty else { return nil }
        if raw.hasPrefix("//") {
            raw = "https:" + raw
        } else if raw.hasPrefix("http://") {
            raw = "https://" + raw.dropFirst(7)
        }
        let components = URLComponents(string: raw)
        let hasQuery = components?.query != nil || raw.contains("?")
        let pathContainsAt = (components?.path ?? raw).contains("@")
        if !hasQuery && !pathContainsAt {
            let width = thumbnailWidth ?? 960
            raw += "@\(width)w.webp"
        }
        return URL(string: raw)
    }
}

enum MediaDurationParser {
    static func seconds(from text: String?, allowsPlainSeconds: Bool = false) -> Int {
        guard let text else { return 0 }
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) || (allowsPlainSeconds && parts.count == 1) else { return 0 }
        var result = 0
        for (index, part) in parts.enumerated() {
            guard let value = Int(part), value >= 0, index == 0 || value < 60 else { return 0 }
            let (scaled, multiplyOverflow) = result.multipliedReportingOverflow(by: 60)
            let (next, addOverflow) = scaled.addingReportingOverflow(value)
            guard !multiplyOverflow, !addOverflow else { return 0 }
            result = next
        }
        return result
    }
}
