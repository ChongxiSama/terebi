import Foundation
import Observation

enum SearchScope: String, CaseIterable {
    case video = "视频"
    case bangumi = "番剧"
    case mediaFT = "影视"
    case live = "直播"
    case user = "用户"
}

@MainActor
@Observable
final class SearchViewModel {
    var keyword = ""
    private(set) var scope: SearchScope = .video
    private(set) var items: [VideoCard] = []
    private(set) var users: [FollowingUser] = []
    private(set) var bangumis: [BangumiCard] = []
    private(set) var mediaFTs: [BangumiCard] = []
    private(set) var liveRooms: [LiveRoomCard] = []
    private(set) var remoteSuggestions: [String] = []
    private(set) var state: LoadState = .idle
    private(set) var isLoadingMore = false
    private(set) var hasMore = false
    private(set) var loadMoreError: String?
    private(set) var order = "totalrank"
    private(set) var duration = 0
    private(set) var recentKeywords: [String] = []
    private(set) var hotItems: [HotSearchItem] = []
    private(set) var defaultPrompt = "搜索视频、UP 主、番剧或 BV 号"

    var hotKeywords: [String] {
        hotItems.map(\.keyword)
    }

    private var nextPage = 2
    private var seenBVIDs: Set<String> = []
    private var seenUserIDs: Set<Int64> = []
    private var seenBangumiIDs: Set<Int64> = []
    private var seenFTIDs: Set<Int64> = []
    private var seenLiveIDs: Set<Int64> = []
    private var lastQuery = ""
    private var token = 0

    private let recentKey = "search.recentKeywords"
    private var hotLoaded = false

    init() {
        recentKeywords = UserDefaults.standard.stringArray(forKey: recentKey) ?? []
    }

    var trimmedKeyword: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func directTarget() -> BiliLinkTarget? {
        BiliLinkParser.parse(trimmedKeyword)
    }

    func search() async {
        await performSearch(query: trimmedKeyword)
    }

    func setOrder(_ value: String) async {
        guard value != order else { return }
        order = value
        if !lastQuery.isEmpty {
            await performSearch(query: lastQuery)
        }
    }

    func setDuration(_ value: Int) async {
        guard value != duration else { return }
        duration = value
        if !lastQuery.isEmpty {
            await performSearch(query: lastQuery)
        }
    }

    func setScope(_ newScope: SearchScope) async {
        guard newScope != scope else { return }
        scope = newScope
        if !lastQuery.isEmpty {
            await performSearch(query: lastQuery)
        }
    }

    func refreshRemoteSuggestions() async {
        let query = trimmedKeyword
        guard !query.isEmpty else {
            remoteSuggestions = []
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard trimmedKeyword == query, !Task.isCancelled else { return }
        let result = await BiliAPI.searchSuggestions(term: query)
        guard trimmedKeyword == query, !Task.isCancelled else { return }
        remoteSuggestions = result
    }

    func loadHotKeywords() async {
        guard !hotLoaded else { return }
        hotLoaded = true
        async let hotTask = try? BiliAPI.hotSearchItems()
        async let promptTask = BiliAPI.searchDefaultPrompt()
        if let list = await hotTask {
            hotItems = list
        }
        if let prompt = await promptTask {
            defaultPrompt = prompt
        }
    }

    func suggestions(for text: String) -> [String] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var pool = recentKeywords + hotKeywords
        var seen = Set<String>()
        pool = pool.filter { seen.insert($0).inserted }

        guard !query.isEmpty else {
            return Array(pool.prefix(6))
        }
        let merged = remoteSuggestions + pool.filter { $0.localizedCaseInsensitiveContains(query) }
        var dedup = Set<String>()
        return Array(
            merged
                .filter { $0 != query && dedup.insert($0).inserted }
                .prefix(8)
        )
    }

    func search(_ suggestion: String) async {
        keyword = suggestion
        await performSearch(query: suggestion)
    }

    func reset() {
        token += 1
        isLoadingMore = false
        loadMoreError = nil
        items = []
        users = []
        bangumis = []
        mediaFTs = []
        liveRooms = []
        remoteSuggestions = []
        state = .idle
        hasMore = false
        order = "totalrank"
        duration = 0
        lastQuery = ""
        nextPage = 2
        seenBVIDs = []
        seenUserIDs = []
        seenBangumiIDs = []
        seenFTIDs = []
        seenLiveIDs = []
    }

    func clearRecent() {
        recentKeywords = []
        UserDefaults.standard.removeObject(forKey: recentKey)
    }

    private var currentItemsEmpty: Bool {
        switch scope {
        case .video: return items.isEmpty
        case .user: return users.isEmpty
        case .bangumi: return bangumis.isEmpty
        case .mediaFT: return mediaFTs.isEmpty
        case .live: return liveRooms.isEmpty
        }
    }

    func loadMore() async {
        guard state == .loaded, hasMore, !isLoadingMore, !currentItemsEmpty else { return }
        let currentToken = token
        isLoadingMore = true
        loadMoreError = nil
        defer {
            if currentToken == token { isLoadingMore = false }
        }
        do {
            switch scope {
            case .video:
                let result = try await BiliAPI.searchVideos(
                    keyword: lastQuery,
                    page: nextPage,
                    order: order,
                    duration: duration
                )
                guard currentToken == token else { return }
                nextPage += 1
                let fresh = result.items.filter { seenBVIDs.insert($0.bvid).inserted }
                items.append(contentsOf: fresh)
                hasMore = result.hasMore && !fresh.isEmpty

            case .user:
                let result = try await BiliAPI.searchUsersPage(keyword: lastQuery, page: nextPage)
                guard currentToken == token else { return }
                nextPage += 1
                let fresh = result.items.filter { seenUserIDs.insert($0.id).inserted }
                users.append(contentsOf: fresh)
                hasMore = result.hasMore && !fresh.isEmpty

            case .bangumi:
                let result = try await BiliAPI.searchBangumiPage(keyword: lastQuery, page: nextPage)
                guard currentToken == token else { return }
                nextPage += 1
                let fresh = result.items.filter { seenBangumiIDs.insert($0.seasonId).inserted }
                bangumis.append(contentsOf: fresh)
                hasMore = result.hasMore && !fresh.isEmpty

            case .mediaFT:
                let result = try await BiliAPI.searchMediaFTPage(keyword: lastQuery, page: nextPage)
                guard currentToken == token else { return }
                nextPage += 1
                let fresh = result.items.filter { seenFTIDs.insert($0.seasonId).inserted }
                mediaFTs.append(contentsOf: fresh)
                hasMore = result.hasMore && !fresh.isEmpty

            case .live:
                let result = try await BiliAPI.searchLiveRoomsPage(keyword: lastQuery, page: nextPage)
                guard currentToken == token else { return }
                nextPage += 1
                let fresh = result.items.filter { seenLiveIDs.insert($0.roomId).inserted }
                liveRooms.append(contentsOf: fresh)
                hasMore = result.hasMore && !fresh.isEmpty
            }
        } catch {
            guard currentToken == token, !Task.isCancelled else { return }
            loadMoreError = error.localizedDescription
        }
    }

    private func performSearch(query: String) async {
        guard !query.isEmpty else { return }

        token += 1
        let currentToken = token
        isLoadingMore = false
        loadMoreError = nil
        state = .loading
        items = []
        users = []
        bangumis = []
        mediaFTs = []
        liveRooms = []
        hasMore = false
        nextPage = 2
        seenBVIDs = []
        seenUserIDs = []
        seenBangumiIDs = []
        seenFTIDs = []
        seenLiveIDs = []
        lastQuery = query
        saveRecent(query)

        do {
            switch scope {
            case .video:
                let result = try await BiliAPI.searchVideos(
                    keyword: query,
                    page: 1,
                    order: order,
                    duration: duration
                )
                guard currentToken == token else { return }
                items = result.items
                seenBVIDs = Set(result.items.map(\.bvid))
                nextPage = 2
                hasMore = result.hasMore
                state = .loaded

            case .user:
                let result = try await BiliAPI.searchUsersPage(keyword: query, page: 1)
                guard currentToken == token else { return }
                users = result.items
                seenUserIDs = Set(result.items.map(\.id))
                nextPage = 2
                hasMore = result.hasMore
                state = .loaded

            case .bangumi:
                let result = try await BiliAPI.searchBangumiPage(keyword: query, page: 1)
                guard currentToken == token else { return }
                bangumis = result.items
                seenBangumiIDs = Set(result.items.map(\.seasonId))
                nextPage = 2
                hasMore = result.hasMore
                state = .loaded

            case .mediaFT:
                let result = try await BiliAPI.searchMediaFTPage(keyword: query, page: 1)
                guard currentToken == token else { return }
                mediaFTs = result.items
                seenFTIDs = Set(result.items.map(\.seasonId))
                nextPage = 2
                hasMore = result.hasMore
                state = .loaded

            case .live:
                let result = try await BiliAPI.searchLiveRoomsPage(keyword: query, page: 1)
                guard currentToken == token else { return }
                liveRooms = result.items
                seenLiveIDs = Set(result.items.map(\.roomId))
                nextPage = 2
                hasMore = result.hasMore
                state = .loaded
            }
        } catch {
            guard currentToken == token else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private func saveRecent(_ query: String) {
        var list = recentKeywords.filter { $0 != query }
        list.insert(query, at: 0)
        recentKeywords = Array(list.prefix(10))
        UserDefaults.standard.set(recentKeywords, forKey: recentKey)
    }
}
