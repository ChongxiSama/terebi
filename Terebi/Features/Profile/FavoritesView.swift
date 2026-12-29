import SwiftUI

struct FavoritesView: View {
    let hidesTabBar: Bool

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var viewModel: FavoritesViewModel
    @State private var tab: FavTab = .created
    @State private var showCreate = false
    @State private var showDelete = false
    @State private var draftTitle = ""
    @State private var editTarget: FavoriteFolder?
    @State private var deleteTarget: FavoriteFolder?
    @State private var presentedError: String?

    fileprivate enum FavTab: String, CaseIterable {
        case created = "自建"
        case collected = "订阅"
    }

    init(mid: Int64, hidesTabBar: Bool = true) {
        self.hidesTabBar = hidesTabBar
        _viewModel = State(initialValue: FavoritesViewModel(mid: mid))
    }

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        Group {
            if tab == .created {
                CreatedFoldersList(
                    viewModel: viewModel,
                    isRegular: isRegular,
                    onRequestCreate: beginCreate,
                    onRequestEdit: beginEdit,
                    onRequestDelete: beginDelete
                )
            } else {
                CollectedFoldersList(
                    viewModel: viewModel,
                    isRegular: isRegular
                )
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .top, spacing: 0) {
            HStack {
                Picker("收藏类型", selection: $tab) {
                    ForEach(FavTab.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: isRegular ? 320 : .infinity)

                if isRegular {
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
            .padding(.vertical, 8)
        }
        .navigationTitle("我的收藏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            if tab == .created {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: beginCreate) {
                        Image(systemName: "folder.badge.plus")
                    }
                    .accessibilityLabel("新建收藏夹")
                }
            }
        }
        .task(id: tab) {
            if tab == .created {
                await viewModel.load()
            } else {
                await viewModel.loadCollectedIfNeeded()
            }
        }
        .onChange(of: viewModel.errorMessage) { _, message in
            if let message {
                presentedError = message
            }
        }
        .onChange(of: presentedError) { _, message in
            if message == nil {
                viewModel.clearError()
            }
        }
        .alert("新建收藏夹", isPresented: $showCreate) {
            TextField("收藏夹名称", text: $draftTitle)
            Button("创建") {
                let title = draftTitle
                Task { await viewModel.createFolder(title: title) }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: $editTarget) { target in
            FavoriteFolderEditSheet(
                initialTitle: target.title,
                initialIsPrivate: target.isPrivate
            ) { title, intro, isPrivate in
                await viewModel.editFolder(
                    folder: target,
                    title: title,
                    intro: intro,
                    isPrivate: isPrivate
                )
            }
        }
        .alert("删除收藏夹", isPresented: $showDelete) {
            Button("删除", role: .destructive) {
                if let target = deleteTarget {
                    deleteTarget = nil
                    Task { await viewModel.delete(folder: target) }
                }
            }
            Button("取消", role: .cancel) {
                deleteTarget = nil
            }
        } message: {
            Text("将删除这个收藏夹及其中的收藏记录，此操作无法撤销。")
        }
        .errorAlert($presentedError)
    }

    private func beginCreate() {
        draftTitle = ""
        showCreate = true
    }

    private func beginEdit(_ folder: FavoriteFolder) {
        editTarget = folder
    }

    private func beginDelete(_ folder: FavoriteFolder) {
        deleteTarget = folder
        showDelete = true
    }
}

private struct CreatedFoldersList: View {
    let viewModel: FavoritesViewModel
    let isRegular: Bool
    let onRequestCreate: () -> Void
    let onRequestEdit: (FavoriteFolder) -> Void
    let onRequestDelete: (FavoriteFolder) -> Void

    var body: some View {
        if viewModel.state == .idle || viewModel.state.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = viewModel.state.errorMessage {
            ErrorStateView(systemImage: "exclamationmark.triangle", message: message) {
                await viewModel.load()
            }
        } else if viewModel.folders.isEmpty {
            ContentUnavailableView {
                Label("还没有收藏夹", systemImage: "star")
            } actions: {
                Button("新建收藏夹", action: onRequestCreate)
                    .buttonStyle(.borderedProminent)
            }
        } else if isRegular {
            ScrollView {
                LazyVGrid(columns: AppMetrics.userGridColumns(isRegular: true), spacing: 14) {
                    ForEach(viewModel.folders) { folder in
                        NavigationLink {
                            FavoriteDetailView(folder: folder)
                        } label: {
                            FavoriteFolderRowLabel(folder: folder)
                                .padding(14)
                                .background(
                                    Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous)
                                )
                                .hairlineBorder(cornerRadius: AppMetrics.cardRadius)
                                .hoverEffect(.highlight)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                onRequestEdit(folder)
                            } label: {
                                Label("编辑收藏夹", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                onRequestDelete(folder)
                            } label: {
                                Label("删除收藏夹", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(AppMetrics.regularPageMargin)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .refreshable { await viewModel.reload() }
        } else {
            List(viewModel.folders) { folder in
                NavigationLink {
                    FavoriteDetailView(folder: folder)
                } label: {
                    FavoriteFolderRowLabel(folder: folder)
                }
                .contextMenu {
                    Button {
                        onRequestEdit(folder)
                    } label: {
                        Label("编辑收藏夹", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        onRequestDelete(folder)
                    } label: {
                        Label("删除收藏夹", systemImage: "trash")
                    }
                }
            }
            .refreshable { await viewModel.reload() }
        }
    }
}

private struct CollectedFoldersList: View {
    let viewModel: FavoritesViewModel
    let isRegular: Bool

    var body: some View {
        if viewModel.collectedState == .idle || viewModel.collectedState.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = viewModel.collectedState.errorMessage {
            ErrorStateView(systemImage: "exclamationmark.triangle", message: message) {
                await viewModel.reloadCollected()
            }
        } else if viewModel.collected.isEmpty {
            ContentUnavailableView("还没有订阅的收藏夹或合集", systemImage: "square.stack.3d.up")
        } else if isRegular {
            ScrollView {
                LazyVGrid(columns: AppMetrics.userGridColumns(isRegular: true), spacing: 14) {
                    ForEach(viewModel.collected) { item in
                        NavigationLink {
                            CollectedDetailView(item: item)
                        } label: {
                            CollectedFolderRowLabel(item: item)
                                .padding(14)
                                .background(
                                    Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous)
                                )
                                .hairlineBorder(cornerRadius: AppMetrics.cardRadius)
                                .hoverEffect(.highlight)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if item.id == viewModel.collected.last?.id, viewModel.collectedLoadMoreError == nil {
                                Task { await viewModel.loadMoreCollected() }
                            }
                        }
                    }
                }
                .padding(AppMetrics.regularPageMargin)
                LibraryPaginationFooter(isLoading: viewModel.isLoadingMoreCollected, error: viewModel.collectedLoadMoreError, hasMore: viewModel.collectedHasMore) {
                    Task { await viewModel.loadMoreCollected() }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .refreshable { await viewModel.reloadCollected() }
        } else {
            List {
                ForEach(viewModel.collected) { item in
                    NavigationLink {
                        CollectedDetailView(item: item)
                    } label: {
                        CollectedFolderRowLabel(item: item)
                    }
                }
                LibraryPaginationFooter(isLoading: viewModel.isLoadingMoreCollected, error: viewModel.collectedLoadMoreError, hasMore: viewModel.collectedHasMore) {
                    Task { await viewModel.loadMoreCollected() }
                }
            }
            .refreshable { await viewModel.reloadCollected() }
        }
    }
}

private struct FavoriteFolderEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (String, String?, Bool) async -> String?

    @State private var draftTitle: String
    @State private var draftIntro = ""
    @State private var draftIsPrivate: Bool
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(
        initialTitle: String,
        initialIsPrivate: Bool,
        onSave: @escaping (String, String?, Bool) async -> String?
    ) {
        _draftTitle = State(initialValue: initialTitle)
        _draftIsPrivate = State(initialValue: initialIsPrivate)
        self.onSave = onSave
    }

    private var trimmedTitle: String {
        draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("收藏夹名称", text: $draftTitle)
                        .disabled(isSaving)
                } header: {
                    Text("标题")
                } footer: {
                    if trimmedTitle.isEmpty {
                        Text("收藏夹名称不能为空")
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    TextField("收藏夹简介（可选）", text: $draftIntro, axis: .vertical)
                        .lineLimit(3...6)
                        .disabled(isSaving)
                } header: {
                    Text("简介")
                } footer: {
                    Text("留空将保持原有简介不变")
                }

                Section {
                    Toggle("仅自己可见", isOn: $draftIsPrivate)
                        .disabled(isSaving)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("编辑收藏夹")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSaving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        if isSaving {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("保存")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(trimmedTitle.isEmpty || isSaving)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        let title = trimmedTitle
        guard !title.isEmpty, !isSaving else {
            errorMessage = "收藏夹名称不能为空"
            return
        }
        let trimmedIntro = draftIntro.trimmingCharacters(in: .whitespacesAndNewlines)
        let intro = trimmedIntro.isEmpty ? nil : trimmedIntro
        let isPrivate = draftIsPrivate
        isSaving = true
        errorMessage = nil
        Task {
            let error = await onSave(title, intro, isPrivate)
            if let error {
                errorMessage = error
                isSaving = false
            } else {
                dismiss()
            }
        }
    }
}

private struct FavoriteFolderRowLabel: View {
    let folder: FavoriteFolder

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .foregroundStyle(Color.biliPinkText)
            Text(folder.title)
                .foregroundStyle(.primary)
                .lineLimit(1)
            if folder.isPrivate {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            Text("\(folder.mediaCount)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

private struct CollectedFolderRowLabel: View {
    let item: CollectedFolder

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.isSeason ? "square.stack.3d.up.fill" : "folder.fill")
                .foregroundStyle(Color.biliPinkText)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !item.ownerName.isEmpty {
                    Text(item.ownerName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text("\(item.mediaCount)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

struct CollectedDetailView: View {
    let item: CollectedFolder
    var hidesTabBar: Bool = true
    var onPlayAll: (([VideoCard], Bool) -> Void)? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(PlayerPresentationRouter.self) private var playerRouter: PlayerPresentationRouter?
    @State private var items: [VideoCard] = []
    @State private var state: LoadState = .idle
    @State private var page = 1
    @State private var hasMore = true
    @State private var isLoadingMore = false
    @State private var loadMoreError: String?
    @State private var presentedError: String?
    @State private var isPreparingQueue = false
    @State private var playAllTask: Task<Void, Never>?
    @State private var requestID = UUID()

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        Group {
            if case .failed(let msg) = state, items.isEmpty {
                ErrorStateView(message: msg) { await load() }
            } else if items.isEmpty {
                if state == .loaded {
                    ContentUnavailableView("暂无内容", systemImage: "square.stack")
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: AppMetrics.videoGridColumns(isRegular: isRegular),
                        spacing: isRegular ? 20 : 18
                    ) {
                        ForEach(items) { video in
                            VideoLink(video: video) {
                                GridVideoCard(video: video)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if let shareURL = URL(string: "https://www.bilibili.com/video/\(video.bvid)") {
                                    ShareLink(item: "\(video.title) - \(shareURL.absoluteString)") {
                                        Label("分享视频", systemImage: "square.and.arrow.up")
                                    }
                                }
                            } preview: {
                                VideoContextPreview(video: video)
                            }
                        }
                    }
                    .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                    .padding(.top, 12)
                    .padding(.bottom, 24)

                    if let loadMoreError {
                        LibraryPaginationFooter(isLoading: false, error: loadMoreError, hasMore: hasMore) {
                            Task { await loadMore() }
                        }
                    } else if isLoadingMore {
                        ProgressView()
                            .padding(.vertical, 16)
                    } else if hasMore {
                        Color.clear
                            .frame(height: 1)
                            .onAppear {
                                Task { await loadMore() }
                            }
                    }
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isPreparingQueue {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        playAllTask?.cancel()
                    } label: {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("取消加载")
                        }
                    }
                }
            }
            if !items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            playAll(reversed: false)
                        } label: {
                            Label("正序播放全部", systemImage: "play.fill")
                        }
                        Button {
                            playAll(reversed: true)
                        } label: {
                            Label("倒序播放全部", systemImage: "arrow.up.arrow.down")
                        }
                    } label: {
                        Image(systemName: "play.circle")
                    }
                    .accessibilityLabel("播放全部")
                }
            }
        }
        .task {
            if state == .idle { await load() }
        }
        .onDisappear { playAllTask?.cancel() }
        .errorAlert($presentedError)
    }

    private func playAll(reversed: Bool) {
        guard !isPreparingQueue else { return }
        isPreparingQueue = true
        playAllTask = Task {
            defer {
                isPreparingQueue = false
                playAllTask = nil
            }
            do {
                let videos = try await allVideosForPlayback()
                try Task.checkCancellation()
                guard !videos.isEmpty else { throw APIError.emptyData }
                if let onPlayAll {
                    onPlayAll(videos, reversed)
                    return
                }
                if let first = PlaybackQueue.shared.start(videos: videos, title: item.title, reversed: reversed) {
                    playerRouter?.present(video: first, sourceID: "collected-playAll-\(first.bvid)")
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                presentedError = error.localizedDescription
            }
        }
    }

    private func allVideosForPlayback() async throws -> [VideoCard] {
        let session = AuthStore.shared.sessionID
        var videos: [VideoCard] = []
        var seen = Set<String>()
        var next = 1
        while true {
            try Task.checkCancellation()
            let result = item.isSeason
                ? try await BiliAPI.collectedSeasonMedias(seasonID: item.id, page: next)
                : try await BiliAPI.favoriteMedias(mediaID: item.id, page: next)
            guard AuthStore.shared.sessionID == session else { throw CancellationError() }
            try Task.checkCancellation()
            let fresh = result.items.filter { seen.insert($0.bvid).inserted }
            videos.append(contentsOf: fresh)
            if !result.hasMore { return videos }
            guard !fresh.isEmpty else {
                throw APIError.server(code: -1, message: "列表分页未推进，请刷新后重试")
            }
            next += 1
        }
    }

    private func load() async {
        let id = UUID()
        requestID = id
        isLoadingMore = false
        loadMoreError = nil
        state = .loading
        page = 1
        do {
            let result = item.isSeason
                ? try await BiliAPI.collectedSeasonMedias(seasonID: item.id, page: 1)
                : try await BiliAPI.favoriteMedias(mediaID: item.id, page: 1)
            guard requestID == id else { return }
            try Task.checkCancellation()
            items = result.items
            hasMore = result.hasMore
            state = .loaded
        } catch {
            guard requestID == id else { return }
            if Task.isCancelled { state = .idle; return }
            state = .failed(error.localizedDescription)
        }
    }

    private func loadMore() async {
        guard state == .loaded, hasMore, !isLoadingMore else { return }
        let id = requestID
        isLoadingMore = true
        loadMoreError = nil
        defer {
            if requestID == id { isLoadingMore = false }
        }
        let next = page + 1
        do {
            let result = item.isSeason
                ? try await BiliAPI.collectedSeasonMedias(seasonID: item.id, page: next)
                : try await BiliAPI.favoriteMedias(mediaID: item.id, page: next)
            guard requestID == id else { return }
            try Task.checkCancellation()
            var seen = Set(items.map(\.bvid))
            let fresh = result.items.filter { seen.insert($0.bvid).inserted }
            guard !fresh.isEmpty || !result.hasMore else {
                throw APIError.server(code: -1, message: "列表分页未推进，请刷新后重试")
            }
            items.append(contentsOf: fresh)
            page = next
            hasMore = result.hasMore
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            loadMoreError = error.localizedDescription
        }
    }
}

private enum FavoriteTransferMode: String, Equatable {
    case copy
    case move

    var title: String {
        switch self {
        case .copy: return "复制到收藏夹"
        case .move: return "移动到收藏夹"
        }
    }

    var verb: String {
        switch self {
        case .copy: return "复制"
        case .move: return "移动"
        }
    }
}

private struct FavoriteTransferRequest: Identifiable, Equatable {
    let id = UUID()
    let mode: FavoriteTransferMode
    let bvids: Set<String>
}

struct FavoriteDetailView: View {
    let hidesTabBar: Bool
    let allowsRemove: Bool
    var onPlayAll: (([VideoCard], Bool) -> Void)? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(AuthStore.self) private var auth
    @Environment(PlayerPresentationRouter.self) private var playerRouter: PlayerPresentationRouter?
    @State private var viewModel: FavoriteDetailViewModel
    @State private var presentedError: String?
    @State private var isPreparingQueue = false
    @State private var playAllTask: Task<Void, Never>?
    @State private var toastMessage: String?
    @State private var isSelecting = false
    @State private var selectedBVIDs: Set<String> = []
    @State private var showBatchDeleteConfirm = false
    @State private var transferRequest: FavoriteTransferRequest?

    init(
        folder: FavoriteFolder,
        hidesTabBar: Bool = true,
        allowsRemove: Bool = true,
        onPlayAll: (([VideoCard], Bool) -> Void)? = nil
    ) {
        self.hidesTabBar = hidesTabBar
        self.allowsRemove = allowsRemove
        self.onPlayAll = onPlayAll
        _viewModel = State(initialValue: FavoriteDetailViewModel(folder: folder))
    }

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var canManageBatch: Bool {
        allowsRemove && auth.profile != nil
    }

    private var isAllSelected: Bool {
        !viewModel.items.isEmpty && selectedBVIDs.count == viewModel.items.count
    }

    var body: some View {
        FavoriteDetailContent(
            viewModel: viewModel,
            isRegular: isRegular,
            allowsRemove: allowsRemove,
            canTransfer: canManageBatch,
            isSelecting: isSelecting,
            selectedBVIDs: $selectedBVIDs,
            onRequestTransfer: { mode, bvids in
                beginTransfer(mode: mode, bvids: bvids)
            }
        )
        .navigationTitle(isSelecting ? "已选 \(selectedBVIDs.count) 项" : viewModel.folder.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSelecting)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .searchable(text: $viewModel.keyword, prompt: "在收藏夹内搜索")
        .toolbar {
            if isPreparingQueue {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        playAllTask?.cancel()
                    } label: {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("取消加载")
                        }
                    }
                }
            }
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isAllSelected ? "取消全选" : "全选") {
                        if isAllSelected {
                            selectedBVIDs = []
                        } else {
                            selectedBVIDs = Set(viewModel.items.map(\.bvid))
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        exitSelectionMode()
                    }
                    .fontWeight(.semibold)
                }
            } else {
                if !viewModel.items.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                playAll(reversed: false)
                            } label: {
                                Label("正序播放全部", systemImage: "play.fill")
                            }
                            Button {
                                playAll(reversed: true)
                            } label: {
                                Label("倒序播放全部", systemImage: "arrow.up.arrow.down")
                            }
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .accessibilityLabel("播放全部")
                    }
                }
                if allowsRemove, !viewModel.items.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("选择") {
                            selectedBVIDs = []
                            isSelecting = true
                        }
                    }
                }
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if isSelecting {
                FavoriteBatchActionBar(
                    selectedCount: selectedBVIDs.count,
                    canTransfer: auth.profile != nil,
                    isBusy: viewModel.isPerformingBatchAction,
                    onCopy: { beginTransfer(mode: .copy, bvids: selectedBVIDs) },
                    onMove: { beginTransfer(mode: .move, bvids: selectedBVIDs) },
                    onRemove: { showBatchDeleteConfirm = true }
                )
            }
        }
        .sheet(item: $transferRequest) { request in
            FavoriteTargetFolderSheet(
                title: request.mode.title,
                actionVerb: request.mode.verb,
                folders: viewModel.availableTargetFolders,
                isLoading: viewModel.isLoadingTargetFolders,
                isBusy: viewModel.isPerformingBatchAction,
                onSelectFolder: { targetFolder in
                    Task { await executeTransfer(request: request, targetFolder: targetFolder) }
                }
            )
        }
        .confirmationDialog(
            "确定移出选中的 \(selectedBVIDs.count) 个视频？",
            isPresented: $showBatchDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("移出收藏夹", role: .destructive) {
                let targets = selectedBVIDs
                Task { await executeBatchRemove(targets) }
            }
            Button("取消", role: .cancel) {}
        }
        .onSubmit(of: .search) {
            Task { await viewModel.loadInitial() }
        }
        .onChange(of: viewModel.keyword) { _, value in
            if value.isEmpty {
                Task { await viewModel.loadInitial() }
            }
        }
        .onChange(of: viewModel.errorMessage) { _, message in
            if let message {
                presentedError = message
            }
        }
        .onChange(of: presentedError) { _, message in
            if message == nil {
                viewModel.clearError()
            }
        }
        .task { await viewModel.loadIfNeeded() }
        .onDisappear { playAllTask?.cancel() }
        .toast($toastMessage)
        .errorAlert($presentedError)
    }

    private func playAll(reversed: Bool) {
        guard !isPreparingQueue else { return }
        isPreparingQueue = true
        playAllTask = Task {
            defer {
                isPreparingQueue = false
                playAllTask = nil
            }
            do {
                let videos = try await viewModel.allVideosForPlayback()
                try Task.checkCancellation()
                guard !videos.isEmpty else { throw APIError.emptyData }
                if let onPlayAll {
                    onPlayAll(videos, reversed)
                    return
                }
                if let first = PlaybackQueue.shared.start(videos: videos, title: viewModel.folder.title, reversed: reversed) {
                    playerRouter?.present(video: first, sourceID: "favorite-playAll-\(first.bvid)")
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                presentedError = error.localizedDescription
            }
        }
    }

    private func beginTransfer(mode: FavoriteTransferMode, bvids: Set<String>) {
        guard !bvids.isEmpty, let mid = auth.profile?.mid else { return }
        transferRequest = FavoriteTransferRequest(mode: mode, bvids: bvids)
        Task { await viewModel.loadTargetFolders(mid: mid) }
    }

    private func executeTransfer(request: FavoriteTransferRequest, targetFolder: FavoriteFolder) async {
        guard let mid = auth.profile?.mid else { return }
        let count: Int
        switch request.mode {
        case .copy:
            count = await viewModel.batchCopy(bvids: request.bvids, to: targetFolder, mid: mid)
        case .move:
            count = await viewModel.batchMove(bvids: request.bvids, to: targetFolder, mid: mid)
        }
        transferRequest = nil
        if count > 0 {
            toastMessage = "已\(request.mode.verb) \(count) 个视频到“\(targetFolder.title)”"
            if isSelecting {
                exitSelectionMode()
            }
        }
    }

    private func executeBatchRemove(_ bvids: Set<String>) async {
        let count = await viewModel.batchRemove(bvids: bvids)
        if count > 0 {
            toastMessage = "已移出 \(count) 个视频"
            exitSelectionMode()
        }
    }

    private func exitSelectionMode() {
        selectedBVIDs = []
        isSelecting = false
    }
}

private struct FavoriteDetailContent: View {
    let viewModel: FavoriteDetailViewModel
    let isRegular: Bool
    let allowsRemove: Bool
    let canTransfer: Bool
    let isSelecting: Bool
    @Binding var selectedBVIDs: Set<String>
    let onRequestTransfer: (FavoriteTransferMode, Set<String>) -> Void

    var body: some View {
        if case .failed(let message) = viewModel.state, viewModel.items.isEmpty {
            ErrorStateView(message: message) {
                await viewModel.loadInitial()
            }
        } else if viewModel.items.isEmpty {
            if viewModel.state == .loaded {
                let query = viewModel.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                if !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ContentUnavailableView {
                        Label("收藏夹是空的", systemImage: "star")
                    } description: {
                        Text("收藏的视频会出现在这里")
                    }
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if isSelecting {
            List(selection: $selectedBVIDs) {
                ForEach(viewModel.items) { video in
                    FavoriteSelectableRow(video: video)
                        .tag(video.bvid)
                }

                if viewModel.isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                } else if let error = viewModel.loadMoreError {
                    LibraryPaginationFooter(isLoading: false, error: error, hasMore: viewModel.hasMore) {
                        Task { await viewModel.loadMore() }
                    }
                } else if viewModel.hasMore {
                    Color.clear
                        .frame(height: 1)
                        .listRowSeparator(.hidden)
                        .onAppear {
                            Task { await viewModel.loadMore() }
                        }
                }
            }
            .listStyle(.plain)
            .environment(\.editMode, .constant(.active))
        } else {
            ScrollView {
                LazyVGrid(
                    columns: AppMetrics.videoGridColumns(isRegular: isRegular),
                    spacing: isRegular ? 20 : 18
                ) {
                    ForEach(viewModel.items) { video in
                        VideoLink(video: video) {
                            GridVideoCard(video: video)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if canTransfer {
                                Button {
                                    onRequestTransfer(.copy, [video.bvid])
                                } label: {
                                    Label("复制到其他收藏夹", systemImage: "folder.badge.plus")
                                }
                                Button {
                                    onRequestTransfer(.move, [video.bvid])
                                } label: {
                                    Label("移动到其他收藏夹", systemImage: "arrow.right.doc.on.clipboard")
                                }
                            }
                            if let shareURL = URL(string: "https://www.bilibili.com/video/\(video.bvid)") {
                                ShareLink(item: "\(video.title) - \(shareURL.absoluteString)") {
                                    Label("分享视频", systemImage: "square.and.arrow.up")
                                }
                            }
                            if allowsRemove {
                                Button(role: .destructive) {
                                    Task { await viewModel.remove(video) }
                                } label: {
                                    Label("取消收藏", systemImage: "trash")
                                }
                            }
                        } preview: {
                            VideoContextPreview(video: video)
                        }
                    }
                }
                .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                .padding(.top, 12)
                .padding(.bottom, 24)

                if viewModel.isLoadingMore {
                    ProgressView()
                        .padding(.vertical, 20)
                } else if let error = viewModel.loadMoreError {
                    LibraryPaginationFooter(isLoading: false, error: error, hasMore: viewModel.hasMore) {
                        Task { await viewModel.loadMore() }
                    }
                } else if viewModel.hasMore {
                    Color.clear
                        .frame(height: 1)
                        .onAppear {
                            Task { await viewModel.loadMore() }
                        }
                }
            }
            .refreshable { await viewModel.refresh() }
        }
    }
}

private struct FavoriteSelectableRow: View {
    let video: VideoCard

    var body: some View {
        RowVideoCard(video: video)
    }
}

private struct FavoriteBatchActionBar: View {
    let selectedCount: Int
    let canTransfer: Bool
    let isBusy: Bool
    let onCopy: () -> Void
    let onMove: () -> Void
    let onRemove: () -> Void

    private var isDisabled: Bool {
        selectedCount == 0 || isBusy
    }

    var body: some View {
        HStack(spacing: 12) {
            if canTransfer {
                Button(action: onCopy) {
                    Label("复制", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isDisabled)

                Button(action: onMove) {
                    Label("移动", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isDisabled)
            }

            Button(role: .destructive, action: onRemove) {
                Label("移除", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isDisabled)
        }
        .controlSize(.regular)
        .padding(.horizontal, AppMetrics.pageMargin)
        .padding(.vertical, 10)
    }
}

private struct FavoriteTargetFolderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let actionVerb: String
    let folders: [FavoriteFolder]
    let isLoading: Bool
    let isBusy: Bool
    let onSelectFolder: (FavoriteFolder) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && folders.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if folders.isEmpty {
                    ContentUnavailableView {
                        Label("没有其他收藏夹", systemImage: "folder")
                    } description: {
                        Text("先在“我的收藏”里新建一个收藏夹，再进行\(actionVerb)")
                    }
                } else {
                    List(folders) { folder in
                        Button {
                            onSelectFolder(folder)
                        } label: {
                            FavoriteFolderRowLabel(folder: folder)
                        }
                        .disabled(isBusy)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct LibraryPaginationFooter: View {
    let isLoading: Bool
    let error: String?
    let hasMore: Bool
    let onLoadMore: () -> Void

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
            } else if let error {
                VStack(spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button("重试加载", action: onLoadMore)
                }
            } else if hasMore {
                Button("加载更多", action: onLoadMore)
                    .onAppear(perform: onLoadMore)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}
