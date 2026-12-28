import Foundation

struct QRLoginInfo: Sendable {
    let url: String
    let key: String
}

enum QRLoginStatus: Sendable, Equatable {
    case pending
    case scanned
    case confirmed
    case expired
}

actor PassportClient {
    static let shared = PassportClient()

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static let webLoginURL = URL(string: "https://passport.bilibili.com/h5-app/passport/login")!
    static let mobileSafariUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private static let wantedCookies: Set<String> = [
        "SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid",
        "buvid3", "buvid4", "b_nut",
    ]

    static func webViewCookieString(from cookies: [HTTPCookie]) -> String? {
        var pairs: [String: String] = [:]
        for cookie in cookies {
            let domain = cookie.domain.lowercased()
            guard domain == "bilibili.com" || domain.hasSuffix(".bilibili.com"),
                  wantedCookies.contains(cookie.name),
                  !cookie.value.isEmpty
            else {
                continue
            }
            pairs[cookie.name] = cookie.value
        }

        guard let sessdata = pairs["SESSDATA"], !sessdata.isEmpty,
              let csrf = pairs["bili_jct"], !csrf.isEmpty
        else {
            return nil
        }

        return pairs
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
    }

    private let base = "https://passport.bilibili.com"
    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        session = URLSession(configuration: configuration)
    }

    func generate() async throws -> QRLoginInfo {
        struct GenerateData: Decodable {
            let url: String
            let qrcodeKey: String

            enum CodingKeys: String, CodingKey {
                case url
                case qrcodeKey = "qrcode_key"
            }
        }

        let query = QueryEncoder.encode(["source": "main-fe-header"])
        let envelope: BiliResponse<GenerateData> = try await perform(
            "/x/passport-login/web/qrcode/generate",
            query: query
        )
        guard envelope.code == 0, let data = envelope.data else {
            throw APIError.server(code: envelope.code, message: envelope.message ?? "")
        }
        return QRLoginInfo(url: data.url, key: data.qrcodeKey)
    }

    func poll(key: String) async throws -> (status: QRLoginStatus, cookie: String?) {
        struct PollData: Decodable {
            let url: String?
            let refreshToken: String?
            let timestamp: Int64?
            let code: Int
            let message: String?

            enum CodingKeys: String, CodingKey {
                case url, timestamp, code, message
                case refreshToken = "refresh_token"
            }
        }

        let query = QueryEncoder.encode([
            "qrcode_key": key,
            "source": "main-fe-header",
        ])
        let (envelope, cookies): (BiliResponse<PollData>, [HTTPCookie]) = try await performWithCookies(
            "/x/passport-login/web/qrcode/poll",
            query: query
        )
        guard envelope.code == 0, let data = envelope.data else {
            throw APIError.server(code: envelope.code, message: envelope.message ?? "")
        }

        switch data.code {
        case 0:
            guard let cookie = Self.cookieString(from: cookies, fallbackURL: data.url) else {
                throw APIError.server(code: 0, message: "未获取到登录凭证")
            }
            return (.confirmed, cookie)
        case 86090:
            return (.scanned, nil)
        case 86101:
            return (.pending, nil)
        case 86038:
            return (.expired, nil)
        default:
            throw APIError.server(code: data.code, message: data.message ?? "")
        }
    }

    private func perform<T: Decodable>(_ path: String, query: String) async throws -> T {
        let (data, _) = try await raw(path, query: query)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.decoding(error)
        }
    }

    private func performWithCookies<T: Decodable>(
        _ path: String,
        query: String
    ) async throws -> (T, [HTTPCookie]) {
        let (data, cookies) = try await raw(path, query: query)
        do {
            return (try JSONDecoder().decode(T.self, from: data), cookies)
        } catch {
            throw APIError.decoding(error)
        }
    }

    private func raw(_ path: String, query: String) async throws -> (Data, [HTTPCookie]) {
        guard let url = URL(string: base + path + "?" + query) else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.network(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidURL
        }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.server(code: http.statusCode, message: "登录服务异常（\(http.statusCode)）")
        }

        let headers = http.allHeaderFields.reduce(into: [String: String]()) { result, entry in
            if let key = entry.key as? String, let value = entry.value as? String {
                result[key] = value
            }
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        return (data, cookies)
    }

    private static func cookieString(from cookies: [HTTPCookie], fallbackURL: String?) -> String? {
        var pairs: [String: String] = [:]
        for cookie in cookies where wantedCookies.contains(cookie.name) {
            pairs[cookie.name] = cookie.value
        }

        if let fallbackURL,
           let components = URLComponents(string: fallbackURL) {
            for item in components.queryItems ?? [] where wantedCookies.contains(item.name) {
                if pairs[item.name] == nil || pairs[item.name]?.isEmpty == true,
                   let value = item.value, !value.isEmpty {
                    pairs[item.name] = value
                }
            }
        }

        guard pairs["SESSDATA"] != nil else { return nil }
        return pairs
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
    }
}
