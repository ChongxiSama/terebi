import CryptoKit
import Foundation

actor WBISigner {
    static let shared = WBISigner()

    private static let mixinKeyEncTab: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
    ]

    private static let filtered: Set<Character> = ["!", "'", "(", ")", "*"]

    private static let shanghaiCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return calendar
    }()

    private var cachedKey: String?
    private var cachedDay: Date?
    private var inFlight: Task<String?, Never>?

    func invalidate() {
        cachedKey = nil
        cachedDay = nil
        inFlight?.cancel()
        inFlight = nil
    }

    func sign(_ params: [String: String]) async -> String {
        var signed = params

        guard let mixinKey = await mixinKey() else {
            return QueryEncoder.encode(signed)
        }

        signed["wts"] = String(Int(Date().timeIntervalSince1970))
        let query = signed
            .sorted { $0.key < $1.key }
            .map { key, value in
                let cleanedValue = String(value.filter { !Self.filtered.contains($0) })
                return "\(QueryEncoder.escape(key))=\(QueryEncoder.escape(cleanedValue))"
            }
            .joined(separator: "&")
        let wRid = Self.md5(query + mixinKey)
        return "\(query)&w_rid=\(wRid)"
    }

    private func mixinKey() async -> String? {
        let today = Self.shanghaiCalendar.startOfDay(for: Date())
        if let cachedKey, let cachedDay, cachedDay == today {
            return cachedKey
        }

        if let inFlight {
            return await inFlight.value
        }

        let task = Task<String?, Never> {
            await self.fetchMixinKey(for: today)
        }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }

    private func fetchMixinKey(for today: Date) async -> String? {
        do {
            let response: BiliResponse<NavData> = try await HTTPClient.shared.envelope(
                "/x/web-interface/nav",
                query: ""
            )
            guard !Task.isCancelled else { return cachedKey }
            guard let imgURL = response.data?.wbiImg?.imgURL,
                  let subURL = response.data?.wbiImg?.subURL,
                  let imgKey = Self.key(of: imgURL),
                  let subKey = Self.key(of: subURL)
            else { return cachedKey }

            let key = Self.mixinKey(from: imgKey + subKey)
            cachedKey = key
            cachedDay = today
            return key
        } catch {
            return cachedKey
        }
    }

    private static func key(of urlString: String) -> String? {
        guard let name = URL(string: urlString)?.deletingPathExtension().lastPathComponent,
              !name.isEmpty
        else { return nil }
        return name
    }

    private static func mixinKey(from origin: String) -> String {
        let characters = Array(origin)
        return String(mixinKeyEncTab.compactMap { index in
            index < characters.count ? characters[index] : nil
        })
    }

    private static func md5(_ string: String) -> String {
        Insecure.MD5.hash(data: Data(string.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

struct NavData: Decodable {
    let wbiImg: WbiImage?

    enum CodingKeys: String, CodingKey {
        case wbiImg = "wbi_img"
    }
}

struct WbiImage: Decodable {
    let imgURL: String?
    let subURL: String?

    enum CodingKeys: String, CodingKey {
        case imgURL = "img_url"
        case subURL = "sub_url"
    }
}
