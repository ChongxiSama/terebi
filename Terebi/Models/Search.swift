import Foundation

struct SearchResultDTO: Decodable, Sendable {
    let page: Int?
    let numPages: Int?
    let numResults: Int?
    let result: [SearchVideoDTO]?

    enum CodingKeys: String, CodingKey {
        case page
        case numPages
        case numResults
        case result
    }
}

struct SearchVideoDTO: Decodable, Sendable {
    let type: String?
    let bvid: String?
    let title: String?
    let pic: String?
    let duration: String?
    let author: String?
    let play: FlexibleInt?
    let danmaku: FlexibleInt?

    var card: VideoCard? {
        guard let bvid, !bvid.isEmpty else { return nil }
        let displayTitle = Self.clean(title ?? "")
        guard !displayTitle.isEmpty else { return nil }
        return VideoCard(
            bvid: bvid,
            title: displayTitle,
            coverURL: BiliURL.image(pic),
            duration: Self.seconds(from: duration),
            ownerName: author ?? "",
            ownerFaceURL: nil,
            views: play?.value ?? 0,
            danmakus: danmaku?.value ?? 0
        )
    }

    private static func clean(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func seconds(from text: String?) -> Int {
        MediaDurationParser.seconds(from: text)
    }
}

struct SearchPage: Sendable {
    let items: [VideoCard]
    let page: Int
    let hasMore: Bool
}

enum BiliLinkTarget: Hashable, Sendable {
    case video(bvid: String)
    case videoPage(bvid: String, page: Int)
    case bangumiEpisode(episodeId: Int64)
    case bangumi(seasonId: Int64)
    case live(roomId: Int64)
    case user(mid: Int64)
}

enum BiliLinkParser {
    private static let xorCode: UInt64 = 23442827791579
    private static let maxAid: UInt64 = 1 << 51
    private static let base: UInt64 = 58
    private static let alphabet = Array("FcwAPNKTMug3GV5Lj7EJnHpWsx4tb8haYeviqBz6rkCy12mUSDQX9RdoZf")

    static func avToBV(_ aid: UInt64) -> String? {
        guard aid > 0, aid < maxAid else { return nil }
        var bytes: [Character] = ["B", "V", "1", "0", "0", "0", "0", "0", "0", "0", "0", "0"]
        var tmp = (maxAid | aid) ^ xorCode
        var idx = bytes.count - 1
        while tmp > 0, idx >= 3 {
            bytes[idx] = alphabet[Int(tmp % base)]
            tmp /= base
            idx -= 1
        }
        bytes.swapAt(3, 9)
        bytes.swapAt(4, 7)
        return String(bytes)
    }

    static func parse(_ raw: String) -> BiliLinkTarget? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = candidateURL(text) { return parseURL(url) }
        if let bvid = videoID(text) { return .video(bvid: bvid) }
        if let value = positiveID(text, prefix: "ss") { return .bangumi(seasonId: value) }
        if let value = positiveID(text, prefix: "ep") { return .bangumiEpisode(episodeId: value) }
        if let value = positiveID(text, prefix: "live") { return .live(roomId: value) }
        if let value = positiveID(text, prefix: "uid:") ?? positiveID(text, prefix: "uid") {
            return .user(mid: value)
        }
        return nil
    }

    static func candidateURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = firstMatch(in: trimmed, pattern: #"(?i)https?://[^\s<>\"“”]+"#) {
            return URL(string: match.trimmingCharacters(in: CharacterSet(charactersIn: "，。！；、）)]}」』")))
        }
        let host = trimmed.split(separator: "/", maxSplits: 1).first.map(String.init)?.lowercased()
        if let host, allowedHosts.contains(host) { return URL(string: "https://" + trimmed) }
        return nil
    }

    static func isAllowedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host?.lowercased(), allowedHosts.contains(host),
              url.user == nil, url.password == nil,
              url.port == nil || url.port == (scheme == "https" ? 443 : 80)
        else { return false }
        return true
    }

    static func isShortURL(_ url: URL) -> Bool {
        isAllowedURL(url) && ["b23.tv", "www.b23.tv"].contains(url.host?.lowercased() ?? "")
    }

    private static let allowedHosts: Set<String> = [
        "bilibili.com", "www.bilibili.com", "m.bilibili.com",
        "live.bilibili.com", "space.bilibili.com", "b23.tv", "www.b23.tv"
    ]

    private static func parseURL(_ url: URL) -> BiliLinkTarget? {
        guard isAllowedURL(url), let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        if host == "live.bilibili.com", let first = parts.first, let value = positiveNumber(first) {
            return .live(roomId: value)
        }
        if host == "space.bilibili.com", let first = parts.first, let value = positiveNumber(first) {
            return .user(mid: value)
        }
        guard ["bilibili.com", "www.bilibili.com", "m.bilibili.com"].contains(host) else { return nil }
        if parts.count == 2, parts[0] == "video", let bvid = videoID(parts[1]) {
            let pages = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "p" } ?? []
            if pages.isEmpty { return .video(bvid: bvid) }
            guard pages.count == 1, let value = pages[0].value,
                  let page64 = positiveNumber(value), let page = Int(exactly: page64)
            else { return nil }
            return .videoPage(bvid: bvid, page: page)
        }
        if parts.count == 3, parts[0] == "bangumi", parts[1] == "play" {
            if let value = positiveID(parts[2], prefix: "ss") { return .bangumi(seasonId: value) }
            if let value = positiveID(parts[2], prefix: "ep") { return .bangumiEpisode(episodeId: value) }
        }
        return nil
    }

    private static func videoID(_ text: String) -> String? {
        if firstMatch(in: text, pattern: #"^BV1[0-9A-Za-z]{9}$"#) == text { return text }
        if let value = positiveID(text, prefix: "av") { return avToBV(UInt64(value)) }
        return nil
    }

    private static func positiveID(_ text: String, prefix: String) -> Int64? {
        guard text.lowercased().hasPrefix(prefix) else { return nil }
        return positiveNumber(String(text.dropFirst(prefix.count)))
    }

    private static func positiveNumber(_ text: String) -> Int64? {
        guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              let value = Int64(text), value > 0 else { return nil }
        return value
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              let range = Range(match.range, in: text)
        else { return nil }
        return String(text[range])
    }
}

enum BiliLinkResolver {
    enum ResolutionError: LocalizedError {
        case unsupportedDestination
        case tooManyRedirects
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .unsupportedDestination: return "短链接跳转到了不支持的地址"
            case .tooManyRedirects: return "短链接跳转次数过多"
            case .invalidResponse: return "无法解析这个短链接"
            }
        }
    }

    static func resolve(_ raw: String) async throws -> BiliLinkTarget? {
        try Task.checkCancellation()
        if let target = BiliLinkParser.parse(raw) { return target }
        guard var current = BiliLinkParser.candidateURL(raw), BiliLinkParser.isShortURL(current) else { return nil }
        if current.scheme?.lowercased() == "http",
           var components = URLComponents(url: current, resolvingAgainstBaseURL: false) {
            components.scheme = "https"
            components.port = nil
            guard let secureURL = components.url else { throw ResolutionError.invalidResponse }
            current = secureURL
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let delegate = RedirectBlocker()
        var visited: Set<URL> = []
        for _ in 0..<5 {
            try Task.checkCancellation()
            guard visited.insert(current).inserted else { throw ResolutionError.tooManyRedirects }
            var request = URLRequest(url: current)
            request.httpShouldHandleCookies = false
            let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
            bytes.task.cancel()
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse,
                  [301, 302, 303, 307, 308].contains(response.statusCode),
                  let location = response.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: location, relativeTo: current)?.absoluteURL
            else { throw ResolutionError.invalidResponse }
            guard BiliLinkParser.isAllowedURL(next) else { throw ResolutionError.unsupportedDestination }
            if let target = BiliLinkParser.parse(next.absoluteString) { return target }
            guard BiliLinkParser.isShortURL(next) else { throw ResolutionError.unsupportedDestination }
            current = next
        }
        throw ResolutionError.tooManyRedirects
    }

    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
