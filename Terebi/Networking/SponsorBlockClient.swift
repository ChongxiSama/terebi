import Foundation

struct SponsorSegment: Identifiable, Sendable {
    let id: String
    let start: Double
    let end: Double
    let category: String

    var displayTitle: String {
        switch category {
        case "sponsor": return "赞助广告"
        case "intro": return "片头"
        case "outro": return "片尾"
        case "selfpromo": return "自我推广"
        case "interaction": return "三连提醒"
        default: return "空降片段"
        }
    }
}

enum SponsorBlockClient {
    private struct SegmentDTO: Decodable {
        let UUID: String?
        let segment: [Double]?
        let category: String?
    }

    static func segments(bvid: String) async -> [SponsorSegment] {
        guard var components = URLComponents(string: "https://bsbsb.top/api/skipSegments") else {
            return []
        }
        components.queryItems = [
            URLQueryItem(name: "videoID", value: bvid),
        ]
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        guard !Task.isCancelled, PlayerSettings.allowsSponsorBlockLookup(),
              let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let list = try? JSONDecoder().decode([SegmentDTO].self, from: data)
        else {
            return []
        }

        return list.compactMap { item in
            guard let bounds = item.segment, bounds.count >= 2,
                  bounds[1] > bounds[0] + 1.0
            else { return nil }
            return SponsorSegment(
                id: item.UUID ?? "\(bounds[0])-\(bounds[1])",
                start: bounds[0],
                end: bounds[1],
                category: item.category ?? "sponsor"
            )
        }
        .sorted { $0.start < $1.start }
    }
}
