import CryptoKit
import Foundation

enum APIError: LocalizedError {
    case network(Error)
    case decoding(Error)
    case server(code: Int, message: String)
    case invalidURL
    case emptyData

    var errorDescription: String? {
        switch self {
        case .network(let error):
            return "网络请求失败：\(error.localizedDescription)"
        case .decoding:
            return "数据解析失败"
        case .server(let code, let message):
            if message.isEmpty {
                return "请求失败（\(code)）"
            }
            return message
        case .invalidURL:
            return "请求地址无效"
        case .emptyData:
            return "没有更多内容了"
        }
    }
}

struct BiliResponse<Data: Decodable>: Decodable {
    let code: Int
    let message: String?
    let data: Data?
    let result: Data?
}

actor HTTPClient {
    static let shared = HTTPClient()

    static let apiBase = "https://api.bilibili.com"

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private let session: URLSession
    private var anonymousCookie: String?
    private var loginCookie: String?
    private var sessionRevision = UUID()
    private var bootstrapped = false
    private var bootstrapTask: Task<Void, Never>?
    private var ticketExpires = 0
    private var ticketRefreshTask: Task<Void, Never>?

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        session = URLSession(configuration: configuration)
    }

    init(session: URLSession) {
        self.session = session
    }

    func get<T: Decodable>(
        _ path: String,
        query: String,
        base: String = HTTPClient.apiBase,
        headers: [String: String] = [:]
    ) async throws -> T {
        await bootstrapIfNeeded()
        let envelope: BiliResponse<T> = try await send(path: path, query: query, base: base, headers: headers)
        return try Self.unwrap(envelope)
    }

    func getPlayURL(
        params: [String: String],
        sign: @Sendable ([String: String]) async -> String = { await WBISigner.shared.sign($0) }
    ) async throws -> PlayURL {
        let revision = sessionRevision
        await bootstrapIfNeeded()
        try Task.checkCancellation()
        guard revision == sessionRevision else { throw CancellationError() }
        let cookie = Self.mergeCookies(anonymous: anonymousCookie, login: loginCookie)
        let session = Self.cookieValue("SESSDATA", in: cookie)
        var requestParams = params
        requestParams["try_look"] = session?.isEmpty == false ? nil : "1"
        let query = await sign(requestParams)
        try Task.checkCancellation()
        guard revision == sessionRevision else { throw CancellationError() }
        let envelope: BiliResponse<PlayURL> = try await send(
            path: "/x/player/wbi/playurl", query: query, base: Self.apiBase, headers: ["Cookie": cookie]
        )
        try Task.checkCancellation()
        guard revision == sessionRevision else { throw CancellationError() }
        return try Self.unwrap(envelope)
    }

    func postJSON<T: Decodable>(_ path: String, query: String, body: Data, base: String, headers: [String: String] = [:]) async throws -> T {
        let revision = sessionRevision
        let cookie = loginCookie
        await bootstrapIfNeeded()
        try Task.checkCancellation()
        guard revision == sessionRevision else { throw CancellationError() }
        var requestHeaders = headers
        requestHeaders["Cookie"] = Self.mergeCookies(anonymous: anonymousCookie, login: cookie)
        requestHeaders["Content-Type"] = "application/json"
        let envelope: BiliResponse<T> = try await send(path: path, query: query, base: base, method: "POST", body: body, headers: requestHeaders)
        return try Self.unwrap(envelope)
    }

    func envelope<T: Decodable>(
        _ path: String,
        query: String,
        base: String = HTTPClient.apiBase
    ) async throws -> BiliResponse<T> {
        await bootstrapIfNeeded()
        return try await send(path: path, query: query, base: base)
    }

    func post<T: Decodable>(
        _ path: String,
        form: [String: String],
        base: String = HTTPClient.apiBase,
        headers: [String: String] = [:]
    ) async throws -> T {
        let envelope: BiliResponse<T> = try await postEnvelope(path, form: form, base: base, headers: headers)
        return try Self.unwrap(envelope)
    }

    func postEnvelope<T: Decodable>(
        _ path: String,
        form: [String: String],
        base: String = HTTPClient.apiBase,
        headers: [String: String] = [:]
    ) async throws -> BiliResponse<T> {
        let revision = sessionRevision
        let cookie = loginCookie
        await bootstrapIfNeeded()
        try Task.checkCancellation()
        guard revision == sessionRevision else { throw CancellationError() }
        var requestHeaders = headers
        requestHeaders["Cookie"] = Self.mergeCookies(anonymous: anonymousCookie, login: cookie)
        var fields = form
        if let csrf = cookie.flatMap({ Self.csrfToken(in: $0) }) {
            if fields["csrf"] == nil { fields["csrf"] = csrf }
            if base.contains("live.bilibili.com"), fields["csrf_token"] == nil {
                fields["csrf_token"] = csrf
            }
        }

        let body = fields
            .sorted { $0.key < $1.key }
            .map { "\(QueryEncoder.escape($0.key))=\(QueryEncoder.escape($0.value))" }
            .joined(separator: "&")

        return try await send(
            path: path,
            query: "",
            base: base,
            method: "POST",
            body: Data(body.utf8),
            headers: requestHeaders
        )
    }

    func postVoid(
        _ path: String,
        form: [String: String],
        base: String = HTTPClient.apiBase,
        headers: [String: String] = [:]
    ) async throws {
        let envelope: BiliResponse<EmptyPayload> = try await postEnvelope(path, form: form, base: base, headers: headers)
        guard envelope.code == 0 else {
            throw APIError.server(code: envelope.code, message: envelope.message ?? "")
        }
    }

    func takeLoginCookie() -> String? {
        let cookie = loginCookie
        sessionRevision = UUID()
        loginCookie = nil
        return cookie
    }

    func revokeLoginCookie(_ cookie: String) async {
        guard let csrf = Self.csrfToken(in: cookie) else { return }
        _ = try? await performRequest(
            path: "/login/exit/v2",
            query: "",
            base: "https://passport.bilibili.com",
            method: "POST",
            body: Data("biliCSRF=\(QueryEncoder.escape(csrf))".utf8),
            headers: ["Cookie": cookie]
        )
    }

    func setLoginCookie(_ value: String?) {
        sessionRevision = UUID()
        loginCookie = value
    }

    private static func unwrap<T>(_ envelope: BiliResponse<T>) throws -> T {
        guard envelope.code == 0 else {
            throw APIError.server(code: envelope.code, message: envelope.message ?? "")
        }
        guard let data = envelope.data ?? envelope.result else {
            throw APIError.emptyData
        }
        return data
    }

    private var csrfToken: String? {
        loginCookie.flatMap { Self.csrfToken(in: $0) }
    }

    private static func csrfToken(in cookie: String) -> String? {
        cookieValue("bili_jct", in: cookie)
    }

    private static func cookieValue(_ key: String, in cookie: String) -> String? {
        for pair in cookie.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            if name == key {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    func rawData(
        _ path: String,
        query: String,
        base: String = HTTPClient.apiBase
    ) async throws -> Data {
        await bootstrapIfNeeded()
        return try await performRequest(path: path, query: query, base: base)
    }

    private func send<T: Decodable>(
        path: String,
        query: String,
        base: String,
        method: String = "GET",
        body: Data? = nil,
        headers: [String: String] = [:]
    ) async throws -> T {
        let data = try await performRequest(
            path: path,
            query: query,
            base: base,
            method: method,
            body: body,
            headers: headers
        )
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.decoding(error)
        }
    }

    private func performRequest(
        path: String,
        query: String,
        base: String,
        method: String = "GET",
        body: Data? = nil,
        headers: [String: String] = [:]
    ) async throws -> Data {
        var urlString = base + path
        if !query.isEmpty {
            urlString += "?" + query
        }
        guard let url = URL(string: urlString) else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
        if method == "POST" {
            request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body

        let cookie = Self.mergeCookies(anonymous: anonymousCookie, login: loginCookie)
        if !cookie.isEmpty, request.value(forHTTPHeaderField: "Cookie") == nil {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.network(error)
        }

        if let http = response as? HTTPURLResponse, http.statusCode == 412 {
            throw APIError.server(code: 412, message: "请求被拦截，稍后再试")
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.server(code: http.statusCode, message: "服务异常（\(http.statusCode)）")
        }

        return data
    }

    private static func mergeCookies(anonymous: String?, login: String?) -> String {
        var merged: [String: String] = [:]
        for source in [anonymous, login].compactMap({ $0 }) {
            for pair in source.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let name = parts[0].trimmingCharacters(in: .whitespaces)
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                merged[name] = value
            }
        }
        return merged
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
    }

    private func bootstrapIfNeeded() async {
        if bootstrapped {
            let now = Int(Date().timeIntervalSince1970)
            if ticketExpires > 0, ticketExpires <= now + 3600 {
                if let ticketRefreshTask {
                    await ticketRefreshTask.value
                } else {
                    let task = Task { await self.ensureWebTicketIfNeeded() }
                    ticketRefreshTask = task
                    await task.value
                    ticketRefreshTask = nil
                }
            }
            return
        }
        if let bootstrapTask {
            await bootstrapTask.value
            return
        }
        let task = Task {
            await self.performBootstrap()
        }
        bootstrapTask = task
        await task.value
        bootstrapTask = nil
    }

    private func performBootstrap() async {
        if let saved = UserDefaults.standard.string(forKey: "bili.cookie"), !saved.isEmpty {
            anonymousCookie = saved
            bootstrapped = true
            await ensureWebTicketIfNeeded()
            return
        }

        struct Spi: Decodable {
            let b3: String?
            let b4: String?

            enum CodingKeys: String, CodingKey {
                case b3 = "b_3"
                case b4 = "b_4"
            }
        }

        struct SpiResponse: Decodable {
            let code: Int
            let data: Spi?
        }

        guard let response: SpiResponse = try? await send(
            path: "/x/frontend/finger/spi",
            query: "",
            base: Self.apiBase
        ),
        let spi = response.data,
        let buvid3 = spi.b3, !buvid3.isEmpty
        else { return }

        let nut = Int(Date().timeIntervalSince1970)
        var parts = ["buvid3=\(buvid3)", "b_nut=\(nut)"]
        if let buvid4 = spi.b4, !buvid4.isEmpty {
            parts.append("buvid4=\(buvid4)")
        }
        let cookie = parts.joined(separator: "; ")
        anonymousCookie = cookie
        UserDefaults.standard.set(cookie, forKey: "bili.cookie")
        bootstrapped = true
        await ensureWebTicketIfNeeded()
    }

    private func ensureWebTicketIfNeeded() async {
        let now = Int(Date().timeIntervalSince1970)
        let savedExpires = UserDefaults.standard.integer(forKey: "bili.ticket.expires")
        if let savedTicket = UserDefaults.standard.string(forKey: "bili.ticket"),
           !savedTicket.isEmpty,
           savedExpires > now + 3600 {
            ticketExpires = savedExpires
            anonymousCookie = Self.mergeCookies(
                anonymous: anonymousCookie,
                login: "bili_ticket=\(savedTicket); bili_ticket_expires=\(savedExpires)"
            )
            return
        }

        guard let ticketKey = RequestSigningConfig.current.ticketKey else { return }

        struct TicketData: Decodable {
            let ticket: String?
            let createdAt: Int?
            let ttl: Int?

            enum CodingKeys: String, CodingKey {
                case ticket, ttl
                case createdAt = "created_at"
            }
        }

        let key = SymmetricKey(data: Data(ticketKey.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data("ts\(now)".utf8), using: key)
        let hexsign = mac.map { String(format: "%02x", $0) }.joined()
        let query = QueryEncoder.encode([
            "key_id": "ec02",
            "hexsign": hexsign,
            "context[ts]": "\(now)",
            "csrf": csrfToken ?? "",
        ])
        guard let envelope: BiliResponse<TicketData> = try? await send(
            path: "/bapis/bilibili.api.ticket.v1.Ticket/GenWebTicket",
            query: query,
            base: Self.apiBase,
            method: "POST"
        ),
        envelope.code == 0,
        let ticket = envelope.data?.ticket,
        !ticket.isEmpty
        else { return }

        let expires = (envelope.data?.createdAt ?? now) + (envelope.data?.ttl ?? 259200)
        ticketExpires = expires
        UserDefaults.standard.set(ticket, forKey: "bili.ticket")
        UserDefaults.standard.set(expires, forKey: "bili.ticket.expires")
        anonymousCookie = Self.mergeCookies(
            anonymous: anonymousCookie,
            login: "bili_ticket=\(ticket); bili_ticket_expires=\(expires)"
        )
    }
}

struct EmptyPayload: Decodable {}
