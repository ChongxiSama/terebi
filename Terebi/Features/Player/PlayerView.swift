import AVKit
import SwiftUI
import UIKit

struct VideoLink<Label: View>: View {
    let video: VideoCard
    var bangumiContext: BangumiPlaybackContext? = nil
    var sourceCornerRadius: CGFloat? = nil
    @ViewBuilder let label: () -> Label

    @Environment(PlayerPresentationRouter.self) private var playerRouter: PlayerPresentationRouter?
    @Environment(\.playerZoomNamespace) private var sharedZoomNamespace
    @Environment(\.isInsidePlayerModal) private var isInsidePlayerModal
    @State private var instanceID = UUID().uuidString
    @Namespace private var localZoomNamespace

    var body: some View {
        if !isInsidePlayerModal, let playerRouter, let sharedZoomNamespace {
            Button {
                playerRouter.present(video: video, bangumiContext: bangumiContext, sourceID: instanceID)
            } label: {
                sourceView(in: sharedZoomNamespace)
            }
        } else {
            NavigationLink {
                Destination(video: video, bangumiContext: bangumiContext)
                    .navigationTransition(.zoom(sourceID: instanceID, in: localZoomNamespace))
            } label: {
                sourceView(in: localZoomNamespace)
            }
        }
    }

    @ViewBuilder
    private func sourceView(in namespace: Namespace.ID) -> some View {
        if let radius = sourceCornerRadius {
            label()
                .matchedTransitionSource(id: instanceID, in: namespace) { config in
                    config.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                }
        } else {
            label()
                .matchedTransitionSource(id: instanceID, in: namespace)
        }
    }

    private struct Destination: View {
        let video: VideoCard
        let bangumiContext: BangumiPlaybackContext?

        var body: some View {
            PlayerView(card: video, bangumiContext: bangumiContext)
                .id(bangumiContext.map { "ep-\($0.initialEpisodeId)" } ?? video.bvid)
        }
    }
}

struct PlayerView: View {
    @State private var viewModel: PlayerViewModel
    @State private var commentModel = CommentViewModel()
    @State private var viewport = AdaptiveViewport()
    @State private var windowScene: UIWindowScene?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(AuthStore.self) private var auth
    @Environment(PlayerPresentationRouter.self) private var playerRouter: PlayerPresentationRouter?

    @State private var expanded = false
    @State private var isVideoFilled = false
    @State private var showsControls = true
    @State private var showLogin = false
    @State private var showFavPicker = false
    @State private var danmakuComposerTarget: PlayerViewModel.InteractionContext?
    @State private var showDanmakuSettings = false
    @State private var danmakuSnapshot: PlayerViewModel.DanmakuSnapshot?
    @State private var showQueueSheet = false
    @State private var descriptionExpanded = false
    @State private var showAISummary = false
    @State private var showCommentsSheet = false
    @State private var showCommentsInspector = true
    @State private var showFloatingComments = false
    @State private var containerSize: CGSize = .zero
    @State private var selectedTagKeyword: String?
    @State private var selectedSeasonVideo: VideoCard?
    @State private var isOnScreen = false
    @State private var toastText: String?
    @State private var coordinator = PlaybackCoordinator.shared
    @Namespace private var sheetTransitionNamespace
    private let isPresentedModally: Bool

    init(card: VideoCard, bangumiContext: BangumiPlaybackContext? = nil, initialPage: Int? = nil, isModal: Bool = false) {
        _viewModel = State(initialValue: PlayerViewModel(card: card, bangumiContext: bangumiContext, initialPage: initialPage))
        isPresentedModally = isModal
    }

    init(existing: PlayerViewModel) {
        _viewModel = State(initialValue: existing)
        isPresentedModally = true
    }

    private var isFullscreen: Bool {
        #if targetEnvironment(macCatalyst)
        expanded
        #else
        expanded || verticalSizeClass == .compact
        #endif
    }

    private var isPadChrome: Bool {
        #if targetEnvironment(macCatalyst)
        !isFullscreen
        #else
        !isFullscreen && horizontalSizeClass == .regular && verticalSizeClass == .regular
        #endif
    }

    private var usesSplitColumns: Bool {
        isPadChrome && viewport.tier.usesSplitPlayer
    }

    private var keyboardShortcutsActive: Bool {
        isOnScreen
            && !commentModel.isEditingComment
            && danmakuComposerTarget == nil
            && !showDanmakuSettings
            && danmakuSnapshot == nil
            && !showQueueSheet
            && !showLogin
            && !showFavPicker
            && !showCommentsSheet
    }

    private var effectiveStageHeight: CGFloat? {
        guard !isFullscreen, containerSize.width > 0, containerSize.height > 0 else { return nil }
        let stageWidth = max(200, containerSize.width - (isPadChrome ? AppMetrics.regularPageMargin * 2 : 0))
        let ratio = max(0.45, min(2.4, viewModel.videoAspectRatio))
        let naturalHeight = stageWidth / ratio
        let maxRatio: CGFloat = isPadChrome ? 0.64 : (showCommentsSheet ? 0.48 : 0.64)
        let minHeight = stageWidth / (21.0 / 9.0)
        return max(minHeight, min(naturalHeight, containerSize.height * maxRatio))
    }

    private var commentSheetDetentHeight: CGFloat {
        guard containerSize.height > 0 else { return 520 }
        let stageH = effectiveStageHeight ?? (containerSize.width * 9 / 16)
        return max(280, floor(containerSize.height - stageH))
    }

    private var showsSplitSidebar: Bool {
        usesSplitColumns && showCommentsInspector && !isFullscreen
    }

    private var showsFloatingCommentsPanel: Bool {
        usesSplitColumns && showFloatingComments && !isFullscreen
    }

    var body: some View {
        playerLayout
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .trackAdaptiveViewport(viewport)
            .background {
                if isFullscreen {
                    Color.black.ignoresSafeArea()
                } else {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                }
            }
            .background {
                if !isPadChrome && !isFullscreen && !isPresentedModally {
                    InteractivePopEnabler()
                        .allowsHitTesting(false)
                }
            }
            .background {
                if keyboardShortcutsActive {
                    PlayerKeyboardShortcuts(
                        isFullscreen: isFullscreen || showsFloatingCommentsPanel,
                        onTogglePlayPause: viewModel.togglePlayPause,
                        onSkipBackward: { viewModel.skip(by: -10) },
                        onSkipForward: { viewModel.skip(by: 10) },
                        onToggleFullscreen: { setFullscreen(!isFullscreen) },
                        onExitFullscreen: {
                            if isFullscreen {
                                setFullscreen(false)
                            } else if showFloatingComments {
                                withAnimation(.snappy(duration: 0.25)) {
                                    showFloatingComments = false
                                }
                            }
                        },
                        onToggleDanmaku: viewModel.toggleDanmaku,
                        onToggleMute: viewModel.toggleMute
                    )
                }
            }
            .modifier(
                PlayerPadToolbarModifier(
                    isPadChrome: isPadChrome,
                    usesSplitColumns: usesSplitColumns,
                    isPresentedModally: isPresentedModally,
                    isFullscreen: isFullscreen,
                    viewModel: viewModel,
                    coordinator: coordinator,
                    isVideoFilled: $isVideoFilled,
                    showCommentsInspector: $showCommentsInspector,
                    onDismiss: { dismiss() },
                    onReturnHome: returnToHome,
                    onListenInBackground: listenInBackground,
                    onOpenDanmakuSettings: { showDanmakuSettings = true },
                    onInspectDanmaku: openDanmakuInspector,
                    onOpenQueue: { showQueueSheet = true }
                )
            )
            .modifier(
                PlayerSheetsModifier(
                    viewModel: viewModel,
                    commentModel: commentModel,
                    auth: auth,
                    commentDetentHeight: commentSheetDetentHeight,
                    transitionNamespace: sheetTransitionNamespace,
                    selectedTagKeyword: $selectedTagKeyword,
                    selectedSeasonVideo: $selectedSeasonVideo,
                    showCommentsSheet: $showCommentsSheet,
                    showLogin: $showLogin,
                    danmakuComposerTarget: $danmakuComposerTarget,
                    showDanmakuSettings: $showDanmakuSettings,
                    danmakuSnapshot: $danmakuSnapshot,
                    showQueueSheet: $showQueueSheet,
                    showFavPicker: $showFavPicker,
                    toastText: $toastText,
                    onSelectQueueVideo: switchToVideo
                )
            )
            .onChange(of: verticalSizeClass) { _, size in
                if size == .regular { expanded = false }
            }
            .onChange(of: usesSplitColumns) { _, isSplit in
                if isSplit {
                    showCommentsSheet = false
                } else {
                    showFloatingComments = false
                }
            }
            .task(id: "\(viewModel.activeAid ?? 0)-\(auth.sessionID)-\(auth.isLoggedIn)") {
                if let aid = viewModel.activeAid, aid > 0 {
                    await commentModel.configure(aid: aid, ownerMid: viewModel.detail?.owner?.mid)
                }
            }
            .onAppear {
                isOnScreen = true
                PlaybackQueue.shared.syncCurrent(bvid: viewModel.activeBVID)
                coordinator.enter(viewModel, onAdvance: adoptSession)
            }
            .onDisappear {
                isOnScreen = false
                PlaybackCoordinator.shared.onLeavePage(viewModel)
            }
            .onChange(of: "\(auth.sessionID)-\(auth.isLoggedIn)") { _, _ in
                let player = viewModel
                Task { await player.refreshInteractions() }
            }
    }

    private var playerLayout: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    playerStage

                    if !isFullscreen {
                        overviewPane
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { newSize in
                    if abs(containerSize.width - newSize.width) > 1 || abs(containerSize.height - newSize.height) > 1 {
                        containerSize = newSize
                    }
                }

                if showsSplitSidebar {
                    Divider()
                        .opacity(0.55)
                        .ignoresSafeArea(edges: .bottom)

                    PlayerRelatedSidebar(
                        videos: viewModel.related,
                        isLoading: viewModel.state.isLoading || (viewModel.related.isEmpty && viewModel.detail == nil)
                    )
                    .frame(width: viewport.tier.playerSidebarWidth)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: showsSplitSidebar)

            if showsFloatingCommentsPanel {
                PlayerFloatingCommentsPanel(
                    viewModel: viewModel,
                    commentModel: commentModel,
                    showLogin: $showLogin,
                    onClose: {
                        withAnimation(.snappy(duration: 0.25)) {
                            showFloatingComments = false
                        }
                    }
                )
                .frame(width: viewport.tier.playerSidebarWidth)
                .frame(maxHeight: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .padding(.trailing, 12)
                .transition(.move(edge: .trailing).combined(with: .opacity))
                .zIndex(10)
            }
        }
        .animation(.snappy(duration: 0.25), value: showsFloatingCommentsPanel)
    }

    private var playerStage: some View {
        let stageCornerRadius: CGFloat = (!isFullscreen && isPadChrome) ? 16 : 0
        let stageShape = RoundedRectangle(cornerRadius: stageCornerRadius, style: .continuous)

        return Group {
            if isFullscreen {
                Color.black.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let stageHeight = effectiveStageHeight {
                Color.black
                    .frame(maxWidth: .infinity)
                    .frame(height: stageHeight)
            } else {
                Color.black.aspectRatio(16 / 9, contentMode: .fit)
            }
        }
        .animation(.snappy(duration: 0.25), value: effectiveStageHeight)
        .overlay {
            PlayerSurface(
                viewModel: viewModel,
                onRetry: viewModel.retry,
                isLandscape: isFullscreen,
                showsTopOverlayBar: !isPadChrome || isFullscreen,
                isModal: isPresentedModally,
                stageCornerRadius: stageCornerRadius,
                expanded: $expanded,
                isVideoFilled: $isVideoFilled,
                showsControls: $showsControls,
                onBack: { dismiss() },
                onSceneChange: { windowScene = $0 },
                onReturnHome: returnToHome,
                onListenInBackground: listenInBackground,
                onComposeDanmaku: requestComposeDanmaku,
                onOpenDanmakuSettings: { showDanmakuSettings = true },
                onInspectDanmaku: openDanmakuInspector,
                onOpenQueue: { showQueueSheet = true }
            )
        }
        .overlay {
            if !isFullscreen && isPadChrome {
                stageShape
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: AppMetrics.hairline)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if !isFullscreen && !isPadChrome {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: AppMetrics.hairline)
                    .allowsHitTesting(false)
            }
        }
        .shadow(
            color: isFullscreen ? .clear : .black.opacity(isPadChrome ? 0.14 : 0.16),
            radius: isFullscreen ? 0 : (isPadChrome ? 14 : 8),
            y: isFullscreen ? 0 : (isPadChrome ? 6 : 3)
        )
        .padding(.horizontal, isPadChrome ? AppMetrics.regularPageMargin : 0)
        .padding(.top, isPadChrome ? 6 : 0)
        .padding(.bottom, isPadChrome ? 2 : 0)
        .background {
            if !isPadChrome && !isFullscreen {
                Color.black.ignoresSafeArea(edges: .top)
            }
        }
        .zIndex(1)
    }

    private var overviewPane: some View {
        PlayerOverviewPane(
            viewModel: viewModel,
            commentModel: commentModel,
            isLoggedIn: auth.isLoggedIn,
            showsCommentPreview: true,
            showsRelated: !showsSplitSidebar,
            usesGridRelated: isPadChrome && viewport.tier.usesTwoColumnRelated,
            horizontalPadding: AppMetrics.horizontalPadding(isRegular: isPadChrome),
            transitionNamespace: sheetTransitionNamespace,
            descriptionExpanded: $descriptionExpanded,
            showAISummary: $showAISummary,
            showLogin: $showLogin,
            showFavPicker: $showFavPicker,
            onComposeDanmaku: requestComposeDanmaku,
            onOpenQueue: { showQueueSheet = true },
            onOpenComments: {
                if usesSplitColumns {
                    withAnimation(.snappy(duration: 0.25)) {
                        showFloatingComments.toggle()
                    }
                } else {
                    showCommentsSheet = true
                }
            },
            onSelectTag: { selectedTagKeyword = $0 },
            onSelectSeasonVideo: { selectedSeasonVideo = $0 }
        )
    }

    private func returnToHome() {
        if let playerRouter, playerRouter.presented != nil {
            playerRouter.returnToHome()
        } else {
            playerRouter?.returnToHome()
            dismiss()
        }
    }

    private func listenInBackground() {
        coordinator.enterBackgroundListen(viewModel)
        if let playerRouter, playerRouter.presented != nil {
            playerRouter.presented = nil
        } else {
            dismiss()
        }
    }

    private func requestComposeDanmaku() {
        if auth.isLoggedIn {
            let target = viewModel.interactionContext
            guard viewModel.canInteractWithDanmaku(in: target) else {
                toastText = "视频加载中，请稍后再发弹幕"
                return
            }
            danmakuComposerTarget = target
        } else {
            showLogin = true
        }
    }

    private func openDanmakuInspector() {
        danmakuSnapshot = viewModel.currentVisibleDanmakuSnapshot()
    }

    private func setFullscreen(_ fullscreen: Bool) {
        expanded = fullscreen
        guard let windowScene, windowScene.traitCollection.userInterfaceIdiom == .phone else { return }
        windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: fullscreen ? .landscape : .portrait)) { error in
            Task { @MainActor in
                toastText = "无法旋转屏幕，\(error.localizedDescription)"
            }
        }
    }

    private func adoptSession(_ session: PlayerViewModel) {
        descriptionExpanded = false
        showAISummary = false
        showQueueSheet = false
        viewModel = session
    }

    private func switchToVideo(_ nextCard: VideoCard) {
        guard !nextCard.bvid.isEmpty, nextCard.bvid != viewModel.activeBVID else {
            showQueueSheet = false
            return
        }
        let nextVM = PlayerViewModel(card: nextCard)
        PlaybackQueue.shared.syncCurrent(bvid: nextCard.bvid)
        adoptSession(nextVM)
        coordinator.enter(nextVM, onAdvance: adoptSession)
    }
}

private struct PlayerOverviewPane: View {
    let viewModel: PlayerViewModel
    let commentModel: CommentViewModel
    let isLoggedIn: Bool
    let showsCommentPreview: Bool
    let showsRelated: Bool
    let usesGridRelated: Bool
    let horizontalPadding: CGFloat
    let transitionNamespace: Namespace.ID
    @Binding var descriptionExpanded: Bool
    @Binding var showAISummary: Bool
    @Binding var showLogin: Bool
    @Binding var showFavPicker: Bool
    let onComposeDanmaku: () -> Void
    let onOpenQueue: () -> Void
    let onOpenComments: () -> Void
    let onSelectTag: (String) -> Void
    let onSelectSeasonVideo: (VideoCard) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PlayerTitleHeader(
                    viewModel: viewModel,
                    descriptionExpanded: $descriptionExpanded,
                    onSelectTag: onSelectTag
                )
                .padding(.horizontal, horizontalPadding)

                if let owner = viewModel.detail?.owner {
                    PlayerAuthorRow(
                        owner: owner,
                        fallbackFaceURL: viewModel.card.ownerFaceURL,
                        isFollowing: viewModel.isFollowingAuthor,
                        isLoggedIn: isLoggedIn,
                        onToggleFollow: { Task { await viewModel.toggleFollow() } },
                        onRequireLogin: { showLogin = true }
                    )
                    .padding(.horizontal, horizontalPadding)
                }

                if viewModel.detail != nil || viewModel.currentEpisode != nil {
                    PlayerActionStrip(
                        viewModel: viewModel,
                        isLoggedIn: isLoggedIn,
                        horizontalPadding: horizontalPadding,
                        transitionNamespace: transitionNamespace,
                        showAISummary: $showAISummary,
                        showLogin: $showLogin,
                        showFavPicker: $showFavPicker,
                        onComposeDanmaku: onComposeDanmaku,
                        onOpenQueue: onOpenQueue
                    )
                }

                if let resumeTime = viewModel.cloudResumePrompt {
                    HStack(spacing: 8) {
                        Button {
                            viewModel.jumpToCloudResume()
                        } label: {
                            Label("续播至 \(Formatters.duration(Int(resumeTime)))", systemImage: "clock.arrow.circlepath")
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)

                        Button("关闭", systemImage: "xmark") {
                            viewModel.dismissCloudResume()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.circle)
                        .controlSize(.mini)
                        .tint(.secondary)

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, horizontalPadding)
                }

                if showAISummary {
                    PlayerAISummaryCard(
                        summary: viewModel.aiSummary,
                        isLoading: viewModel.isLoadingAISummary,
                        onSeek: { viewModel.seek(to: $0) },
                        onClose: { showAISummary = false }
                    )
                    .padding(.horizontal, horizontalPadding)
                }

                if let ctx = viewModel.bangumiContext, ctx.episodes.count > 1 {
                    PlayerBangumiEpisodesSection(
                        episodes: ctx.episodes,
                        currentEpisodeId: viewModel.currentEpisode?.id,
                        horizontalPadding: horizontalPadding,
                        onSelect: { viewModel.selectEpisode($0) }
                    )
                }

                if let pages = viewModel.detail?.pages, pages.count > 1 {
                    PlayerPagesSection(
                        pages: pages,
                        currentCid: viewModel.currentPage?.cid,
                        horizontalPadding: horizontalPadding,
                        onSelect: { viewModel.selectPage($0) }
                    )
                }

                if let season = viewModel.detail?.ugcSeason, season.allEpisodes.count > 1 {
                    PlayerUGCSeasonSection(
                        season: season,
                        activeBVID: viewModel.activeBVID,
                        horizontalPadding: horizontalPadding,
                        onSelectVideo: onSelectSeasonVideo
                    )
                }

                if !viewModel.chapters.isEmpty {
                    PlayerChaptersSection(
                        chapters: viewModel.chapters,
                        currentTime: viewModel.currentTime,
                        horizontalPadding: horizontalPadding,
                        onSeek: { viewModel.seek(to: $0) }
                    )
                }

                if showsCommentPreview, (viewModel.activeAid ?? 0) > 0 {
                    PlayerCommentPreviewCard(
                        commentModel: commentModel,
                        onOpen: onOpenComments
                    )
                    .padding(.horizontal, horizontalPadding)
                }

                if showsRelated, !viewModel.related.isEmpty {
                    PlayerRelatedSection(
                        videos: viewModel.related,
                        usesGrid: usesGridRelated
                    )
                    .padding(.horizontal, horizontalPadding)
                }
            }
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .top) {
            LinearGradient(
                colors: [
                    Color(uiColor: .systemBackground),
                    Color(uiColor: .systemBackground).opacity(0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 14)
            .allowsHitTesting(false)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct PlayerTitleHeader: View {
    let viewModel: PlayerViewModel
    @Binding var descriptionExpanded: Bool
    let onSelectTag: (String) -> Void

    private var metaLine: String {
        var parts: [String] = []
        let views = viewModel.detail?.stat?.view?.value ?? viewModel.card.views
        if views > 0 { parts.append("\(Formatters.count(views))次观看") }
        let danmakus = viewModel.detail?.stat?.danmaku?.value ?? viewModel.card.danmakus
        if danmakus > 0 { parts.append("\(Formatters.count(danmakus))条弹幕") }
        if let online = viewModel.onlineCountText { parts.append("\(online)人在看") }
        if let date = viewModel.detail?.publishedAt { parts.append(Formatters.dateString(date)) }
        if let location = viewModel.detail?.displayPubLocation { parts.append(location) }
        return parts.joined(separator: " · ")
    }

    private var trimmedDescription: String {
        let raw = (viewModel.detail?.desc ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw == "-" ? "" : raw
    }

    private var hasDescriptionContent: Bool {
        !trimmedDescription.isEmpty || !viewModel.videoTags.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(viewModel.displayTitle)
                .font(.title3.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                if !metaLine.isEmpty {
                    Text(metaLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if viewModel.isIncognito {
                    Label("无痕", systemImage: "eye.slash")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }

                if viewModel.isHDR {
                    Text("HDR")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .fixedSize()
                }
                if let audio = viewModel.audioBadge {
                    Text(audio)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .fixedSize()
                }

                if hasDescriptionContent {
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(.snappy(duration: 0.24)) {
                            descriptionExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(descriptionExpanded ? "收起" : "简介")
                            Image(systemName: descriptionExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 6)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .sensoryFeedback(.selection, trigger: descriptionExpanded)
                    .accessibilityLabel(descriptionExpanded ? "收起简介与标签" : "展开简介与标签")
                }
            }

            if descriptionExpanded && hasDescriptionContent {
                PlayerDescriptionCard(
                    description: trimmedDescription,
                    tags: viewModel.videoTags,
                    onSelectTag: onSelectTag
                )
                .padding(.top, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

private struct PlayerAuthorRow: View {
    let owner: OwnerDTO
    let fallbackFaceURL: URL?
    let isFollowing: Bool
    let isLoggedIn: Bool
    let onToggleFollow: () -> Void
    let onRequireLogin: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let mid = owner.mid {
                NavigationLink {
                    UserProfileView(mid: mid)
                } label: {
                    authorLabel
                }
                .buttonStyle(.plain)
            } else {
                authorLabel
            }

            Spacer(minLength: 8)

            Button {
                if isLoggedIn { onToggleFollow() } else { onRequireLogin() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isFollowing ? "checkmark" : "plus")
                        .font(.caption2.weight(.bold))
                        .contentTransition(.symbolEffect(.replace))
                    Text(isFollowing ? "已关注" : "关注")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(isFollowing ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(
                    isFollowing
                        ? AnyShapeStyle(Color(uiColor: .secondarySystemBackground))
                        : AnyShapeStyle(Color.accentColor),
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .strokeBorder(
                            isFollowing ? Color.primary.opacity(0.08) : Color.clear,
                            lineWidth: AppMetrics.hairline
                        )
                }
                .animation(.snappy(duration: 0.28), value: isFollowing)
            }
            .buttonStyle(CardPressButtonStyle())
            .sensoryFeedback(.success, trigger: isFollowing)
        }
    }

    private var authorLabel: some View {
        HStack(spacing: 10) {
            if let faceURL = BiliURL.image(owner.face, thumbnailWidth: 96) ?? fallbackFaceURL {
                RemoteImage(url: faceURL, targetPixelWidth: 96)
                    .frame(width: 34, height: 34)
                    .clipShape(Circle())
                    .hairlineCircleBorder()
            }

            Text(owner.name ?? "")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}

private struct PlayerActionStrip: View {
    let viewModel: PlayerViewModel
    let isLoggedIn: Bool
    let horizontalPadding: CGFloat
    let transitionNamespace: Namespace.ID
    @Binding var showAISummary: Bool
    @Binding var showLogin: Bool
    @Binding var showFavPicker: Bool
    let onComposeDanmaku: () -> Void
    let onOpenQueue: () -> Void
    @State private var suppressNextLikeTap = false

    private var queue: PlaybackQueue { PlaybackQueue.shared }

    private var shareURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.bilibili.com"
        components.path = "/video/\(viewModel.activeBVID)"
        return components.url ?? URL(string: "https://www.bilibili.com") ?? URL(fileURLWithPath: "/")
    }

    var body: some View {
        let likeCount = viewModel.detail?.stat?.like?.value ?? 0
        let coinStat = viewModel.detail?.stat?.coin?.value ?? 0
        let favStat = viewModel.detail?.stat?.favorite?.value ?? 0

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    if suppressNextLikeTap {
                        suppressNextLikeTap = false
                        return
                    }
                    if isLoggedIn {
                        Task { await viewModel.toggleLike() }
                    } else {
                        showLogin = true
                    }
                } label: {
                    PlayerActionChip(
                        title: likeCount > 0 ? Formatters.count(likeCount) : "赞",
                        systemImage: viewModel.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup",
                        isActive: viewModel.isLiked
                    )
                }
                .buttonStyle(.plain)
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.6).onEnded { _ in
                        // Guard against the button tap action firing right after long-press release.
                        suppressNextLikeTap = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(400))
                            suppressNextLikeTap = false
                        }
                        if isLoggedIn {
                            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                            Task { await viewModel.tripleAction() }
                        } else {
                            showLogin = true
                        }
                    }
                )
                .accessibilityHint("长按一键三连")

                Menu {
                    Button("投 1 枚硬币") { coinAction(count: 1) }
                    Button("投 2 枚硬币") { coinAction(count: 2) }
                    Divider()
                    Button("一键三连") {
                        if isLoggedIn {
                            Task { await viewModel.tripleAction() }
                        } else {
                            showLogin = true
                        }
                    }
                } label: {
                    PlayerActionChip(
                        title: coinStat > 0 ? Formatters.count(coinStat) : (viewModel.coinCount > 0 ? "已投币" : "投币"),
                        systemImage: viewModel.coinCount > 0 ? "yensign.circle.fill" : "yensign.circle",
                        isActive: viewModel.coinCount > 0
                    )
                }
                .buttonStyle(.plain)

                Button {
                    if isLoggedIn { showFavPicker = true } else { showLogin = true }
                } label: {
                    PlayerActionChip(
                        title: favStat > 0 ? Formatters.count(favStat) : (viewModel.isFavorited ? "已收藏" : "收藏"),
                        systemImage: viewModel.isFavorited ? "star.fill" : "star",
                        isActive: viewModel.isFavorited
                    )
                }
                .buttonStyle(.plain)
                .matchedTransitionSource(id: "favoriteSheet", in: transitionNamespace)

                Button {
                    if isLoggedIn {
                        Task { await viewModel.toggleWatchLater() }
                    } else {
                        showLogin = true
                    }
                } label: {
                    PlayerActionChip(
                        title: viewModel.isInWatchLater ? "已加入" : "稍后再看",
                        systemImage: viewModel.isInWatchLater ? "checkmark.circle.fill" : "clock",
                        isActive: viewModel.isInWatchLater
                    )
                }
                .buttonStyle(.plain)

                if !queue.isEmpty {
                    Button(action: onOpenQueue) {
                        PlayerActionChip(
                            title: "队列 \(queue.items.count)",
                            systemImage: "list.bullet.below.rectangle",
                            isActive: false
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onComposeDanmaku) {
                    PlayerActionChip(
                        title: "发弹幕",
                        systemImage: "bubble.left.and.text.bubble.right",
                        isActive: false
                    )
                }
                .buttonStyle(.plain)
                .matchedTransitionSource(id: "danmakuSheet", in: transitionNamespace)

                if viewModel.detail?.owner?.mid != nil {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showAISummary.toggle()
                        }
                        if showAISummary {
                            Task { await viewModel.loadAISummaryIfNeeded() }
                        }
                    } label: {
                        PlayerActionChip(
                            title: "AI 总结",
                            systemImage: "sparkles",
                            isActive: showAISummary
                        )
                    }
                    .buttonStyle(.plain)
                }

                ShareLink(item: "\(viewModel.displayTitle) - \(shareURL.absoluteString)") {
                    PlayerActionChip(
                        title: "分享",
                        systemImage: "square.and.arrow.up",
                        isActive: false
                    )
                }
                .buttonStyle(.plain)
                .simultaneousGesture(TapGesture().onEnded {
                    let bvid = viewModel.activeBVID
                    Task { await BiliAPI.reportShare(bvid: bvid) }
                })
            }
        }
        .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
    }

    private func coinAction(count: Int) {
        if isLoggedIn {
            Task { await viewModel.addCoin(count: count) }
        } else {
            showLogin = true
        }
    }
}

private struct PlayerActionChip: View {
    let title: String
    let systemImage: String
    let isActive: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.medium))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: isActive)
            Text(title)
                .font(.footnote.weight(.medium).monospacedDigit())
                .contentTransition(.numericText())
                .lineLimit(1)
        }
        .foregroundStyle(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            isActive
                ? AnyShapeStyle(Color.accentColor.opacity(0.10))
                : AnyShapeStyle(Color(uiColor: .secondarySystemBackground)),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(
                    isActive
                        ? AnyShapeStyle(Color.accentColor.opacity(0.24))
                        : AnyShapeStyle(Color.primary.opacity(0.08)),
                    lineWidth: AppMetrics.hairline
                )
        }
        .contentShape(Capsule())
        .animation(.snappy(duration: 0.26), value: isActive)
        .sensoryFeedback(.impact(weight: .light), trigger: isActive)
    }
}

private struct PlayerSelectionChip: View {
    let title: String
    let isCurrent: Bool
    var maxWidth: CGFloat = 196
    var isCapsule: Bool = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isCapsule ? 999 : AppMetrics.compactRadius, style: .continuous)
        Text(title)
            .font(.footnote.weight(isCurrent ? .semibold : .medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(isCurrent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .background(
                isCurrent
                    ? AnyShapeStyle(.tint)
                    : AnyShapeStyle(Color(uiColor: .secondarySystemFill)),
                in: shape
            )
            .contentShape(shape)
    }
}

private struct PlayerAISummaryCard: View {
    let summary: VideoAISummary?
    let isLoading: Bool
    let onSeek: (Double) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("AI 视频总结", systemImage: "sparkles")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Button("关闭", systemImage: "xmark", action: onClose)
                    .labelStyle(.iconOnly)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
            }

            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在生成摘要…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let summary {
                if !summary.summary.isEmpty {
                    Text(summary.summary)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(summary.sections) { section in
                    VStack(alignment: .leading, spacing: 4) {
                        if !section.title.isEmpty {
                            Button {
                                onSeek(section.timestamp)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(Formatters.duration(Int(section.timestamp)))
                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(Color.accentColor)
                                    Text(section.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(section.points) { point in
                            Button {
                                onSeek(point.timestamp)
                            } label: {
                                HStack(alignment: .top, spacing: 6) {
                                    Text(Formatters.duration(Int(point.timestamp)))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 38, alignment: .leading)
                                    Text(point.content)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                Text("当前视频暂未生成 AI 总结")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard()
    }
}

private struct PlayerBangumiEpisodesSection: View {
    let episodes: [BangumiEpisode]
    let currentEpisodeId: Int64?
    let horizontalPadding: CGFloat
    let onSelect: (BangumiEpisode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("剧集选集")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("共 \(episodes.count) 话")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, horizontalPadding)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(episodes) { ep in
                            let title = ep.longTitle.isEmpty ? "第 \(ep.title) 话" : "第 \(ep.title) 话 · \(ep.longTitle)"
                            Button {
                                onSelect(ep)
                            } label: {
                                PlayerSelectionChip(title: title, isCurrent: ep.id == currentEpisodeId)
                            }
                            .buttonStyle(.plain)
                            .id(ep.id)
                        }
                    }
                }
                .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
                .task(id: currentEpisodeId) {
                    guard let id = currentEpisodeId else { return }
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }
}

private struct PlayerPagesSection: View {
    let pages: [VideoPageDTO]
    let currentCid: Int64?
    let horizontalPadding: CGFloat
    let onSelect: (VideoPageDTO) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("分 P 选集")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("共 \(pages.count) 集")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, horizontalPadding)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(Array(pages.enumerated()), id: \.element.cid) { index, page in
                            let title = "P\(index + 1) \(page.part ?? "")"
                            Button {
                                onSelect(page)
                            } label: {
                                PlayerSelectionChip(title: title, isCurrent: page.cid == currentCid)
                            }
                            .buttonStyle(.plain)
                            .id(page.cid)
                        }
                    }
                }
                .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
                .task(id: currentCid) {
                    guard let cid = currentCid else { return }
                    proxy.scrollTo(cid, anchor: .center)
                }
            }
        }
    }
}

private struct PlayerUGCSeasonSection: View {
    let season: UGCSeasonDTO
    let activeBVID: String
    let horizontalPadding: CGFloat
    let onSelectVideo: (VideoCard) -> Void
    @State private var showAllEpisodes = false
    @Namespace private var seasonNamespace

    var body: some View {
        let episodes = season.allEpisodes
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(season.title, systemImage: "square.stack.3d.up")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if episodes.count > 6 {
                    Button {
                        showAllEpisodes = true
                    } label: {
                        HStack(spacing: 3) {
                            Text("\(episodes.count) 集")
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .matchedTransitionSource(id: "seasonAll", in: seasonNamespace)
                } else {
                    Text("\(episodes.count) 集")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, horizontalPadding)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(episodes) { ep in
                            let isCurrent = ep.bvid == activeBVID
                            if isCurrent {
                                PlayerSelectionChip(title: ep.title, isCurrent: true)
                                    .id(ep.bvid)
                            } else {
                                VideoLink(video: ep.videoCard) {
                                    PlayerSelectionChip(title: ep.title, isCurrent: false)
                                }
                                .buttonStyle(.plain)
                                .id(ep.bvid)
                            }
                        }
                    }
                }
                .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
                .task(id: activeBVID) {
                    proxy.scrollTo(activeBVID, anchor: .center)
                }
            }
        }
        .sheet(isPresented: $showAllEpisodes) {
            PlayerUGCSeasonSheet(
                title: season.title,
                episodes: episodes,
                activeBVID: activeBVID,
                onSelect: { card in
                    showAllEpisodes = false
                    onSelectVideo(card)
                }
            )
            .navigationTransition(.zoom(sourceID: "seasonAll", in: seasonNamespace))
        }
    }
}

private struct PlayerUGCSeasonSheet: View {
    let title: String
    let episodes: [UGCSeasonEpisodeDTO]
    let activeBVID: String
    let onSelect: (VideoCard) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(Array(episodes.enumerated()), id: \.element.id) { index, ep in
                    let isCurrent = ep.bvid == activeBVID
                    Button {
                        if !isCurrent {
                            onSelect(ep.videoCard)
                        } else {
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                .frame(width: 28, alignment: .trailing)

                            Text(ep.title)
                                .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                                .lineLimit(2)

                            Spacer(minLength: 4)

                            if isCurrent {
                                Image(systemName: "waveform")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .id(ep.bvid)
                }
                .listStyle(.plain)
                .task(id: activeBVID) {
                    proxy.scrollTo(activeBVID, anchor: .center)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct PlayerChaptersSection: View {
    let chapters: [VideoChapter]
    let currentTime: Double
    let horizontalPadding: CGFloat
    let onSeek: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("章节看点")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(chapters) { chapter in
                        let isCurrent = currentTime >= chapter.from && currentTime < chapter.to
                        let title = "\(Formatters.duration(Int(chapter.from))) \(chapter.content)"
                        Button {
                            onSeek(chapter.from)
                        } label: {
                            PlayerSelectionChip(
                                title: title,
                                isCurrent: isCurrent,
                                maxWidth: 220,
                                isCapsule: true
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
        }
    }
}

private struct PlayerDescriptionCard: View {
    let description: String
    let tags: [VideoTag]
    let onSelectTag: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !description.isEmpty {
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.primary.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tags) { tag in
                            Button("#\(tag.name)") {
                                onSelectTag(tag.name)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.mini)
                            .tint(.secondary)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard()
    }
}

private struct PlayerCommentPreviewCard: View {
    let commentModel: CommentViewModel
    let onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentIndex = 0

    private var previewItems: [CommentDisplay] {
        Array(commentModel.comments.prefix(6))
    }

    private var currentComment: CommentDisplay? {
        guard !previewItems.isEmpty else { return nil }
        return previewItems[currentIndex % previewItems.count]
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("评论")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)

                    if commentModel.total > 0 {
                        Text(Formatters.count(commentModel.total))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if previewItems.count > 1 {
                        HStack(spacing: 3) {
                            ForEach(previewItems.indices, id: \.self) { idx in
                                Circle()
                                    .fill(idx == currentIndex % previewItems.count ? AnyShapeStyle(.secondary) : AnyShapeStyle(.quaternary))
                                    .frame(width: 4, height: 4)
                            }
                        }
                        .padding(.trailing, 4)
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }

                if let comment = currentComment {
                    HStack(alignment: .top, spacing: 8) {
                        RemoteImage(url: comment.avatarURL, targetPixelWidth: 64)
                            .frame(width: 24, height: 24)
                            .clipShape(Circle())
                            .hairlineCircleBorder()

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                if comment.isTop {
                                    Text("置顶")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                                }

                                Text(comment.userName)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Text(comment.message)
                                .font(.footnote)
                                .foregroundStyle(.primary.opacity(0.88))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(comment.id)
                    .frame(minHeight: 52, alignment: .topLeading)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .move(edge: .top).combined(with: .opacity)
                            )
                    )
                } else if commentModel.state.isLoading {
                    Text("加载评论中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("抢沙发，发一条友善的评论…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .contentCard()
            .contentShape(RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .task(id: previewItems.map(\.id)) {
            currentIndex = 0
            guard previewItems.count > 1, !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3.5))
                guard !Task.isCancelled else { break }
                withAnimation(.easeInOut(duration: 0.35)) {
                    currentIndex = (currentIndex + 1) % previewItems.count
                }
            }
        }
    }
}

private struct PlayerRelatedSection: View {
    let videos: [VideoCard]
    let usesGrid: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("相关推荐")
                .font(.headline)
                .padding(.top, 8)

            if usesGrid {
                LazyVGrid(columns: AppMetrics.compactVideoGridColumns(isRegular: true), spacing: 18) {
                    ForEach(videos) { video in
                        VideoLink(video: video) {
                            GridVideoCard(video: video)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                LazyVStack(spacing: 14) {
                    ForEach(videos) { video in
                        VideoLink(video: video) {
                            RelatedVideoRow(video: video)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct PlayerRelatedSidebar: View {
    let videos: [VideoCard]
    let isLoading: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("相关推荐")
                    .font(.headline)

                if videos.isEmpty {
                    if isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                    } else {
                        ContentUnavailableView("暂无相关推荐", systemImage: "play.rectangle.on.rectangle")
                            .padding(.top, 36)
                    }
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(videos) { video in
                            VideoLink(video: video) {
                                RelatedVideoRow(video: video)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .top) {
            LinearGradient(
                colors: [
                    Color(uiColor: .systemBackground),
                    Color(uiColor: .systemBackground).opacity(0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 10)
            .allowsHitTesting(false)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
    }
}

private struct PlayerFloatingCommentsPanel: View {
    let viewModel: PlayerViewModel
    let commentModel: CommentViewModel
    @Binding var showLogin: Bool
    let onClose: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppMetrics.panelRadius, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(commentModel.total > 0 ? "评论 \(Formatters.count(commentModel.total))" : "评论")
                    .font(.headline)
                    .monospacedDigit()

                Spacer(minLength: 8)

                Menu {
                    Button {
                        Task { await commentModel.changeSort(2) }
                    } label: {
                        if commentModel.sort == 2 {
                            Label("按热度", systemImage: "checkmark")
                        } else {
                            Text("按热度")
                        }
                    }
                    Button {
                        Task { await commentModel.changeSort(0) }
                    } label: {
                        if commentModel.sort == 0 {
                            Label("按时间", systemImage: "checkmark")
                        } else {
                            Text("按时间")
                        }
                    }
                } label: {
                    Label(commentModel.sort == 2 ? "最热" : "最新", systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.secondary)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color(uiColor: .secondarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭评论面板")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            PlayerCommentsPane(
                viewModel: viewModel,
                commentModel: commentModel,
                showsHeader: false,
                showLogin: $showLogin
            )
        }
        .background(Color(uiColor: .systemBackground), in: shape)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: AppMetrics.hairline)
        }
        .shadow(color: .black.opacity(0.18), radius: 22, x: -4, y: 8)
    }
}

private struct PlayerCommentsPane: View {
    let viewModel: PlayerViewModel
    let commentModel: CommentViewModel
    let showsHeader: Bool
    @Binding var showLogin: Bool

    @Environment(AuthStore.self) private var auth
    @State private var commentToastText: String?

    var body: some View {
        ScrollView {
            if (viewModel.activeAid ?? 0) > 0 {
                CommentSection(
                    model: commentModel,
                    showsHeader: showsHeader,
                    showsTitle: showsHeader,
                    onSeek: { viewModel.seek(to: $0) }
                )
                .id("\(viewModel.activeAid ?? 0)-\(auth.sessionID)")
                .padding(.horizontal, AppMetrics.pageMargin)
                .padding(.top, 12)
                .padding(.bottom, 24)
            } else if let error = viewModel.state.errorMessage ?? viewModel.playbackError {
                ErrorStateView(message: error) {
                    viewModel.retry()
                }
                .padding(.top, 48)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if (viewModel.activeAid ?? 0) > 0 {
                CommentInputBar(model: commentModel, showLogin: $showLogin)
                    .id("\(viewModel.activeAid ?? 0)-\(auth.sessionID)")
            }
        }
        .onChange(of: commentModel.errorMessage) { _, value in
            if let value { commentToastText = value }
        }
        .onChange(of: commentModel.successMessage) { _, value in
            if let value { commentToastText = value }
        }
        .onChange(of: commentToastText) { _, value in
            if value == nil {
                commentModel.clearMessages()
            }
        }
        .toast($commentToastText)
    }
}

private struct PlayerKeyboardShortcuts: View {
    let isFullscreen: Bool
    let onTogglePlayPause: () -> Void
    let onSkipBackward: () -> Void
    let onSkipForward: () -> Void
    let onToggleFullscreen: () -> Void
    let onExitFullscreen: () -> Void
    let onToggleDanmaku: () -> Void
    let onToggleMute: () -> Void

    var body: some View {
        ZStack {
            Button(action: onTogglePlayPause) { EmptyView() }
                .keyboardShortcut(.space, modifiers: [])
            Button(action: onSkipBackward) { EmptyView() }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button(action: onSkipForward) { EmptyView() }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Button(action: onToggleFullscreen) { EmptyView() }
                .keyboardShortcut("f", modifiers: [])
            Button(action: onToggleDanmaku) { EmptyView() }
                .keyboardShortcut("d", modifiers: [])
            Button(action: onToggleMute) { EmptyView() }
                .keyboardShortcut("m", modifiers: [])
            if isFullscreen {
                Button(action: onExitFullscreen) { EmptyView() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Re-enable iOS edge swipe-back when portrait PlayerView hides the system navigation bar.
private struct InteractivePopEnabler: UIViewControllerRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.coordinator = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: Controller, context: Context) {
        uiViewController.attach()
    }

    static func dismantleUIViewController(_ uiViewController: Controller, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Controller: UIViewController {
        weak var coordinator: Coordinator?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attach()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            coordinator?.detach()
        }

        func attach() {
            guard let nav = navigationController else { return }
            coordinator?.attach(to: nav)
        }
    }

    @MainActor
    private final class PopDelegateProxy: NSObject, UIGestureRecognizerDelegate {
        weak var navigationController: UINavigationController?
        weak var originalDelegate: UIGestureRecognizerDelegate?
        var activeTokens: Set<ObjectIdentifier> = []

        init(navigationController: UINavigationController, originalDelegate: UIGestureRecognizerDelegate?) {
            self.navigationController = navigationController
            self.originalDelegate = originalDelegate
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }
    }

    @MainActor
    private static var proxies = NSMapTable<UINavigationController, PopDelegateProxy>.weakToStrongObjects()

    @MainActor
    final class Coordinator {
        private weak var navigationController: UINavigationController?

        func attach(to nav: UINavigationController) {
            let token = ObjectIdentifier(self)
            if navigationController === nav, let existing = InteractivePopEnabler.proxies.object(forKey: nav) {
                existing.activeTokens.insert(token)
                nav.interactivePopGestureRecognizer?.isEnabled = true
                return
            }
            detach()
            navigationController = nav
            let proxy: PopDelegateProxy
            if let existing = InteractivePopEnabler.proxies.object(forKey: nav) {
                proxy = existing
            } else {
                let created = PopDelegateProxy(
                    navigationController: nav,
                    originalDelegate: nav.interactivePopGestureRecognizer?.delegate
                )
                InteractivePopEnabler.proxies.setObject(created, forKey: nav)
                proxy = created
            }
            proxy.activeTokens.insert(token)
            if let pop = nav.interactivePopGestureRecognizer {
                pop.delegate = proxy
                pop.isEnabled = true
            }
        }

        func detach() {
            guard let nav = navigationController else { return }
            navigationController = nil
            guard let proxy = InteractivePopEnabler.proxies.object(forKey: nav) else { return }
            proxy.activeTokens.remove(ObjectIdentifier(self))
            if proxy.activeTokens.isEmpty {
                if let pop = nav.interactivePopGestureRecognizer, pop.delegate === proxy {
                    pop.delegate = proxy.originalDelegate
                }
                InteractivePopEnabler.proxies.removeObject(forKey: nav)
            }
        }
    }
}

struct FavoritePickerSheet: View {
    let mid: Int64
    let aid: Int64
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var folders: [FavoriteFolder] = []
    @State private var state: LoadState = .idle
    @State private var pendingID: Int64?
    @State private var errorText: String?
    @State private var showCreateFolder = false
    @State private var newFolderTitle = ""
    @State private var isCreatingFolder = false

    var body: some View {
        NavigationStack {
            Group {
                if state == .idle || state.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let message = state.errorMessage {
                    ErrorStateView(systemImage: "exclamationmark.triangle", message: message) {
                        await load()
                    }
                } else if folders.isEmpty {
                    ContentUnavailableView {
                        Label("还没有收藏夹", systemImage: "star")
                    } description: {
                        Text("新建一个收藏夹即可立即收藏当前视频")
                    } actions: {
                        Button("新建收藏夹", systemImage: "folder.badge.plus") {
                            newFolderTitle = ""
                            showCreateFolder = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        Section {
                            Button {
                                newFolderTitle = ""
                                showCreateFolder = true
                            } label: {
                                Label("新建收藏夹", systemImage: "plus.circle.fill")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(minHeight: 40)
                                    .contentShape(Rectangle())
                            }
                            .disabled(pendingID != nil || isCreatingFolder)
                        }

                        Section {
                            ForEach(folders) { folder in
                                Button {
                                    Task { await toggle(folder) }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: folder.favState == 1 ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(folder.favState == 1 ? Color.biliPinkText : Color.secondary)
                                        Text(folder.title)
                                            .foregroundStyle(Color(uiColor: .label))
                                        Spacer(minLength: 8)
                                        if pendingID == folder.id {
                                            ProgressView()
                                        } else {
                                            Text("\(folder.mediaCount)")
                                                .font(.callout.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .disabled(pendingID != nil || isCreatingFolder)
                            }
                        }
                    }
                }
            }
            .navigationTitle("收藏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        newFolderTitle = ""
                        showCreateFolder = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .disabled(isCreatingFolder)
                    .accessibilityLabel("新建收藏夹")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("新建收藏夹", isPresented: $showCreateFolder) {
                TextField("收藏夹名称（最多 20 字）", text: $newFolderTitle)
                Button("取消", role: .cancel) {
                    newFolderTitle = ""
                }
                Button("创建并收藏") {
                    let title = newFolderTitle
                    Task { await createFolderAndFavorite(title: title) }
                }
                .disabled(newFolderTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreatingFolder)
            } message: {
                Text("创建后将自动勾选并收藏当前视频")
            }
        }
        .presentationDetents([.medium, .large])
        .task { await load() }
        .errorAlert($errorText)
    }

    private func load() async {
        state = .loading
        do {
            folders = try await BiliAPI.favoriteFolders(mid: mid, aid: aid)
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func createFolderAndFavorite(title: String) async {
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
        guard !trimmed.isEmpty, !isCreatingFolder else { return }
        isCreatingFolder = true
        defer { isCreatingFolder = false }
        do {
            let createdID = try await BiliAPI.createFavoriteFolder(title: trimmed)
            if let createdID {
                try await BiliAPI.favorite(aid: aid, add: [createdID])
            }
            newFolderTitle = ""
            folders = try await BiliAPI.favoriteFolders(mid: mid, aid: aid)
            state = .loaded
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onChanged()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func toggle(_ folder: FavoriteFolder) async {
        guard pendingID == nil else { return }
        let add = folder.favState != 1
        pendingID = folder.id
        defer { pendingID = nil }
        do {
            try await BiliAPI.favorite(
                aid: aid,
                add: add ? [folder.id] : [],
                remove: add ? [] : [folder.id]
            )
            if let index = folders.firstIndex(where: { $0.id == folder.id }) {
                let current = folders[index]
                folders[index] = FavoriteFolder(
                    id: current.id,
                    title: current.title,
                    mediaCount: max(0, current.mediaCount + (add ? 1 : -1)),
                    favState: add ? 1 : 0,
                    attr: current.attr
                )
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onChanged()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct DanmakuComposer: View {
    let viewModel: PlayerViewModel
    let target: PlayerViewModel.InteractionContext

    private static let palette: [(name: String, hex: UInt32)] = [
        ("白", 0xFFFFFF),
        ("红", 0xFE0302),
        ("橙", 0xFF7204),
        ("黄", 0xFFAA02),
        ("金", 0xFFD302),
        ("绿", 0x00CD00),
        ("青", 0x00E0D0),
        ("浅蓝", 0x4266BE),
        ("蓝", 0x2277FF),
        ("紫", 0xCC0273),
        ("粉", 0xFB7299),
        ("浅灰", 0x9B9B9B),
    ]

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isDraftFocused: Bool
    @State private var draft = ""
    @State private var mode = 1
    @State private var color: UInt32 = 0xFFFFFF
    @State private var fontSize = 25
    @State private var isSending = false
    @State private var sendError: String?

    private var canSend: Bool {
        viewModel.canInteractWithDanmaku(in: target)
    }

    private var previewColor: Color {
        Color(
            red: Double((color >> 16) & 0xFF) / 255.0,
            green: Double((color >> 8) & 0xFF) / 255.0,
            blue: Double(color & 0xFF) / 255.0
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if !canSend {
                    Section {
                        Text("视频或账号已切换，无法发送这条弹幕。")
                        if !draft.isEmpty {
                            Button("复制草稿并关闭") {
                                UIPasteboard.general.string = draft
                                dismiss()
                            }
                        }
                    }
                }
                Section {
                    TextField("发一条弹幕", text: $draft, axis: .vertical)
                        .lineLimit(1...3)
                        .focused($isDraftFocused)
                        .onChange(of: draft) { _, value in
                            if value.count > 100 {
                                draft = String(value.prefix(100))
                            }
                        }
                } footer: {
                    HStack {
                        Text("\(draft.count)/100")
                            .monospacedDigit()
                        Spacer()
                        if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(draft.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.system(size: fontSize == 18 ? 13 : (fontSize == 36 ? 18 : 15), weight: .semibold))
                                .foregroundStyle(previewColor)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.75), in: Capsule())
                        }
                    }
                }

                Section("位置与字号") {
                    Picker("位置", selection: $mode) {
                        Text("滚动").tag(1)
                        Text("顶部").tag(5)
                        Text("底部").tag(4)
                    }
                    .pickerStyle(.segmented)

                    Picker("字号", selection: $fontSize) {
                        Text("小").tag(18)
                        Text("标准").tag(25)
                        Text("大").tag(36)
                    }
                    .pickerStyle(.segmented)
                }

                Section("颜色") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 12) {
                        ForEach(Self.palette, id: \.hex) { swatch in
                            let selected = color == swatch.hex
                            let swatchColor = Color(
                                red: Double((swatch.hex >> 16) & 0xFF) / 255.0,
                                green: Double((swatch.hex >> 8) & 0xFF) / 255.0,
                                blue: Double(swatch.hex & 0xFF) / 255.0
                            )
                            Button {
                                color = swatch.hex
                            } label: {
                                Circle()
                                    .fill(swatchColor)
                                    .frame(width: 28, height: 28)
                                    .overlay {
                                        Circle()
                                            .strokeBorder(
                                                Color.primary.opacity(swatch.hex == 0xFFFFFF ? 0.25 : 0.1),
                                                lineWidth: 1
                                            )
                                    }
                                    .padding(3)
                                    .overlay {
                                        if selected {
                                            Circle()
                                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(swatch.name)色")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 4)
                    .sensoryFeedback(.selection, trigger: color)
                }
            }
            .navigationTitle("发送弹幕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送") {
                        let text = draft
                        let selectedMode = mode
                        let selectedColor = color
                        let selectedFontSize = fontSize
                        guard canSend, !isSending else { return }
                        isSending = true
                        sendError = nil
                        Task {
                            defer { isSending = false }
                            let sent = await viewModel.sendDanmaku(
                                text, in: target, mode: selectedMode, color: selectedColor, fontSize: selectedFontSize
                            )
                            if sent {
                                isDraftFocused = false
                                dismiss()
                            } else if canSend {
                                sendError = viewModel.interactionMessage ?? "发送失败，请重试"
                            }
                        }
                    }
                    .disabled(!canSend || isSending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .errorAlert($sendError, title: "弹幕发送失败")
        .onAppear {
            isDraftFocused = true
        }
        .presentationDetents([.medium, .large])
    }
}

private struct PlayerPadToolbarModifier: ViewModifier {
    let isPadChrome: Bool
    let usesSplitColumns: Bool
    let isPresentedModally: Bool
    let isFullscreen: Bool
    let viewModel: PlayerViewModel
    let coordinator: PlaybackCoordinator
    @Binding var isVideoFilled: Bool
    @Binding var showCommentsInspector: Bool
    let onDismiss: () -> Void
    let onReturnHome: () -> Void
    let onListenInBackground: () -> Void
    let onOpenDanmakuSettings: () -> Void
    let onInspectDanmaku: () -> Void
    let onOpenQueue: () -> Void

    func body(content: Content) -> some View {
        content
            .navigationTitle(viewModel.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: .title)
            .toolbarVisibility(isPadChrome ? .visible : .hidden, for: .navigationBar)
            .toolbarVisibility(.hidden, for: .tabBar)
            .statusBarHidden(isFullscreen)
            .persistentSystemOverlays(isFullscreen ? .hidden : .automatic)
            .toolbar {
                if isPadChrome {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        if isPresentedModally {
                            Button("关闭", systemImage: "xmark", action: onDismiss)
                        } else {
                            Button("返回主页", systemImage: "house", action: onReturnHome)
                        }
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        AirPlayRoutePicker(tintColor: .label)
                            .frame(width: 32, height: 32)
                            .accessibilityLabel("隔空播放")

                        Button(action: onListenInBackground) {
                            Image(systemName: "headphones")
                        }
                        .accessibilityLabel("后台听视频")

                        if viewModel.pip.isSupported {
                            Button {
                                viewModel.pip.toggle()
                            } label: {
                                Image(systemName: viewModel.pip.isActive ? "pip.exit" : "pip.enter")
                            }
                            .disabled(!viewModel.pip.isPossible && !viewModel.pip.isActive)
                            .accessibilityLabel(viewModel.pip.isActive ? "退出画中画" : "画中画")
                        }
                    }

                    ToolbarSpacer(.fixed, placement: .topBarTrailing)

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if usesSplitColumns {
                            Button {
                                withAnimation(.snappy(duration: 0.25)) {
                                    showCommentsInspector.toggle()
                                }
                            } label: {
                                Image(systemName: "sidebar.trailing")
                            }
                            .accessibilityLabel(showCommentsInspector ? "收起推荐栏" : "显示推荐栏")
                        }

                        PlayerOptionsMenu(
                            viewModel: viewModel,
                            isVideoFilled: $isVideoFilled,
                            onOpenDanmakuSettings: onOpenDanmakuSettings,
                            onInspectDanmaku: onInspectDanmaku,
                            onOpenQueue: onOpenQueue
                        )
                    }
                }
            }
    }
}

private struct PlayerSheetsModifier: ViewModifier {
    let viewModel: PlayerViewModel
    let commentModel: CommentViewModel
    let auth: AuthStore
    let commentDetentHeight: CGFloat
    let transitionNamespace: Namespace.ID
    @Binding var selectedTagKeyword: String?
    @Binding var selectedSeasonVideo: VideoCard?
    @Binding var showCommentsSheet: Bool
    @Binding var showLogin: Bool
    @Binding var danmakuComposerTarget: PlayerViewModel.InteractionContext?
    @Binding var showDanmakuSettings: Bool
    @Binding var danmakuSnapshot: PlayerViewModel.DanmakuSnapshot?
    @Binding var showQueueSheet: Bool
    @Binding var showFavPicker: Bool
    @Binding var toastText: String?
    let onSelectQueueVideo: (VideoCard) -> Void

    func body(content: Content) -> some View {
        content
            .navigationDestination(item: $selectedTagKeyword) { keyword in
                SearchView(isRootTab: false, initialKeyword: keyword)
            }
            .navigationDestination(item: $selectedSeasonVideo) { card in
                PlayerView(card: card).id(card.bvid)
            }
            .sheet(isPresented: $showCommentsSheet) {
                PlayerCommentsSheetView(
                    viewModel: viewModel,
                    commentModel: commentModel,
                    detentHeight: commentDetentHeight,
                    onClose: { showCommentsSheet = false }
                )
            }
            .sheet(isPresented: $showLogin) {
                LoginView()
            }
            .sheet(item: $danmakuComposerTarget) { target in
                DanmakuComposer(viewModel: viewModel, target: target)
                    .navigationTransition(.zoom(sourceID: "danmakuSheet", in: transitionNamespace))
            }
            .sheet(isPresented: $showDanmakuSettings) {
                DanmakuSettingsSheet(
                    isDanmakuOn: viewModel.isDanmakuOn,
                    onToggleDanmaku: viewModel.toggleDanmaku,
                    detentHeight: commentDetentHeight,
                    onClose: { showDanmakuSettings = false }
                )
            }
            .onChange(of: viewModel.interactionContext) { _, context in
                if let snapshot = danmakuSnapshot, snapshot.context != context {
                    danmakuSnapshot = nil
                }
            }
            .sheet(item: $danmakuSnapshot) { snapshot in
                DanmakuInspectorSheet(
                    viewModel: viewModel,
                    snapshot: snapshot,
                    isLoggedIn: auth.isLoggedIn,
                    onRequireLogin: {
                        danmakuSnapshot = nil
                        showLogin = true
                    },
                    onFeedback: { message in
                        toastText = message
                    }
                )
            }
            .sheet(isPresented: $showQueueSheet) {
                PlayerQueueSheet(
                    queue: PlaybackQueue.shared,
                    activeBVID: viewModel.activeBVID,
                    onSelect: onSelectQueueVideo
                )
            }
            .sheet(isPresented: $showFavPicker) {
                PlayerFavoriteSheetView(
                    mid: auth.profile?.mid,
                    aid: viewModel.activeAid,
                    onComplete: { Task { await viewModel.refreshFavoriteState() } },
                    onClose: { showFavPicker = false }
                )
                .navigationTransition(.zoom(sourceID: "favoriteSheet", in: transitionNamespace))
            }
            .onChange(of: viewModel.interactionMessage) { _, message in
                if let message {
                    toastText = message
                }
            }
            .onChange(of: toastText) { _, message in
                if message == nil {
                    viewModel.clearMessage()
                }
            }
            .toast($toastText)
    }
}

private struct PlayerQueueSheet: View {
    let queue: PlaybackQueue
    let activeBVID: String
    let onSelect: (VideoCard) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if queue.isEmpty {
                    ContentUnavailableView("播放队列为空", systemImage: "list.bullet.below.rectangle")
                } else {
                    List {
                        ForEach(queue.items.enumerated(), id: \.element.id) { index, item in
                            PlayerQueueRow(
                                index: index,
                                card: item,
                                isCurrent: index == queue.currentIndex || item.bvid == activeBVID
                            ) {
                                if let picked = queue.jump(to: index) {
                                    onSelect(picked)
                                }
                                dismiss()
                            }
                        }
                        .onDelete { offsets in
                            queue.remove(at: offsets)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("\(queue.title) (\(queue.items.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if queue.items.count > 1 {
                        Button("倒序", systemImage: "arrow.up.arrow.down") {
                            queue.reverseOrder()
                        }
                    }
                    if !queue.isEmpty {
                        Button("清空", systemImage: "trash", role: .destructive) {
                            queue.clear()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct PlayerQueueRow: View {
    let index: Int
    let card: VideoCard
    let isCurrent: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Text("\(index + 1)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 24, alignment: .trailing)

                if let coverURL = card.coverURL {
                    RemoteImage(url: coverURL, targetPixelWidth: 160)
                        .frame(width: 64, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(card.title)
                        .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .lineLimit(2)
                    if !card.ownerName.isEmpty {
                        Text(card.ownerName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if isCurrent {
                    Image(systemName: "waveform")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct DanmakuInspectorSheet: View {
    let viewModel: PlayerViewModel
    let snapshot: PlayerViewModel.DanmakuSnapshot
    let isLoggedIn: Bool
    let onRequireLogin: () -> Void
    let onFeedback: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var blockTargetText = ""
    @State private var showBlockAlert = false

    var body: some View {
        NavigationStack {
            Group {
                if snapshot.entries.isEmpty {
                    ContentUnavailableView {
                        Label("附近暂无弹幕", systemImage: "text.bubble")
                    } description: {
                        Text("当前时间 \(Formatters.duration(Int(snapshot.timestamp))) 前后 5 秒内没有弹幕")
                    }
                } else {
                    List {
                        Section {
                            ForEach(snapshot.entries) { entry in
                                let item = entry.danmaku
                                DanmakuInspectorRow(
                                    item: item,
                                    isLiked: viewModel.danmakuLikes.isLiked(item.id, in: snapshot.context),
                                    isPending: viewModel.danmakuLikes.isPending(item.id, in: snapshot.context),
                                    onCopy: {
                                        UIPasteboard.general.string = item.content
                                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                                        onFeedback("已复制弹幕")
                                    },
                                    onToggleLike: {
                                        guard isLoggedIn else {
                                            onRequireLogin()
                                            return
                                        }
                                        Task {
                                            await viewModel.toggleDanmakuLike(item, in: snapshot.context)
                                        }
                                    },
                                    onBlock: {
                                        blockTargetText = item.content
                                        showBlockAlert = true
                                    }
                                )
                            }
                        } header: {
                            Text("\(Formatters.duration(Int(snapshot.timestamp))) 附近共 \(snapshot.totalCount) 条弹幕")
                            if snapshot.totalCount > snapshot.entries.count {
                                Text("显示最接近当前时间的 \(snapshot.entries.count) 条")
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("当前画面弹幕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("屏蔽弹幕关键词", isPresented: $showBlockAlert) {
                TextField("输入要屏蔽的关键词", text: $blockTargetText)
                Button("取消", role: .cancel) {
                    blockTargetText = ""
                }
                Button("加入屏蔽词", role: .destructive) {
                    let word = blockTargetText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !word.isEmpty {
                        if DanmakuSettingsStore.shared.addBlockWord(word) {
                            onFeedback("已屏蔽关键词：\(word)")
                        } else {
                            onFeedback("该关键词已在屏蔽列表中")
                        }
                    }
                    blockTargetText = ""
                }
            } message: {
                Text("可保留整条文本或删减为关键词，立即生效")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct DanmakuInspectorRow: View {
    let item: Danmaku
    let isLiked: Bool
    let isPending: Bool
    let onCopy: () -> Void
    let onToggleLike: () -> Void
    let onBlock: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Formatters.duration(item.progress / 1000))
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())

                Text(item.content)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 16) {
                Button(action: onCopy) {
                    Label("复制", systemImage: "doc.on.doc")
                }
                if item.id > 0 {
                    Button(action: onToggleLike) {
                        Label(isLiked ? "已赞" : "点赞", systemImage: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .foregroundStyle(isLiked ? Color.accentColor : Color.secondary)
                    }
                    .disabled(isPending)
                }
                Button(action: onBlock) {
                    Label("屏蔽词", systemImage: "eye.slash")
                }
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }
}

private struct PlayerCommentsSheetView: View {
    let viewModel: PlayerViewModel
    let commentModel: CommentViewModel
    let detentHeight: CGFloat
    @State private var showLogin = false
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            PlayerCommentsPane(
                viewModel: viewModel,
                commentModel: commentModel,
                showsHeader: false,
                showLogin: $showLogin
            )
            .navigationTitle(commentModel.total > 0 ? "评论 \(Formatters.count(commentModel.total))" : "评论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            Task { await commentModel.changeSort(2) }
                        } label: {
                            if commentModel.sort == 2 {
                                Label("按热度", systemImage: "checkmark")
                            } else {
                                Text("按热度")
                            }
                        }
                        Button {
                            Task { await commentModel.changeSort(0) }
                        } label: {
                            if commentModel.sort == 0 {
                                Label("按时间", systemImage: "checkmark")
                            } else {
                                Text("按时间")
                            }
                        }
                    } label: {
                        Label(commentModel.sort == 2 ? "最热" : "最新", systemImage: "arrow.up.arrow.down")
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: onClose)
                }
            }
        }
        .sheet(isPresented: $showLogin) { LoginView() }
        .presentationDetents([.height(detentHeight)])
        .presentationBackgroundInteraction(.enabled(upThrough: .height(detentHeight)))
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
    }
}

private struct PlayerFavoriteSheetView: View {
    let mid: Int64?
    let aid: Int64?
    let onComplete: () -> Void
    let onClose: () -> Void

    var body: some View {
        if let mid, let aid {
            FavoritePickerSheet(mid: mid, aid: aid, onChanged: onComplete)
        } else {
            NavigationStack {
                ContentUnavailableView {
                    Label("登录已过期", systemImage: "person.crop.circle.badge.exclamationmark")
                } description: {
                    Text("请重新登录后再收藏")
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭", action: onClose)
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }
}
