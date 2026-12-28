import Foundation
import Observation

struct DislikeUndoState: Equatable, Identifiable {
    let id: UUID
    let video: VideoCard
    let index: Int
    let reasonID: Int
    let message: String
}

@MainActor
@Observable
final class HomeViewModel {
    private(set) var items: [VideoCard] = []
    private(set) var state: LoadState = .idle
    private(set) var isLoadingMore = false
    private(set) var hasMore = true
    private(set) var loadMoreError: String?
    private(set) var feedMode: RecommendFeedMode
    private(set) var undoState: DislikeUndoState?
    private(set) var feedMutationTick = 0

    @ObservationIgnored private var nextFreshIdx = 1
    @ObservationIgnored private var appNextIdx: Int64 = 0
    @ObservationIgnored private var seenBVIDs: Set<String> = []
    @ObservationIgnored private var hasLoadedOnce = false
    @ObservationIgnored private var undoDismissTask: Task<Void, Never>?
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private let fetchWeb: (Int) async throws -> [VideoCard]
    @ObservationIgnored private let fetchApp: (Int64, Bool) async throws -> (items: [VideoCard], nextIdx: Int64)

    init(
        feedMode: RecommendFeedMode = PlayerSettings.recommendFeedMode,
        fetchWeb: @escaping (Int) async throws -> [VideoCard] = { try await BiliAPI.recommend(freshIdx: $0) },
        fetchApp: @escaping (Int64, Bool) async throws -> (items: [VideoCard], nextIdx: Int64) = {
            try await BiliAPI.appRecommend(idx: $0, pull: $1)
        }
    ) {
        self.feedMode = feedMode
        self.fetchWeb = fetchWeb
        self.fetchApp = fetchApp
    }

    func loadIfNeeded() async {
        let preferred = PlayerSettings.recommendFeedMode
        if preferred != feedMode {
            await setFeedMode(preferred)
            return
        }
        guard !hasLoadedOnce else { return }
        await loadInitial()
    }

    func setFeedMode(_ mode: RecommendFeedMode) async {
        guard mode != feedMode || !hasLoadedOnce else { return }
        flushPendingDislike()
        feedMode = mode
        hasLoadedOnce = false
        nextFreshIdx = 1
        appNextIdx = 0
        seenBVIDs = []
        items = []
        hasMore = true
        loadMoreError = nil
        await loadInitial()
    }

    func loadInitial() async {
        await loadFirstPage(showLoading: true)
    }

    func refresh() async {
        await loadFirstPage(showLoading: false)
    }

    private func loadFirstPage(showLoading: Bool) async {
        let id = UUID()
        requestID = id
        isRefreshing = true
        isLoadingMore = false
        if showLoading { state = .loading }
        loadMoreError = nil
        defer {
            if requestID == id { isRefreshing = false }
        }
        do {
            let page = try await fetchFirstPage(mode: feedMode)
            guard requestID == id else { return }
            try Task.checkCancellation()
            var seen = Set<String>()
            let cards = filterBlocked(page.items).filter { seen.insert($0.bvid).inserted }
            if !showLoading, cards.isEmpty, !page.items.isEmpty { return }
            items = cards
            seenBVIDs = seen
            nextFreshIdx = 1
            appNextIdx = page.nextIdx
            hasMore = true
            hasLoadedOnce = true
            state = .loaded
        } catch {
            guard requestID == id else { return }
            if Task.isCancelled {
                state = hasLoadedOnce ? .loaded : .idle
            } else if showLoading || items.isEmpty {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func shouldPrefetch(item: VideoCard) -> Bool {
        guard state == .loaded, hasMore, !isRefreshing, !isLoadingMore, loadMoreError == nil else { return false }
        let thresholdIndex = max(0, items.count - 4)
        return items.indices.contains(thresholdIndex) && items[thresholdIndex].id == item.id
    }

    func loadMore() async {
        guard state == .loaded, hasMore, !isRefreshing, !isLoadingMore, !items.isEmpty else { return }
        isLoadingMore = true
        loadMoreError = nil
        let id = requestID
        let mode = feedMode
        defer {
            if requestID == id { isLoadingMore = false }
        }

        for _ in 0..<2 {
            do {
                let cards: [VideoCard]
                switch mode {
                case .web:
                    cards = try await fetchWeb(nextFreshIdx)
                    guard requestID == id else { return }
                    try Task.checkCancellation()
                    nextFreshIdx += 1
                case .app:
                    let page = try await fetchApp(appNextIdx, false)
                    guard requestID == id else { return }
                    try Task.checkCancellation()
                    appNextIdx = page.nextIdx
                    cards = page.items
                }
                let fresh = filterBlocked(cards).filter { seenBVIDs.insert($0.bvid).inserted }
                if fresh.isEmpty {
                    continue
                }
                items.append(contentsOf: fresh)
                return
            } catch {
                guard requestID == id, !Task.isCancelled else { return }
                loadMoreError = error.localizedDescription
                return
            }
        }
        hasMore = false
    }

    func dislikeVideo(_ video: VideoCard, reasonID: Int = 1) {
        if let previous = undoState {
            undoDismissTask?.cancel()
            undoDismissTask = nil
            undoState = nil
            reportDislikeInBackground(card: previous.video, reasonID: previous.reasonID)
        }

        guard let index = items.firstIndex(where: { $0.id == video.id }) else { return }
        items.remove(at: index)
        feedMutationTick += 1

        let token = UUID()
        let state = DislikeUndoState(
            id: token,
            video: video,
            index: index,
            reasonID: reasonID,
            message: "已从本次推荐中移除"
        )
        undoState = state
        undoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.undoState?.id == token else { return }
            self.undoState = nil
            self.undoDismissTask = nil
            self.reportDislikeInBackground(card: video, reasonID: reasonID)
        }
    }

    func undoDislike() {
        undoDismissTask?.cancel()
        undoDismissTask = nil
        guard let state = undoState else { return }
        undoState = nil
        guard !items.contains(where: { $0.id == state.video.id }) else { return }
        let targetIndex = min(max(0, state.index), items.count)
        items.insert(state.video, at: targetIndex)
        feedMutationTick += 1
    }

    func flushPendingDislike() {
        undoDismissTask?.cancel()
        undoDismissTask = nil
        guard let pending = undoState else { return }
        undoState = nil
        reportDislikeInBackground(card: pending.video, reasonID: pending.reasonID)
    }

    func muteAuthor(_ video: VideoCard) async {
        var resolvedMid = video.ownerMid
        var resolvedName = video.ownerName
        var resolvedFace: String?

        if resolvedMid == nil || (resolvedMid ?? 0) <= 0 {
            if let detail = try? await BiliAPI.detail(bvid: video.bvid) {
                resolvedMid = detail.owner?.mid
                if resolvedName.isEmpty {
                    resolvedName = detail.owner?.name ?? ""
                }
                resolvedFace = detail.owner?.face
            }
        }

        if let mid = resolvedMid, mid > 0 {
            BlocklistStore.shared.muteAuthor(mid: mid, name: resolvedName, face: resolvedFace)
            items.removeAll { $0.ownerMid == mid || $0.id == video.id }
            feedMutationTick += 1
        } else {
            let ownerName = video.ownerName
            items.removeAll { card in
                card.id == video.id || (!ownerName.isEmpty && card.ownerName == ownerName)
            }
            feedMutationTick += 1
        }
    }

    func blockAuthor(_ video: VideoCard) async throws -> String {
        var resolvedMid = video.ownerMid
        var resolvedName = video.ownerName
        var resolvedFace: String?

        if resolvedMid == nil || (resolvedMid ?? 0) <= 0 {
            let detail = try await BiliAPI.detail(bvid: video.bvid)
            resolvedMid = detail.owner?.mid
            if resolvedName.isEmpty {
                resolvedName = detail.owner?.name ?? ""
            }
            resolvedFace = detail.owner?.face
        }

        guard let mid = resolvedMid, mid > 0 else {
            throw APIError.server(code: -400, message: "无法获取该 UP 主信息")
        }

        try await BlocklistStore.shared.block(mid: mid, name: resolvedName, face: resolvedFace)
        items.removeAll { $0.ownerMid == mid || $0.id == video.id }
        feedMutationTick += 1
        return resolvedName.isEmpty ? "UID \(mid)" : resolvedName
    }

    func pruneBlockedItems() {
        let store = BlocklistStore.shared
        let filtered = items.filter { card in
            guard let mid = card.ownerMid, mid > 0 else { return true }
            return !store.isMutedOrBlocked(mid)
        }
        if filtered.count != items.count {
            items = filtered
            feedMutationTick += 1
        }
    }

    private func filterBlocked(_ cards: [VideoCard]) -> [VideoCard] {
        let store = BlocklistStore.shared
        return cards.filter { card in
            guard let mid = card.ownerMid, mid > 0 else { return true }
            return !store.isMutedOrBlocked(mid)
        }
    }

    private func reportDislikeInBackground(card: VideoCard, reasonID: Int) {
        Task {
            await BiliAPI.dislikeRecommend(card: card, reasonID: reasonID)
        }
    }

    private func fetchFirstPage(mode: RecommendFeedMode) async throws -> (items: [VideoCard], nextIdx: Int64) {
        switch mode {
        case .web:
            return (try await fetchWeb(0), 0)
        case .app:
            return try await fetchApp(0, true)
        }
    }
}

@MainActor
@Observable
final class RankingViewModel {
    private(set) var items: [VideoCard] = []
    private(set) var state: LoadState = .idle

    private var hasLoadedOnce = false

    func loadIfNeeded() async {
        guard !hasLoadedOnce else { return }
        state = .loading
        do {
            items = try await BiliAPI.ranking()
            hasLoadedOnce = true
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func refresh() async {
        do {
            items = try await BiliAPI.ranking()
            hasLoadedOnce = true
            state = .loaded
        } catch {
            if items.isEmpty {
                state = .failed(error.localizedDescription)
            }
        }
    }
}

enum PopularMode: String, CaseIterable, Identifiable {
    case hot
    case ranking

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hot: return "热门"
        case .ranking: return "排行榜"
        }
    }
}

@MainActor
@Observable
final class PopularViewModel {
    private(set) var items: [VideoCard] = []
    private(set) var state: LoadState = .idle
    private(set) var isLoadingMore = false
    private(set) var hasMore = true
    private(set) var loadMoreError: String?

    private var nextPage = 1
    private var seenBVIDs: Set<String> = []
    private var hasLoadedOnce = false
    private var requestID = UUID()
    private var isRefreshing = false

    func loadIfNeeded() async {
        guard !hasLoadedOnce else { return }
        await loadInitial()
    }

    func loadInitial() async {
        let id = UUID()
        requestID = id
        isLoadingMore = false
        isRefreshing = true
        defer {
            if requestID == id { isRefreshing = false }
        }
        state = .loading
        loadMoreError = nil
        do {
            let result = try await BiliAPI.popular(page: 1)
            guard requestID == id else { return }
            try Task.checkCancellation()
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
        defer {
            if requestID == id { isRefreshing = false }
        }
        loadMoreError = nil
        do {
            let result = try await BiliAPI.popular(page: 1)
            guard requestID == id else { return }
            try Task.checkCancellation()
            guard !result.items.isEmpty else { return }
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

        do {
            let result = try await BiliAPI.popular(page: nextPage)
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
