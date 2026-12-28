import Foundation
import Observation

extension FollowingUser: Equatable {
    static func == (lhs: FollowingUser, rhs: FollowingUser) -> Bool {
        lhs.mid == rhs.mid
            && lhs.uname == rhs.uname
            && lhs.face == rhs.face
            && lhs.sign == rhs.sign
    }
}

struct MutedAuthor: Identifiable, Hashable, Codable, Sendable {
    let mid: Int64
    let name: String
    let face: String?

    var id: Int64 { mid }

    var faceURL: URL? {
        BiliURL.image(face, thumbnailWidth: 96)
    }
}

@MainActor
@Observable
final class BlocklistStore {
    static let shared = BlocklistStore()

    private(set) var blockedUsers: [FollowingUser] = []
    private(set) var blockedMIDs: Set<Int64> = []
    private(set) var mutedMIDs: Set<Int64> = []
    private(set) var mutedAuthors: [MutedAuthor] = []
    private(set) var isSyncing = false
    private(set) var lastSyncError: String?

    @ObservationIgnored private let mutedMIDsKey = "blocklist.mutedMIDs"
    @ObservationIgnored private let mutedAuthorsKey = "blocklist.mutedAuthors"
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncID = UUID()
    @ObservationIgnored private var sessionID = UUID()

    private init() {
        loadMutedFromDefaults()
    }

    func isBlocked(_ mid: Int64) -> Bool {
        guard mid > 0 else { return false }
        return blockedMIDs.contains(mid)
    }

    func isMutedOrBlocked(_ mid: Int64) -> Bool {
        guard mid > 0 else { return false }
        return blockedMIDs.contains(mid) || mutedMIDs.contains(mid)
    }

    func syncIfLoggedIn() async {
        guard AuthStore.shared.isLoggedIn else {
            clearSessionOnLogout()
            return
        }
        if let existing = syncTask {
            await existing.value
            return
        }
        let id = UUID()
        syncID = id
        let task = Task { @MainActor [weak self] in
            guard let self, self.syncID == id, !Task.isCancelled else { return }
            self.isSyncing = true
            self.lastSyncError = nil
            defer {
                if self.syncID == id {
                    self.isSyncing = false
                    self.syncTask = nil
                }
            }

            var collected: [FollowingUser] = []
            var seen: Set<Int64> = []
            var page = 1
            let pageSize = 50
            let maxPages = 20

            do {
                while page <= maxPages {
                    let result = try await BiliAPI.blacklist(page: page, pageSize: pageSize)
                    guard self.syncID == id else { return }
                    try Task.checkCancellation()
                    let fresh = result.items.filter { seen.insert($0.mid).inserted }
                    collected.append(contentsOf: fresh)
                    if !result.hasMore || fresh.isEmpty {
                        break
                    }
                    page += 1
                }
                self.blockedUsers = collected
                self.blockedMIDs = seen
            } catch {
                guard self.syncID == id, !Task.isCancelled else { return }
                self.lastSyncError = error.localizedDescription
            }
        }
        syncTask = task
        await task.value
    }

    func block(mid: Int64, name: String = "", face: String? = nil) async throws {
        guard mid > 0 else { return }
        let session = sessionID
        try await BiliAPI.setBlocked(mid: mid, blocked: true)
        guard sessionID == session else { throw CancellationError() }
        cancelSync()
        blockedMIDs.insert(mid)
        if !blockedUsers.contains(where: { $0.mid == mid }) {
            let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let user = FollowingUser(
                mid: mid,
                uname: resolvedName.isEmpty ? "UID \(mid)" : resolvedName,
                face: face,
                sign: nil
            )
            blockedUsers.insert(user, at: 0)
        }
    }

    func unblock(mid: Int64) async throws {
        guard mid > 0 else { return }
        let session = sessionID
        try await BiliAPI.setBlocked(mid: mid, blocked: false)
        guard sessionID == session else { throw CancellationError() }
        cancelSync()
        blockedMIDs.remove(mid)
        blockedUsers.removeAll { $0.mid == mid }
    }

    func muteAuthor(mid: Int64) {
        muteAuthor(mid: mid, name: "", face: nil)
    }

    func muteAuthor(mid: Int64, name: String, face: String? = nil) {
        guard mid > 0 else { return }
        mutedMIDs.insert(mid)
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = mutedAuthors.firstIndex(where: { $0.mid == mid }) {
            let existing = mutedAuthors[index]
            let updatedName = resolvedName.isEmpty ? existing.name : resolvedName
            let updatedFace = face ?? existing.face
            mutedAuthors[index] = MutedAuthor(mid: mid, name: updatedName, face: updatedFace)
        } else {
            let author = MutedAuthor(
                mid: mid,
                name: resolvedName.isEmpty ? "UID \(mid)" : resolvedName,
                face: face
            )
            mutedAuthors.insert(author, at: 0)
        }
        persistMutedToDefaults()
    }

    func unmuteAuthor(mid: Int64) {
        guard mid > 0 else { return }
        mutedMIDs.remove(mid)
        mutedAuthors.removeAll { $0.mid == mid }
        persistMutedToDefaults()
    }

    private func cancelSync() {
        syncID = UUID()
        syncTask?.cancel()
        syncTask = nil
        isSyncing = false
    }

    func clearSessionOnLogout() {
        sessionID = UUID()
        cancelSync()
        lastSyncError = nil
        blockedUsers = []
        blockedMIDs = []
    }

    private func loadMutedFromDefaults() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: mutedAuthorsKey),
           let decoded = try? JSONDecoder().decode([MutedAuthor].self, from: data) {
            mutedAuthors = decoded
            mutedMIDs = Set(decoded.map(\.mid))
        }
        if let rawMIDs = defaults.array(forKey: mutedMIDsKey) as? [NSNumber] {
            let mids = rawMIDs.map(\.int64Value).filter { $0 > 0 }
            for mid in mids where !mutedMIDs.contains(mid) {
                mutedMIDs.insert(mid)
                mutedAuthors.append(MutedAuthor(mid: mid, name: "UID \(mid)", face: nil))
            }
        }
    }

    private func persistMutedToDefaults() {
        let defaults = UserDefaults.standard
        defaults.set(mutedMIDs.map { NSNumber(value: $0) }, forKey: mutedMIDsKey)
        if let encoded = try? JSONEncoder().encode(mutedAuthors) {
            defaults.set(encoded, forKey: mutedAuthorsKey)
        }
    }
}
