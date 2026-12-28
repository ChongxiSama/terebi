import SwiftUI

struct HistoryView: View {
    var hidesTabBar: Bool = true

    @Environment(HistoryStore.self) private var history
    @Environment(AuthStore.self) private var auth
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var source: HistorySource = AuthStore.shared.isLoggedIn ? .cloud : .local
    @State private var searchText = ""
    @State private var cloudItems: [AccountHistoryItem] = []
    @State private var cloudSearchItems: [AccountHistoryItem] = []
    @State private var hasPerformedCloudSearch = false
    @State private var isSearchingCloud = false
    @State private var cloudState: LoadState = .idle
    @State private var cloudMax: Int64 = 0
    @State private var cloudViewAt: Int64 = 0
    @State private var cloudHasMore = true
    @State private var isLoadingMore = false
    @State private var showClearConfirm = false
    @State private var showClearCloudConfirm = false
    @State private var errorText: String?
    @State private var loadMoreError: String?
    @State private var cloudSearchPage = 1
    @State private var cloudSearchHasMore = false
    @State private var loadedSessionID: UUID?
    @State private var cloudRequestID = UUID()
    @State private var searchRequestID = UUID()

    private enum HistorySource: String, CaseIterable {
        case cloud = "账号历史"
        case local = "本机记录"
    }

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        Group {
            if source == .local {
                LocalHistoryContent(
                    entries: filteredLocal,
                    totalCount: history.entries.count,
                    searchText: searchText,
                    isRegular: isRegular,
                    onDelete: { history.remove($0) }
                )
            } else {
                CloudHistoryContent(
                    items: filteredCloud,
                    totalCount: cloudItems.count,
                    state: cloudState,
                    searchText: searchText,
                    isSearchingCloud: isSearchingCloud,
                    isLoadingMore: isLoadingMore,
                    hasMore: searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cloudHasMore : cloudSearchHasMore,
                    loadMoreError: loadMoreError,
                    isRegular: isRegular,
                    onDelete: { item in Task { await deleteCloudItem(item) } },
                    onReload: { await reloadVisibleCloud() },
                    onLoadMore: { Task { await loadMoreCloud() } }
                )
            }
        }
        .navigationTitle("观看历史")
        .navigationBarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .searchable(text: $searchText, prompt: "搜索历史记录")
        .toolbar {
            if auth.isLoggedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("历史来源", selection: $source) {
                            ForEach(HistorySource.allCases, id: \.self) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                    } label: {
                        Label(source.rawValue, systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("切换历史来源，当前为\(source.rawValue)")
                }
            }
            if source == .local, !history.entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        showClearConfirm = true
                    }
                }
            } else if source == .cloud, !cloudItems.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        showClearCloudConfirm = true
                    }
                }
            }
        }
        .confirmationDialog("清空本机观看记录？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                history.clear()
            }
        }
        .confirmationDialog("清空账号云端观看历史？", isPresented: $showClearCloudConfirm, titleVisibility: .visible) {
            Button("清空账号历史", role: .destructive) {
                Task {
                    let session = auth.sessionID
                    do {
                        try await BiliAPI.clearAccountHistory()
                        guard auth.sessionID == session else { return }
                        resetCloud(session: session)
                        cloudState = .loaded
                        cloudHasMore = false
                    } catch {
                        guard auth.sessionID == session, !Task.isCancelled else { return }
                        errorText = error.localizedDescription
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .errorAlert($errorText)
        .onChange(of: auth.isLoggedIn) { _, loggedIn in
            source = loggedIn ? .cloud : .local
        }
        .task(id: "\(auth.sessionID)-\(auth.isLoggedIn)-\(source.rawValue)-\(searchText)") {
            if loadedSessionID != auth.sessionID { resetCloud(session: auth.sessionID) }
            cloudRequestID = UUID()
            if cloudState.isLoading { cloudState = cloudItems.isEmpty ? .idle : .loaded }
            searchRequestID = UUID()
            isLoadingMore = false
            guard source == .cloud, auth.isLoggedIn else { return }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            searchRequestID = UUID()
            isLoadingMore = false
            loadMoreError = nil
            cloudSearchItems = []
            cloudSearchHasMore = false
            hasPerformedCloudSearch = false
            isSearchingCloud = false
            if query.isEmpty {
                if cloudState == .idle { await reloadCloud() }
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await searchCloud(query: query, append: false)
        }
        .sensoryFeedback(.selection, trigger: source)
    }

    private var filteredLocal: [HistoryEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return history.entries }
        return history.entries.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.ownerName.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredCloud: [AccountHistoryItem] {
        guard loadedSessionID == auth.sessionID else { return [] }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return cloudItems }
        if hasPerformedCloudSearch {
            return cloudSearchItems
        }
        return cloudItems.filter {
            $0.card.title.localizedCaseInsensitiveContains(q) || $0.card.ownerName.localizedCaseInsensitiveContains(q)
        }
    }

    private func resetCloud(session: UUID) {
        loadedSessionID = session
        cloudRequestID = UUID()
        searchRequestID = UUID()
        cloudItems = []
        cloudSearchItems = []
        cloudState = .idle
        cloudMax = 0
        cloudViewAt = 0
        cloudHasMore = true
        cloudSearchPage = 1
        cloudSearchHasMore = false
        hasPerformedCloudSearch = false
        isSearchingCloud = false
        isLoadingMore = false
        loadMoreError = nil
        errorText = nil
    }

    private func deleteCloudItem(_ item: AccountHistoryItem) async {
        guard let deleteKid = item.deleteKid else { return }
        let session = auth.sessionID
        do {
            try await BiliAPI.deleteAccountHistory(kid: deleteKid)
            guard auth.sessionID == session else { return }
            cloudRequestID = UUID()
            searchRequestID = UUID()
            isLoadingMore = false
            isSearchingCloud = false
            cloudItems.removeAll { $0.id == item.id }
            cloudSearchItems.removeAll { $0.id == item.id }
        } catch {
            guard auth.sessionID == session, !Task.isCancelled else { return }
            errorText = error.localizedDescription
        }
    }

    private func reloadVisibleCloud() async {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            await reloadCloud()
        } else {
            await searchCloud(query: query, append: false)
        }
    }

    private func reloadCloud() async {
        guard auth.isLoggedIn else { return }
        let session = auth.sessionID
        let id = UUID()
        cloudRequestID = id
        cloudState = .loading
        isLoadingMore = false
        loadMoreError = nil
        do {
            let page = try await BiliAPI.accountHistory()
            guard auth.sessionID == session, cloudRequestID == id else { return }
            try Task.checkCancellation()
            var seen = Set<String>()
            cloudItems = page.items.filter { seen.insert($0.id).inserted }
            cloudMax = page.max
            cloudViewAt = page.viewAt
            cloudHasMore = page.hasMore
            cloudState = .loaded
        } catch {
            guard auth.sessionID == session, cloudRequestID == id else { return }
            cloudState = Task.isCancelled ? (cloudItems.isEmpty ? .idle : .loaded) : .failed(error.localizedDescription)
        }
    }

    private func searchCloud(query: String, append: Bool) async {
        guard auth.isLoggedIn else { return }
        if append {
            guard cloudSearchHasMore, !isLoadingMore, !isSearchingCloud else { return }
        } else {
            searchRequestID = UUID()
            cloudSearchItems = []
            cloudSearchHasMore = false
            cloudSearchPage = 1
            hasPerformedCloudSearch = false
            isLoadingMore = false
        }
        let id = searchRequestID
        let session = auth.sessionID
        let nextPage = append ? cloudSearchPage + 1 : 1
        if append { isLoadingMore = true } else { isSearchingCloud = true }
        loadMoreError = nil
        defer {
            if searchRequestID == id {
                isLoadingMore = false
                isSearchingCloud = false
            }
        }
        do {
            let page = try await BiliAPI.searchAccountHistory(keyword: query, page: nextPage)
            guard auth.sessionID == session, searchRequestID == id,
                  searchText.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
            try Task.checkCancellation()
            var seen = Set(cloudSearchItems.map(\.id))
            let fresh = page.items.filter { seen.insert($0.id).inserted }
            guard !append || !fresh.isEmpty || !page.hasMore else {
                throw APIError.server(code: -1, message: "历史分页未推进，请刷新后重试")
            }
            cloudSearchItems.append(contentsOf: fresh)
            cloudSearchPage = nextPage
            cloudSearchHasMore = page.hasMore
            hasPerformedCloudSearch = true
        } catch {
            guard auth.sessionID == session, searchRequestID == id, !Task.isCancelled else { return }
            hasPerformedCloudSearch = true
            loadMoreError = error.localizedDescription
        }
    }

    private func loadMoreCloud() async {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            await searchCloud(query: query, append: true)
            return
        }
        guard auth.isLoggedIn, cloudState == .loaded, cloudHasMore, !isLoadingMore else { return }
        let id = cloudRequestID
        let session = auth.sessionID
        isLoadingMore = true
        loadMoreError = nil
        defer {
            if cloudRequestID == id { isLoadingMore = false }
        }
        do {
            let page = try await BiliAPI.accountHistory(max: cloudMax, viewAt: cloudViewAt)
            guard auth.sessionID == session, cloudRequestID == id else { return }
            try Task.checkCancellation()
            var existing = Set(cloudItems.map(\.id))
            let fresh = page.items.filter { existing.insert($0.id).inserted }
            guard !page.hasMore || page.max != cloudMax || page.viewAt != cloudViewAt else {
                throw APIError.server(code: -1, message: "历史分页未推进，请刷新后重试")
            }
            cloudItems.append(contentsOf: fresh)
            cloudMax = page.max
            cloudViewAt = page.viewAt
            cloudHasMore = page.hasMore
        } catch {
            guard auth.sessionID == session, cloudRequestID == id, !Task.isCancelled else { return }
            loadMoreError = error.localizedDescription
        }
    }
}

private struct LocalHistoryContent: View {
    let entries: [HistoryEntry]
    let totalCount: Int
    let searchText: String
    let isRegular: Bool
    let onDelete: (HistoryEntry) -> Void

    var body: some View {
        if totalCount == 0 {
            ContentUnavailableView {
                Label("还没有观看记录", systemImage: "clock")
            } description: {
                Text("看过的视频会出现在这里")
            }
        } else if entries.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else if isRegular {
            ScrollView {
                LazyVGrid(columns: AppMetrics.videoGridColumns(isRegular: true), spacing: 20) {
                    ForEach(entries) { entry in
                        VideoLink(video: entry.card) {
                            HistoryGridCard(
                                title: entry.title,
                                coverURL: entry.coverURL,
                                ownerName: entry.ownerName,
                                duration: entry.duration,
                                progress: entry.progress,
                                isFinished: entry.isFinished,
                                updatedAt: entry.updatedAt
                            )
                        }
                        .buttonStyle(CardPressButtonStyle())
                        .contextMenu {
                            Button(role: .destructive) {
                                onDelete(entry)
                            } label: {
                                Label("删除记录", systemImage: "trash")
                            }
                        } preview: {
                            VideoContextPreview(video: entry.card)
                        }
                    }
                }
                .padding(.horizontal, AppMetrics.regularPageMargin)
                .padding(.vertical, 12)
            }
        } else {
            List {
                ForEach(entries) { entry in
                    VideoLink(video: entry.card) {
                        HistoryRow(
                            title: entry.title,
                            coverURL: entry.coverURL,
                            ownerName: entry.ownerName,
                            duration: entry.duration,
                            progress: entry.progress,
                            isFinished: entry.isFinished,
                            updatedAt: entry.updatedAt
                        )
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { indexSet in
                    let removed = indexSet.map { entries[$0] }
                    removed.forEach(onDelete)
                }
            }
            .listStyle(.plain)
        }
    }
}

private struct CloudHistoryContent: View {
    let items: [AccountHistoryItem]
    let totalCount: Int
    let state: LoadState
    let searchText: String
    let isSearchingCloud: Bool
    let isLoadingMore: Bool
    let hasMore: Bool
    let loadMoreError: String?
    let isRegular: Bool
    let onDelete: (AccountHistoryItem) -> Void
    let onReload: () async -> Void
    let onLoadMore: () -> Void

    var body: some View {
        if let loadMoreError, items.isEmpty {
            ErrorStateView(message: loadMoreError, retry: onReload)
        } else if isSearchingCloud && items.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if case .failed(let msg) = state, totalCount == 0, searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ErrorStateView(message: msg, retry: onReload)
        } else if totalCount == 0, searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if state == .idle || state.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("暂无账号历史", systemImage: "clock")
            }
        } else if items.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else if isRegular {
            ScrollView {
                LazyVGrid(columns: AppMetrics.videoGridColumns(isRegular: true), spacing: 20) {
                    ForEach(items) { item in
                        VideoLink(video: item.card) {
                            HistoryGridCard(
                                title: item.card.title,
                                coverURL: item.card.coverURL,
                                ownerName: item.card.ownerName,
                                duration: item.card.duration,
                                progress: item.progress,
                                isFinished: item.progress < 0 || (item.card.duration > 0 && item.progress >= Double(item.card.duration - 5)),
                                updatedAt: item.viewAt
                            )
                        }
                        .buttonStyle(CardPressButtonStyle())
                        .contextMenu {
                            if item.deleteKid != nil {
                                Button(role: .destructive) {
                                    onDelete(item)
                                } label: {
                                    Label("删除记录", systemImage: "trash")
                                }
                            }
                        } preview: {
                            VideoContextPreview(video: item.card)
                        }
                        .onAppear {
                            if item.id == items.last?.id, loadMoreError == nil, hasMore {
                                onLoadMore()
                            }
                        }
                    }
                }
                .padding(.horizontal, AppMetrics.regularPageMargin)
                .padding(.vertical, 12)

                LibraryPaginationFooter(isLoading: isLoadingMore, error: loadMoreError, hasMore: hasMore, onLoadMore: onLoadMore)
            }
            .refreshable { await onReload() }
        } else {
            List {
                ForEach(items) { item in
                    VideoLink(video: item.card) {
                        HistoryRow(
                            title: item.card.title,
                            coverURL: item.card.coverURL,
                            ownerName: item.card.ownerName,
                            duration: item.card.duration,
                            progress: item.progress,
                            isFinished: item.progress < 0 || (item.card.duration > 0 && item.progress >= Double(item.card.duration - 5)),
                            updatedAt: item.viewAt
                        )
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        if item.deleteKid != nil {
                            Button("删除", role: .destructive) {
                                onDelete(item)
                            }
                        }
                    }
                    .onAppear {
                        if item.id == items.last?.id, loadMoreError == nil, hasMore {
                            onLoadMore()
                        }
                    }
                }

                LibraryPaginationFooter(isLoading: isLoadingMore, error: loadMoreError, hasMore: hasMore, onLoadMore: onLoadMore)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .refreshable { await onReload() }
        }
    }
}

private struct HistoryGridCard: View {
    let title: String
    let coverURL: URL?
    let ownerName: String
    let duration: Int
    let progress: Double
    let isFinished: Bool
    let updatedAt: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VideoCover(url: coverURL, duration: duration, cornerRadius: AppMetrics.mediaRadius)
                .overlay(alignment: .bottom) {
                    if duration > 0, (isFinished || progress > 0) {
                        let value = isFinished ? Double(duration) : min(progress, Double(duration))
                        ProgressView(value: value, total: Double(duration))
                            .tint(.biliPinkText)
                            .scaleEffect(y: 0.7, anchor: .bottom)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: AppMetrics.mediaRadius, style: .continuous))

            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.primary)

            HStack(spacing: 4) {
                Text(isFinished ? "已看完" : Formatters.duration(Int(max(0, progress))))
                    .fixedSize()
                    .layoutPriority(1)
                if !ownerName.isEmpty {
                    Text("·")
                        .fixedSize()
                    Text(ownerName)
                        .lineLimit(1)
                }
                Text("·")
                    .fixedSize()
                Text(Formatters.relativeDate(updatedAt))
                    .fixedSize()
                    .layoutPriority(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .contentShape(RoundedRectangle(cornerRadius: AppMetrics.mediaRadius, style: .continuous))
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
    }
}

private struct HistoryRow: View {
    let title: String
    let coverURL: URL?
    let ownerName: String
    let duration: Int
    let progress: Double
    let isFinished: Bool
    let updatedAt: Date

    @ScaledMetric(relativeTo: .subheadline) private var thumbWidth: CGFloat = 120

    private var thumbHeight: CGFloat { thumbWidth * 68 / 120 }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Color.clear
                .frame(width: thumbWidth, height: thumbHeight)
                .overlay {
                    RemoteImage(url: coverURL, targetPixelWidth: 320)
                }
                .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
                .overlay(alignment: .bottomTrailing) {
                    if duration > 0 {
                        DurationBadge(seconds: duration)
                            .padding(4)
                    }
                }

            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                if duration > 0, (isFinished || progress > 0) {
                    let value = isFinished ? Double(duration) : min(progress, Double(duration))
                    ProgressView(value: value, total: Double(duration))
                        .tint(.biliPinkText)
                }

                HStack(spacing: 4) {
                    Text(isFinished ? "已看完" : Formatters.duration(Int(max(0, progress))))
                        .fixedSize()
                        .layoutPriority(1)
                    if !ownerName.isEmpty {
                        Text("·")
                            .fixedSize()
                        Text(ownerName)
                            .lineLimit(1)
                    }
                    Text("·")
                        .fixedSize()
                    Text(Formatters.relativeDate(updatedAt))
                        .fixedSize()
                        .layoutPriority(1)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: thumbHeight, alignment: .topLeading)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}
