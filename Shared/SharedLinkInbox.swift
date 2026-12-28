import Foundation

struct SharedLink: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let rawValue: String
    let createdAt: Date
}

enum SharedLinkInbox {
    static var groupID: String {
        let configured = Bundle.main.object(forInfoDictionaryKey: "TerebiAppGroup") as? String
        return configured.flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 } ?? "group.com.example.terebi"
    }

    static func pending() throws -> [SharedLink] {
        let directory = try directory()
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        return try urls.filter { $0.pathExtension == "json" }.map { url in
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size < 64 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode(SharedLink.self, from: Data(contentsOf: url))
        }.sorted { $0.createdAt < $1.createdAt }
    }

    @discardableResult
    static func save(rawValue: String) throws -> SharedLink {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 16 * 1024 else { throw CocoaError(.fileWriteInvalidFileName) }
        let item = SharedLink(id: UUID(), rawValue: value, createdAt: Date())
        let url = try directory().appendingPathComponent(item.id.uuidString).appendingPathExtension("json")
        try JSONEncoder().encode(item).write(to: url, options: .atomic)
        return item
    }

    static func remove(id: UUID) throws {
        let url = try directory().appendingPathComponent(id.uuidString).appendingPathExtension("json")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private static func directory() throws -> URL {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            throw NSError(domain: "SharedLinkInbox", code: 1, userInfo: [NSLocalizedDescriptionKey: "共享空间不可用，请确认 App 与分享扩展的 App Group 签名配置一致"])
        }
        let folder = container.appendingPathComponent("SharedLinks", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
