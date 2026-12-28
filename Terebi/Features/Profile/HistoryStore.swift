import Foundation
import Observation

struct HistoryEntry: Codable, Identifiable, Sendable {
    let bvid: String
    var title: String
    var coverString: String?
    var ownerName: String
    var duration: Int
    var progress: Double
    var updatedAt: Date
    var cid: Int64?

    var id: String { bvid }

    var coverURL: URL? {
        coverString.flatMap { URL(string: $0) }
    }

    var isFinished: Bool {
        duration > 0 && progress >= Double(duration) - 10
    }

    var card: VideoCard {
        VideoCard(
            bvid: bvid,
            title: title,
            coverURL: coverURL,
            duration: duration,
            ownerName: ownerName,
            ownerFaceURL: nil,
            views: 0,
            danmakus: 0
        )
    }
}

@MainActor
@Observable
final class HistoryStore {
    static let shared = HistoryStore()

    private static let storageKey = "watch.history"

    private(set) var entries: [HistoryEntry] = []

    private init() {
        load()
    }

    func progress(for bvid: String) -> Double? {
        entries.first { $0.bvid == bvid }?.progress
    }

    func record(
        bvid: String,
        title: String,
        coverURL: URL?,
        ownerName: String,
        duration: Int,
        progress: Double,
        cid: Int64? = nil
    ) {
        guard progress >= 3, progress.isFinite else { return }

        let entry = HistoryEntry(
            bvid: bvid,
            title: title,
            coverString: coverURL?.absoluteString,
            ownerName: ownerName,
            duration: duration,
            progress: progress,
            updatedAt: Date(),
            cid: cid
        )

        entries.removeAll { $0.bvid == bvid }
        entries.insert(entry, at: 0)
        if entries.count > 200 {
            entries.removeLast(entries.count - 200)
        }
        save()
    }

    func remove(_ entry: HistoryEntry) {
        entries.removeAll { $0.bvid == entry.bvid }
        save()
    }

    func clear() {
        entries.removeAll()
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: data)
        else { return }
        entries = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}
