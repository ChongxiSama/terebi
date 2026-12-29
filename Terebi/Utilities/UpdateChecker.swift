import Foundation
import Observation

@MainActor
@Observable
final class UpdateChecker {
    static let shared = UpdateChecker()

    struct ReleaseInfo: Equatable, Identifiable, Sendable {
        let version: String
        let notes: String
        let url: URL

        var id: String { version }
    }

    enum CheckStatus: Equatable {
        case idle
        case checking
        case upToDate
        case available(ReleaseInfo)
        case failed(String)
    }

    private struct GitHubReleaseDTO: Decodable {
        let tagName: String
        let body: String?
        let htmlURL: String

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case body
            case htmlURL = "html_url"
        }
    }

    private static let latestURL = URL(string: "https://api.github.com/repos/ChongxiSama/terebi/releases/latest")!
    private static let lastCheckKey = "update.lastCheckAt"
    private static let skippedVersionKey = "update.skippedVersion"
    private static let autoCheckInterval: TimeInterval = 24 * 60 * 60

    private(set) var status: CheckStatus = .idle
    var presentedRelease: ReleaseInfo?
    var isPresentingAlert = false

    private init() {}

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    static func parseVersion(_ raw: String) -> [Int]? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") {
            value.removeFirst()
        }
        if let separator = value.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            value = String(value[..<separator])
        }
        guard !value.isEmpty else { return nil }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), let number = Int(part), number >= 0 else {
                return nil
            }
            numbers.append(number)
        }
        return numbers.isEmpty ? nil : numbers
    }

    static func isNewer(remote: String, than local: String) -> Bool {
        guard let remoteParts = parseVersion(remote),
              let localParts = parseVersion(local) else {
            return false
        }
        let maxCount = max(remoteParts.count, localParts.count)
        for idx in 0..<maxCount {
            let r = idx < remoteParts.count ? remoteParts[idx] : 0
            let l = idx < localParts.count ? localParts[idx] : 0
            if r != l { return r > l }
        }
        return false
    }

    func check(manual: Bool) async {
        guard status != .checking else { return }

        let defaults = UserDefaults.standard
        if !manual {
            if let last = defaults.object(forKey: Self.lastCheckKey) as? Date,
               Date().timeIntervalSince(last) < Self.autoCheckInterval {
                return
            }
        }

        status = .checking

        var request = URLRequest(url: Self.latestURL, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Terebi/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            guard (200..<300).contains(http.statusCode) else {
                let message = http.statusCode == 404
                    ? "未找到已发布的版本"
                    : "检查失败（HTTP \(http.statusCode)）"
                status = manual ? .failed(message) : .idle
                return
            }

            let dto = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
            guard let url = URL(string: dto.htmlURL),
                  url.scheme?.lowercased() == "https",
                  url.host?.lowercased() == "github.com" else {
                status = manual ? .failed("发布地址无效") : .idle
                return
            }

            defaults.set(Date(), forKey: Self.lastCheckKey)

            let normalizedRemote = dto.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.isNewer(remote: normalizedRemote, than: Self.currentVersion) {
                let notes = (dto.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let info = ReleaseInfo(version: normalizedRemote, notes: notes, url: url)
                status = .available(info)
                let skipped = defaults.string(forKey: Self.skippedVersionKey)
                if manual || skipped != normalizedRemote {
                    presentedRelease = info
                    isPresentingAlert = true
                }
            } else {
                status = .upToDate
            }
        } catch is CancellationError {
            status = .idle
        } catch {
            if (error as? URLError)?.code == .cancelled {
                status = .idle
                return
            }
            status = manual ? .failed(error.localizedDescription) : .idle
        }
    }

    func skip(version: String) {
        UserDefaults.standard.set(version, forKey: Self.skippedVersionKey)
        clearPresentation()
    }

    func clearPresentation() {
        isPresentingAlert = false
        presentedRelease = nil
    }
}
