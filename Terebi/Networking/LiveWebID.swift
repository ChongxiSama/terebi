import Foundation

actor LiveWebID {
    static let shared = LiveWebID {
        let data = try await HTTPClient.shared.rawData(
            "/p/eden/area-tags",
            query: "",
            base: "https://live.bilibili.com"
        )
        guard let html = String(data: data, encoding: .utf8),
              let id = LiveWebID.extract(from: html) else {
            throw APIError.server(code: -1, message: "获取直播分区信息失败，请稍后重试")
        }
        return id
    }

    private let loader: @Sendable () async throws -> String
    private var cached: (value: String, expires: ContinuousClock.Instant)?
    private var inFlight: Task<String, Error>?

    init(loader: @escaping @Sendable () async throws -> String) {
        self.loader = loader
    }

    func value() async throws -> String {
        try Task.checkCancellation()
        if let cached, cached.expires > .now {
            return cached.value
        }
        let task: Task<String, Error>
        if let inFlight {
            task = inFlight
        } else {
            task = Task {
                defer { inFlight = nil }
                let id = try await loader()
                cached = (id, .now.advanced(by: .seconds(600)))
                return id
            }
            inFlight = task
        }
        let id = try await task.value
        try Task.checkCancellation()
        return id
    }

    func invalidate(_ value: String) {
        if cached?.value == value {
            cached = nil
        }
    }

    static func extract(from html: String) -> String? {
        if let match = html.firstMatch(of: #/window\._render_data_\s*=\s*\{[^{}<]*?"access_id"\s*:\s*"([A-Za-z0-9._~-]{1,4096})"/#) {
            return String(match.output.1)
        }
        guard let script = html.firstMatch(of: #/<script\b[^>]*\bid\s*=\s*["']__RENDER_DATA__["'][^>]*>([^<]*)</#),
              let json = String(script.output.1).removingPercentEncoding,
              let data = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let id = data["access_id"] as? String,
              id.wholeMatch(of: #/[A-Za-z0-9._~-]{1,4096}/#) != nil else { return nil }
        return id
    }
}
