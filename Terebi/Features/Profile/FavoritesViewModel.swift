import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class FavoritesViewModel {
    let mid: Int64
    private(set) var folders: [FavoriteFolder] = []
    private(set) var collected: [CollectedFolder] = []
    private(set) var collectedState: LoadState = .idle
    private(set) var collectedHasMore = false
    private(set) var isLoadingMoreCollected = false
    private(set) var collectedLoadMoreError: String?
    private var collectedPage = 1
    private var collectedRequestID = UUID()
    private(set) var state: LoadState = .idle
    private(set) var errorMessage: String?

    init(mid: Int64) {
        self.mid = mid
    }

    func load() async {
        guard state == .idle || state.errorMessage != nil else { return }
        await reload()
    }

    func reload(silently: Bool = false) async {
        if !silently || folders.isEmpty {
            state = .loading
        }
        do {
            folders = try await BiliAPI.favoriteFolders(mid: mid)
            state = .loaded
        } catch {
            if !silently || folders.isEmpty {
                state = .failed(error.localizedDescription)
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    func loadCollectedIfNeeded() async {
        guard collectedState == .idle || collectedState.errorMessage != nil else { return }
        await reloadCollected()
    }

    func reloadCollected() async {
        let id = UUID()
        let session = AuthStore.shared.sessionID
        collectedRequestID = id
        isLoadingMoreCollected = false
        collectedLoadMoreError = nil
        collectedState = .loading
        do {
            let page = try await BiliAPI.collectedFolders(mid: mid, page: 1)
            guard collectedRequestID == id, AuthStore.shared.sessionID == session else { return }
            try Task.checkCancellation()
            var seen = Set<Int64>()
            collected = page.items.filter { seen.insert($0.id).inserted }
            collectedPage = 1
            collectedHasMore = page.hasMore
            collectedState = .loaded
        } catch {
            guard collectedRequestID == id, AuthStore.shared.sessionID == session else { return }
            collectedState = Task.isCancelled ? .idle : .failed(error.localizedDescription)
        }
    }

    func loadMoreCollected() async {
        guard collectedState == .loaded, collectedHasMore, !isLoadingMoreCollected else { return }
        let id = collectedRequestID
        let session = AuthStore.shared.sessionID
        isLoadingMoreCollected = true
        collectedLoadMoreError = nil
        defer {
            if collectedRequestID == id { isLoadingMoreCollected = false }
        }
        do {
            let page = try await BiliAPI.collectedFolders(mid: mid, page: collectedPage + 1)
            guard collectedRequestID == id, AuthStore.shared.sessionID == session else { return }
            try Task.checkCancellation()
            var seen = Set(collected.map(\.id))
            let fresh = page.items.filter { seen.insert($0.id).inserted }
            guard !fresh.isEmpty || !page.hasMore else {
                throw APIError.server(code: -1, message: "列表分页未推进，请刷新后重试")
            }
            collected.append(contentsOf: fresh)
            collectedPage += 1
            collectedHasMore = page.hasMore
        } catch {
            guard collectedRequestID == id, AuthStore.shared.sessionID == session, !Task.isCancelled else { return }
            collectedLoadMoreError = error.localizedDescription
        }
    }

    func createFolder(title: String) async {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            _ = try await BiliAPI.createFavoriteFolder(title: name)
            await reload(silently: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func editFolder(
        folder: FavoriteFolder,
        title: String,
        intro: String?,
        isPrivate: Bool
    ) async -> String? {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return "收藏夹名称不能为空"
        }
        do {
            try await BiliAPI.editFavoriteFolder(
                mediaID: folder.id,
                title: name,
                intro: intro,
                cover: nil,
                isPrivate: isPrivate
            )
            await reload(silently: true)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func delete(folder: FavoriteFolder) async {
        do {
            try await BiliAPI.deleteFavoriteFolder(id: folder.id)
            folders.removeAll { $0.id == folder.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearError() {
        errorMessage = nil
    }
}

@MainActor
@Observable
final class FavoriteDetailViewModel {
    let folder: FavoriteFolder
    var keyword = ""
    private(set) var items: [VideoCard] = []
    private(set) var state: LoadState = .idle
    private(set) var isLoadingMore = false
    private(set) var hasMore = true
    private(set) var loadMoreError: String?
    private(set) var errorMessage: String?
    private(set) var isPerformingBatchAction = false
    private(set) var availableTargetFolders: [FavoriteFolder] = []
    private(set) var isLoadingTargetFolders = false

    @ObservationIgnored private var nextPage = 2
    @ObservationIgnored private var seenBVIDs: Set<String> = []
    @ObservationIgnored private var hasLoadedOnce = false
    private var requestID = UUID()
    private var isRefreshing = false
    private var loadedQuery = ""

    @ObservationIgnored private let fetchPage: (Int64, Int, String) async throws -> (items: [VideoCard], hasMore: Bool)

    init(
        folder: FavoriteFolder,
        fetchPage: @escaping (Int64, Int, String) async throws -> (items: [VideoCard], hasMore: Bool) = {
            try await BiliAPI.favoriteMedias(mediaID: $0, page: $1, keyword: $2)
        }
    ) {
        self.folder = folder
        self.fetchPage = fetchPage
    }

    func allVideosForPlayback() async throws -> [VideoCard] {
        let query = loadedQuery
        let id = requestID
        let session = AuthStore.shared.sessionID
        var videos: [VideoCard] = []
        var seen = Set<String>()
        var page = 1
        while true {
            try Task.checkCancellation()
            let result = try await fetchPage(folder.id, page, query)
            guard requestID == id, AuthStore.shared.sessionID == session else { throw CancellationError() }
            try Task.checkCancellation()
            let fresh = result.items.filter { seen.insert($0.bvid).inserted }
            videos.append(contentsOf: fresh)
            if !result.hasMore { return videos }
            guard !fresh.isEmpty else {
                throw APIError.server(code: -1, message: "列表分页未推进，请刷新后重试")
            }
            page += 1
        }
    }

    func remove(_ video: VideoCard) async {
        guard let aid = video.aid else { return }
        do {
            try await BiliAPI.favorite(aid: aid, add: [], remove: [folder.id])
            items.removeAll { $0.bvid == video.bvid }
            seenBVIDs.remove(video.bvid)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadTargetFolders(mid: Int64) async {
        guard mid > 0 else { return }
        isLoadingTargetFolders = true
        defer { isLoadingTargetFolders = false }
        do {
            let all = try await BiliAPI.favoriteFolders(mid: mid)
            availableTargetFolders = all.filter { $0.id != folder.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func batchRemove(bvids: Set<String>) async -> Int {
        guard !isPerformingBatchAction else { return 0 }
        let targets = items.filter { bvids.contains($0.bvid) && ($0.aid ?? 0) > 0 }
        let aids = targets.compactMap(\.aid).filter { $0 > 0 }
        guard !aids.isEmpty else { return 0 }
        isPerformingBatchAction = true
        defer { isPerformingBatchAction = false }
        do {
            try await BiliAPI.batchDeleteFavoriteMedias(mediaID: folder.id, aids: aids)
            let removedSet = Set(targets.map(\.bvid))
            items.removeAll { removedSet.contains($0.bvid) }
            seenBVIDs.subtract(removedSet)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return aids.count
        } catch {
            errorMessage = error.localizedDescription
            return 0
        }
    }

    func batchCopy(bvids: Set<String>, to targetFolder: FavoriteFolder, mid: Int64) async -> Int {
        guard !isPerformingBatchAction else { return 0 }
        let targets = items.filter { bvids.contains($0.bvid) && ($0.aid ?? 0) > 0 }
        let aids = targets.compactMap(\.aid).filter { $0 > 0 }
        guard !aids.isEmpty else { return 0 }
        isPerformingBatchAction = true
        defer { isPerformingBatchAction = false }
        do {
            try await BiliAPI.copyFavoriteMedias(
                srcMediaID: folder.id,
                dstMediaID: targetFolder.id,
                mid: mid,
                aids: aids
            )
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return aids.count
        } catch {
            errorMessage = error.localizedDescription
            return 0
        }
    }

    func batchMove(bvids: Set<String>, to targetFolder: FavoriteFolder, mid: Int64) async -> Int {
        guard !isPerformingBatchAction else { return 0 }
        let targets = items.filter { bvids.contains($0.bvid) && ($0.aid ?? 0) > 0 }
        let aids = targets.compactMap(\.aid).filter { $0 > 0 }
        guard !aids.isEmpty else { return 0 }
        isPerformingBatchAction = true
        defer { isPerformingBatchAction = false }
        do {
            try await BiliAPI.moveFavoriteMedias(
                srcMediaID: folder.id,
                dstMediaID: targetFolder.id,
                mid: mid,
                aids: aids
            )
            let movedSet = Set(targets.map(\.bvid))
            items.removeAll { movedSet.contains($0.bvid) }
            seenBVIDs.subtract(movedSet)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return aids.count
        } catch {
            errorMessage = error.localizedDescription
            return 0
        }
    }

    func clearError() {
        errorMessage = nil
    }

    func loadIfNeeded() async {
        guard !hasLoadedOnce else { return }
        await loadInitial()
    }

    func loadInitial() async {
        let id = UUID()
        requestID = id
        isLoadingMore = false
        isRefreshing = true
        loadMoreError = nil
        defer {
            if requestID == id { isRefreshing = false }
        }
        state = .loading
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let result = try await fetchPage(folder.id, 1, query)
            guard requestID == id else { return }
            try Task.checkCancellation()
            loadedQuery = query
            items = result.items
            seenBVIDs = Set(result.items.map(\.bvid))
            nextPage = 2
            hasMore = result.hasMore
            hasLoadedOnce = true
            state = .loaded
        } catch {
            guard requestID == id else { return }
            if Task.isCancelled {
                state = hasLoadedOnce ? .loaded : .idle
                return
            }
            state = .failed(error.localizedDescription)
        }
    }

    func refresh() async {
        let id = UUID()
        requestID = id
        isLoadingMore = false
        isRefreshing = true
        loadMoreError = nil
        defer {
            if requestID == id { isRefreshing = false }
        }
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let result = try await fetchPage(folder.id, 1, query)
            guard requestID == id else { return }
            try Task.checkCancellation()
            loadedQuery = query
            items = result.items
            seenBVIDs = Set(result.items.map(\.bvid))
            nextPage = 2
            hasMore = result.hasMore
            hasLoadedOnce = true
            state = .loaded
        } catch {
            guard requestID == id else { return }
            if Task.isCancelled {
                state = hasLoadedOnce ? .loaded : .idle
                return
            }
            if items.isEmpty {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func loadMore() async {
        guard state == .loaded, hasMore, !isRefreshing, !isLoadingMore, !items.isEmpty else { return }
        let id = requestID
        isLoadingMore = true
        loadMoreError = nil
        defer {
            if requestID == id { isLoadingMore = false }
        }

        let query = loadedQuery
        do {
            let result = try await fetchPage(folder.id, nextPage, query)
            guard requestID == id else { return }
            try Task.checkCancellation()
            nextPage += 1
            let fresh = result.items.filter { seenBVIDs.insert($0.bvid).inserted }
            items.append(contentsOf: fresh)
            hasMore = result.hasMore && !fresh.isEmpty
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            loadMoreError = error.localizedDescription
        }
    }
}
