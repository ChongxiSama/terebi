import AVFoundation
import Foundation
import Observation
import UIKit
import VideoToolbox

enum EndOfPlaybackMode: String, CaseIterable, Identifiable, Sendable, Equatable {
    case pause
    case loop
    case autoNext
    case autoRelated

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pause: return "播完暂停"
        case .loop: return "单集循环"
        case .autoNext: return "列表连播"
        case .autoRelated: return "相关推荐连播"
        }
    }

    var systemImage: String {
        switch self {
        case .pause: return "pause.circle"
        case .loop: return "repeat.1"
        case .autoNext: return "text.line.first.and.arrowtriangle.forward"
        case .autoRelated: return "infinity"
        }
    }
}

@MainActor
@Observable
final class PlayerViewModel: Identifiable {
    private enum PreferenceKeys {
        static let incognitoMode = "privacy.incognitoMode"
        static let defaultPlaybackRate = "player.defaultPlaybackRate"
        static let rememberPlaybackRate = "player.rememberPlaybackRate"
        static let endOfPlaybackMode = "player.endOfPlaybackMode"
    }

    let card: VideoCard
    let bangumiContext: BangumiPlaybackContext?
    let engine = AVPlaybackEngine()
    let pip = PiPSession()
    var onAutoPlayVideo: ((VideoCard) -> Void)?

    private(set) var detail: VideoDetail?
    private(set) var related: [VideoCard] = []
    private(set) var state: LoadState = .idle
    private(set) var playbackError: String?
    private(set) var playURL: PlayURL?
    private(set) var qualityOptions: [QualityOption] = []
    private(set) var currentQuality: QualityOption?
    private var manualQn: Int?
    private var qualityTask: Task<Void, Never>?
    private var qualitySessionID: UUID?
    private var pendingQualityMessage: String?
    private var playerErrorCodes: [String] = []
    private var dashFailure: String?

    var playbackDiagnostics: String? {
        let lines = [dashFailure].compactMap { $0 } + playerErrorCodes
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
    private(set) var currentPage: VideoPageDTO?
    private(set) var currentEpisode: BangumiEpisode?
    private(set) var isPreviewOnly = false
    private(set) var wantsPlayback = false
    private var loadTask: Task<Void, Never>?
    private var nextTask: Task<Void, Never>?
    private var extrasTask: Task<Void, Never>?
    private var isActive = false
    private var playbackCID: Int64?
    private var contentID = UUID()
    private var interactionRequestID = UUID()
    private var initialPage: Int?
    private var playOnReturn = true
    private var resumePosition: Double?
    private var canFallback = false
    private(set) var isReady = false

    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var bufferedTime: Double = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var playbackRate: Float = 1.0
    private(set) var didFinish = false
    private(set) var isHDR = false
    private var preferredAudio: PlaybackAudioQuality?
    private(set) var audioOptions: [PlaybackAudioQuality] = []
    private(set) var currentAudio: PlaybackAudioQuality?
    private(set) var audioBadge: String?
    private(set) var videoAspectRatio: CGFloat = 16.0 / 9.0
    private(set) var currentVolume: Double = 0.8
    private(set) var isMuted = false
    private(set) var isDanmakuOn: Bool
    private(set) var danmakuLikes = DanmakuLikes()

    private(set) var isLiked = false
    private(set) var coinCount = 0
    private(set) var isFollowingAuthor = false
    private(set) var isFavorited = false
    private(set) var interactionMessage: String?

    private(set) var subtitleTracks: [SubtitleTrack] = []
    private(set) var selectedSubtitleTrack: SubtitleTrack?
    private(set) var activeSubtitleText: String?
    private var subtitleCues: [SubtitleCue] = []
    private(set) var chapters: [VideoChapter] = []
    private(set) var cloudResumePrompt: Double?
    private(set) var onlineCountText: String?
    private(set) var videoShot: VideoShotData?
    private(set) var videoTags: [VideoTag] = []
    private(set) var aiSummary: VideoAISummary?
    private(set) var isLoadingAISummary = false
    private var aiSummaryAttempted = false
    private var aiSummaryRequestID = UUID()

    private var sponsorSession: SponsorBlockSession?
    var sponsorSegments: [SponsorSegment] { sponsorSession?.segments ?? [] }
    private(set) var highEnergyPoints: [Double] = []
    private(set) var isIncognito: Bool
    private(set) var endOfPlaybackMode: EndOfPlaybackMode
    private var skippedSegmentIDs: Set<String> = []

    enum SleepTimerMode: Equatable, Hashable {
        case off
        case endOfEpisode
        case minutes(Int)

        var title: String {
            switch self {
            case .off: return "关闭"
            case .endOfEpisode: return "播完本集"
            case .minutes(let m): return "\(m) 分钟后"
            }
        }
    }

    private(set) var sleepTimer: SleepTimerMode = .off
    private var sleepDeadline: Date?

    private var danmakuCID: Int64?
    private var danmakuAID: Int64 = 0
    @ObservationIgnored private var danmakuQueue = DanmakuSegmentQueue()
    @ObservationIgnored private var danmakuTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var danmakuRetry: (deadline: ContinuousClock.Instant, task: Task<Void, Never>)?
    private var seenDanmakuIDs: Set<Int64> = []
    private(set) var danmakuItems: [Danmaku] = []
    private(set) var danmakuRevision = 0
    private(set) var lastSentDanmaku: Danmaku?
    private var subtitleRequestID = UUID()

    init(card: VideoCard, bangumiContext: BangumiPlaybackContext? = nil, initialPage: Int? = nil) {
        self.initialPage = initialPage
        self.card = card
        self.bangumiContext = bangumiContext
        if let ctx = bangumiContext {
            self.currentEpisode = ctx.episodes.first { $0.id == ctx.initialEpisodeId } ?? ctx.episodes.first
        }
        let stored = UserDefaults.standard.object(forKey: PlayerSettings.danmakuEnabledKey) as? Bool
        isDanmakuOn = stored ?? true
        isIncognito = UserDefaults.standard.bool(forKey: PreferenceKeys.incognitoMode)
        endOfPlaybackMode = Self.storedEndOfPlaybackMode()
        let initialRate = Self.storedInitialPlaybackRate()
        playbackRate = initialRate
        engine.setSpeed(initialRate)
        engine.onStateChange = { [weak self] in
            self?.syncEngineState()
        }
        engine.onEndFile = { [weak self] in
            self?.handleEndFile()
        }
        engine.onRemoteAction = { [weak self] in
            self?.nextTask?.cancel()
            self?.didFinish = false
        }
        engine.onItemFailure = { [weak self] codes in
            guard let self, self.isActive else { return }
            for code in codes where !self.playerErrorCodes.contains(code) {
                self.playerErrorCodes.append(code)
            }
        }
        engine.onReady = { [weak self] in
            guard let self, self.isActive else { return }
            self.state = .loaded
            self.isReady = true
            self.playbackError = nil
            self.syncEngineState()
            if let message = self.pendingQualityMessage {
                self.pendingQualityMessage = nil
                self.interactionMessage = self.withPlaybackCode(message)
            } else if let requested = self.preferredAudio, self.audioOptions.contains(requested),
                      let actual = self.currentAudio, actual != requested {
                self.interactionMessage = self.withPlaybackCode("\(requested.rawValue)音轨加载失败，已切换至\(actual.rawValue)")
            } else if !self.playerErrorCodes.isEmpty {
                self.interactionMessage = self.withPlaybackCode("已自动重试并恢复播放")
            }
        }
        engine.onError = { [weak self] message in
            guard let self, self.isActive else { return }
            self.handlePlaybackFailure(message)
        }
    }

    func toggleDanmaku() {
        isDanmakuOn.toggle()
        UserDefaults.standard.set(isDanmakuOn, forKey: PlayerSettings.danmakuEnabledKey)
    }

    var displayTitle: String {
        if let ep = currentEpisode, let ctx = bangumiContext {
            let suffix = [ep.title.isEmpty ? nil : "第\(ep.title)话", ep.longTitle.isEmpty ? nil : ep.longTitle]
                .compactMap { $0 }
                .joined(separator: " ")
            return suffix.isEmpty ? ctx.seasonTitle : "\(ctx.seasonTitle) \(suffix)"
        }
        return detail?.title ?? card.title
    }

    var activeBVID: String {
        if let bvid = currentEpisode?.bvid, !bvid.isEmpty {
            return bvid
        }
        return detail?.bvid ?? card.bvid
    }

    var activeAid: Int64? {
        if let aid = currentEpisode?.aid, aid > 0 {
            return aid
        }
        return detail?.aid ?? card.aid
    }

    var activeCid: Int64? {
        if let cid = currentEpisode?.cid, cid > 0 {
            return cid
        }
        return currentPage?.cid ?? detail?.cid
    }

    var coverURL: URL? {
        currentEpisode?.coverURL ?? detail?.coverURL ?? card.coverURL
    }

    func activate() {
        guard !isActive else { return }
        isActive = true
        refreshPreferences()
        engine.setVideoTrackEnabled(true)
        start(page: currentPage, position: resumePosition, autoplay: playOnReturn)
    }

    func refreshPreferences() {
        isIncognito = UserDefaults.standard.bool(forKey: PreferenceKeys.incognitoMode)
        endOfPlaybackMode = Self.storedEndOfPlaybackMode()
    }

    func setEndOfPlaybackMode(_ mode: EndOfPlaybackMode) {
        endOfPlaybackMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: PreferenceKeys.endOfPlaybackMode)
        interactionMessage = "播完行为：\(mode.title)"
    }

    struct DanmakuSnapshot: Identifiable {
        struct Entry: Identifiable {
            let id: String
            let danmaku: Danmaku
        }

        let id = UUID()
        let context: InteractionContext
        let timestamp: Double
        let totalCount: Int
        let entries: [Entry]

        init(items: [Danmaku], at time: Double, context: InteractionContext) {
            self.context = context
            let millis = Int(exactly: (time * 1000).rounded(.down)) ?? 0
            let nowMs = min(max(0, millis), Int.max - 5_000)
            timestamp = Double(nowMs) / 1000
            let range = max(0, nowMs - 5_000)...(nowMs + 5_000)
            let nearby = items.filter { range.contains($0.progress) && !$0.content.isEmpty }
            totalCount = nearby.count
            let visible = nearby.count <= 80 ? nearby : nearby
                .sorted { abs($0.progress - nowMs) < abs($1.progress - nowMs) }
                .prefix(80)
                .sorted { $0.progress < $1.progress }
            entries = visible.enumerated().map { index, item in
                let key = item.id != 0 ? "\(item.id)" : "local-\(item.progress)-\(index)"
                return Entry(id: key, danmaku: item)
            }
        }
    }

    func currentVisibleDanmakuSnapshot() -> DanmakuSnapshot {
        DanmakuSnapshot(items: danmakuItems, at: currentTime, context: interactionContext)
    }

    struct DanmakuLikes {
        private var context: InteractionContext?
        private var liked: Set<Int64> = []
        private var pending: Set<Int64> = []

        func isLiked(_ id: Int64, in context: InteractionContext) -> Bool {
            self.context == context && liked.contains(id)
        }

        func isPending(_ id: Int64, in context: InteractionContext) -> Bool {
            self.context == context && pending.contains(id)
        }

        mutating func begin(_ id: Int64, in context: InteractionContext) -> Bool? {
            guard id > 0 else { return nil }
            if self.context != context {
                self.context = context
                liked.removeAll()
                pending.removeAll()
            }
            guard pending.insert(id).inserted else { return nil }
            return !liked.contains(id)
        }

        mutating func finish(_ id: Int64, in context: InteractionContext, liked: Bool?) {
            guard self.context == context, pending.remove(id) != nil, let liked else { return }
            if liked { self.liked.insert(id) } else { self.liked.remove(id) }
        }
    }

    func canInteractWithDanmaku(in context: InteractionContext) -> Bool {
        isActive && AuthStore.shared.isLoggedIn && context == interactionContext && (context.cid ?? 0) > 0
    }

    func toggleDanmakuLike(_ item: Danmaku, in context: InteractionContext) async {
        guard !Task.isCancelled, canInteractWithDanmaku(in: context), let cid = context.cid,
              let liked = danmakuLikes.begin(item.id, in: context) else { return }
        var confirmed: Bool?
        defer { danmakuLikes.finish(item.id, in: context, liked: confirmed) }
        do {
            try await BiliAPI.likeDanmaku(cid: cid, dmid: item.id, liked: liked)
            guard isActive, acceptsInteraction(context) else { return }
            confirmed = liked
            interactionMessage = liked ? "已点赞弹幕" : "已取消弹幕点赞"
            successHaptic()
        } catch {
            guard isActive, acceptsInteraction(context) else { return }
            interactionMessage = error.localizedDescription
        }
    }

    func retry() {
        start(page: currentPage, position: resumePosition, autoplay: true)
    }

    func leave() {
        guard isActive else { return }
        isActive = false
        qualityTask?.cancel()
        loadTask?.cancel()
        nextTask?.cancel()
        extrasTask?.cancel()
        sponsorSession = nil
        cancelDanmakuRequests()
        playOnReturn = engine.wantsPlayback || playbackError != nil
        if isReady {
            recordProgress(force: true)
            resumePosition = didFinish ? nil : currentTime
        }
        isReady = false
        state = .idle
        playURL = nil
        engine.stop()
    }

    func close() {
        if pip.isActive { pip.toggle() }
        leave()
    }

    func downloadCurrentVideo() {
        do {
            try DownloadStore.shared.enqueue(
                bvid: activeBVID, cid: activeCid, title: displayTitle,
                episodeID: currentEpisode?.id, quality: currentQuality?.qn ?? 80, audioQuality: currentAudio
            )
            interactionMessage = "已加入离线缓存队列"
        } catch {
            interactionMessage = error.localizedDescription
        }
    }

    func pause() {
        nextTask?.cancel()
        recordProgress(force: true)
        engine.pause()
    }

    func togglePlayPause() {
        guard isActive, isReady else { return }
        nextTask?.cancel()
        if didFinish {
            didFinish = false
            engine.seek(to: 0)
            engine.play()
            return
        }
        engine.togglePlayPause()
    }

    func seek(to seconds: Double) {
        guard isActive, isReady, seconds.isFinite else { return }
        nextTask?.cancel()
        let upper = duration > 0 ? duration : seconds
        let clamped = max(0, min(seconds, upper))
        currentTime = clamped
        didFinish = false
        engine.seek(to: clamped)
        ensureDanmakuSegment(at: clamped)
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        engine.setSpeed(rate)
        if UserDefaults.standard.bool(forKey: PreferenceKeys.rememberPlaybackRate) {
            UserDefaults.standard.set(Double(rate), forKey: PreferenceKeys.defaultPlaybackRate)
        }
    }

    func setVolume(_ value: Double) {
        let clamped = min(1, max(0, value))
        currentVolume = clamped
        engine.setVolume(clamped)
    }

    func toggleMute() {
        isMuted.toggle()
        engine.setMuted(isMuted)
    }

    func selectAudio(_ option: PlaybackAudioQuality) {
        guard isReady, audioOptions.contains(option), let currentQuality else { return }
        qualityTask?.cancel()
        preferredAudio = option
        guard option != currentAudio else { return }
        start(page: currentPage, position: currentTime, autoplay: wantsPlayback, quality: currentQuality.qn)
    }

    func selectQuality(_ option: QualityOption) {
        guard isActive, isReady, qualityOptions.contains(option), let cid = playbackCID,
              qualitySessionID == AuthStore.shared.sessionID else { return }
        qualityTask?.cancel()
        if playURL?.dash?.video.contains(where: { $0.id == option.qn }) == true {
            manualQn = option.qn
            guard option.qn != currentQuality?.qn else { return }
            start(page: currentPage, position: currentTime, autoplay: wantsPlayback, quality: option.qn)
            return
        }
        let context = interactionContext
        qualityTask = Task { [weak self] in
            guard let self else { return }
            do {
                await AuthStore.shared.waitForSessionCookie()
                try Task.checkCancellation()
                let result = try await self.requestPlayURL(cid: cid, qn: option.qn, progressive: false)
                try Task.checkCancellation()
                guard self.isReady, self.interactionContext == context else { return }
                guard self.makeSelection(from: result, qn: option.qn)?.qn == option.qn else {
                    let returned = result.dash?.video.contains { $0.id == option.qn } == true
                    self.interactionMessage = returned
                        ? "\(option.label)音视频流不可用，已保留原画质"
                        : "平台未返回\(option.label)视频流，已保留原画质"
                    return
                }
                self.playURL = result
                self.manualQn = option.qn
                self.start(page: self.currentPage, position: self.currentTime, autoplay: self.wantsPlayback, quality: option.qn)
            } catch {
                guard !Task.isCancelled, self.isReady, self.interactionContext == context else { return }
                self.interactionMessage = "切换\(option.label)失败：\(error.localizedDescription)"
            }
        }
    }

    private func requestPlayURL(cid: Int64, qn: Int, progressive: Bool) async throws -> PlayURL {
        if let ep = currentEpisode {
            return try await BiliAPI.pgcPlayURL(epId: ep.id, cid: cid, qn: qn, fnval: progressive ? 1 : 4048)
        }
        if progressive {
            return try await BiliAPI.playURL(bvid: activeBVID, cid: cid, qn: min(qn, 80), fnval: 1, platform: "html5")
        }
        return try await BiliAPI.playURL(bvid: activeBVID, cid: cid, qn: qn, fnval: 4048)
    }

    func reloadStreams() {
        guard isActive else { return }
        extrasTask?.cancel()
        start(page: currentPage, position: isReady ? currentTime : resumePosition, autoplay: wantsPlayback || playbackError != nil)
    }

    func selectPage(_ page: VideoPageDTO) {
        guard isActive, page.cid != currentPage?.cid else { return }
        start(page: page, position: nil, autoplay: true)
    }

    func selectEpisode(_ episode: BangumiEpisode) {
        guard isActive, episode.id != currentEpisode?.id else { return }
        if isReady { recordProgress(force: true) }
        currentEpisode = episode
        detail = nil
        videoTags = []
        aiSummary = nil
        aiSummaryAttempted = false
        start(page: nil, position: nil, autoplay: true)
    }

    func loadAISummaryIfNeeded() async {
        guard aiSummary == nil, !isLoadingAISummary, !aiSummaryAttempted else { return }
        guard let cid = activeCid, let upMid = detail?.owner?.mid else { return }
        let request = UUID()
        let content = contentID
        let bvid = activeBVID
        aiSummaryRequestID = request
        isLoadingAISummary = true
        aiSummaryAttempted = true
        defer {
            if aiSummaryRequestID == request { isLoadingAISummary = false }
        }
        let summary = await BiliAPI.aiSummary(bvid: bvid, cid: cid, upMid: upMid)
        guard aiSummaryRequestID == request, contentID == content,
              activeCid == cid, activeBVID == bvid, !Task.isCancelled else { return }
        aiSummary = summary
    }

    struct InteractionContext: Equatable, Identifiable {
        var id: UUID { contentID }
        let sessionID: UUID
        let contentID: UUID
        let bvid: String
        let cid: Int64?
    }

    var interactionContext: InteractionContext {
        InteractionContext(
            sessionID: AuthStore.shared.sessionID, contentID: contentID, bvid: activeBVID, cid: activeCid
        )
    }

    private func acceptsInteraction(_ context: InteractionContext) -> Bool {
        !Task.isCancelled && AuthStore.shared.isLoggedIn && context == interactionContext
    }

    func refreshInteractions() async {
        let request = UUID()
        interactionRequestID = request
        isLiked = false
        coinCount = 0
        isFollowingAuthor = false
        isFavorited = false
        isInWatchLater = false
        guard AuthStore.shared.isLoggedIn else { return }
        let context = interactionContext
        let bvid = context.bvid
        if let aid = activeAid, let relation = try? await BiliAPI.videoRelation(bvid: bvid, aid: aid) {
            guard acceptsInteraction(context), interactionRequestID == request else { return }
            isLiked = relation.like ?? false
            coinCount = relation.coin?.value ?? 0
            isFavorited = relation.favorite ?? false
        } else {
            guard acceptsInteraction(context), interactionRequestID == request else { return }
            if let liked = try? await BiliAPI.hasLiked(bvid: bvid) {
                guard acceptsInteraction(context), interactionRequestID == request else { return }
                isLiked = liked
            }
            guard acceptsInteraction(context), interactionRequestID == request else { return }
            if let coins = try? await BiliAPI.coinedCount(bvid: bvid) {
                guard acceptsInteraction(context), interactionRequestID == request else { return }
                coinCount = coins
            }
            guard acceptsInteraction(context), interactionRequestID == request else { return }
            await refreshFavoriteState()
        }
        guard acceptsInteraction(context), interactionRequestID == request else { return }
        if let mid = detail?.owner?.mid {
            let following = (try? await BiliAPI.isFollowing(mid: mid)) ?? false
            guard acceptsInteraction(context), interactionRequestID == request else { return }
            isFollowingAuthor = following
        }
        guard acceptsInteraction(context), interactionRequestID == request else { return }
        await refreshWatchLaterState()
    }

    func refreshFavoriteState() async {
        guard AuthStore.shared.isLoggedIn, let aid = activeAid else {
            isFavorited = false
            return
        }
        let context = interactionContext
        let request = interactionRequestID
        if let relation = try? await BiliAPI.videoRelation(bvid: context.bvid, aid: aid) {
            guard acceptsInteraction(context), interactionRequestID == request else { return }
            isFavorited = relation.favorite ?? false
        }
    }

    func toggleLike() async {
        guard AuthStore.shared.isLoggedIn else {
            interactionMessage = "请先登录"
            return
        }
        let target = !isLiked
        let context = interactionContext
        interactionRequestID = UUID()
        do {
            try await BiliAPI.setLiked(bvid: activeBVID, liked: target)
            guard acceptsInteraction(context) else { return }
            isLiked = target
            successHaptic()
        } catch {
            guard acceptsInteraction(context) else { return }
            interactionMessage = error.localizedDescription
        }
    }

    func addCoin(count: Int) async {
        guard AuthStore.shared.isLoggedIn else {
            interactionMessage = "请先登录"
            return
        }
        let context = interactionContext
        interactionRequestID = UUID()
        do {
            try await BiliAPI.addCoins(bvid: activeBVID, count: count)
            guard acceptsInteraction(context) else { return }
            coinCount = min(2, coinCount + count)
            successHaptic()
        } catch {
            guard acceptsInteraction(context) else { return }
            interactionMessage = error.localizedDescription
        }
    }

    private(set) var isInWatchLater = false

    func refreshWatchLaterState() async {
        guard AuthStore.shared.isLoggedIn else {
            isInWatchLater = false
            return
        }
        let context = interactionContext
        let request = interactionRequestID
        let target = context.bvid
        var found = false
        for page in 1...5 {
            guard let list = try? await BiliAPI.watchLater(page: page, pageSize: 100) else { break }
            guard acceptsInteraction(context), interactionRequestID == request else { return }
            if list.contains(where: { $0.bvid == target }) {
                found = true
                break
            }
            if list.count < 100 { break }
        }
        guard acceptsInteraction(context), interactionRequestID == request else { return }
        isInWatchLater = found
    }

    func toggleWatchLater() async {
        guard AuthStore.shared.isLoggedIn else {
            interactionMessage = "请先登录"
            return
        }
        let context = interactionContext
        interactionRequestID = UUID()
        do {
            if isInWatchLater {
                guard let aid = activeAid else {
                    interactionMessage = "视频信息尚未加载完成"
                    return
                }
                try await BiliAPI.removeWatchLater(aid: aid)
                guard acceptsInteraction(context) else { return }
                isInWatchLater = false
                interactionMessage = "已移出稍后再看"
            } else {
                try await BiliAPI.addWatchLater(bvid: activeBVID)
                guard acceptsInteraction(context) else { return }
                isInWatchLater = true
                interactionMessage = "已加入稍后再看"
            }
            successHaptic()
        } catch {
            guard acceptsInteraction(context) else { return }
            interactionMessage = error.localizedDescription
        }
    }

    func tripleAction() async {
        guard AuthStore.shared.isLoggedIn else {
            interactionMessage = "请先登录"
            return
        }
        let context = interactionContext
        interactionRequestID = UUID()
        do {
            let result = try await BiliAPI.tripleLike(bvid: activeBVID)
            guard acceptsInteraction(context) else { return }
            if result.liked { isLiked = true }
            if result.coined { coinCount = max(coinCount, 2) }
            if result.favorited { isFavorited = true }
            interactionMessage = "已一键三连"
            successHaptic()
        } catch {
            guard acceptsInteraction(context) else { return }
            interactionMessage = error.localizedDescription
        }
    }

    func sendDanmaku(
        _ text: String, in context: InteractionContext, mode: Int = 1, color: UInt32 = 0xFFFFFF, fontSize: Int = 25
    ) async -> Bool {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, message.count <= 100 else { return false }
        guard !Task.isCancelled, canInteractWithDanmaku(in: context), let cid = context.cid,
              let progressMs = Int(exactly: (currentTime * 1000).rounded(.down)), progressMs >= 0 else { return false }
        let targetBVID = context.bvid.isEmpty ? card.bvid : context.bvid

        do {
            try await BiliAPI.sendDanmaku(
                cid: cid,
                bvid: targetBVID,
                message: message,
                progressMs: progressMs,
                mode: mode,
                color: color,
                fontSize: fontSize
            )
            guard isActive, acceptsInteraction(context) else { return true }
            let sent = Danmaku(
                id: -Int64(Date().timeIntervalSince1970 * 1_000_000),
                progress: progressMs,
                mode: mode,
                fontSize: fontSize,
                color: color,
                content: message,
                weight: 10,
                isSelf: true
            )
            mergeDanmaku([sent])
            lastSentDanmaku = sent
            interactionMessage = "弹幕已发送"
            successHaptic()
            return true
        } catch {
            guard isActive, acceptsInteraction(context) else { return false }
            interactionMessage = error.localizedDescription
            return false
        }
    }

    func toggleFollow() async {
        guard AuthStore.shared.isLoggedIn else {
            interactionMessage = "请先登录"
            return
        }
        guard let mid = detail?.owner?.mid else { return }
        let target = !isFollowingAuthor
        let context = interactionContext
        interactionRequestID = UUID()
        do {
            try await BiliAPI.setFollowing(mid: mid, following: target)
            guard acceptsInteraction(context) else { return }
            isFollowingAuthor = target
            successHaptic()
        } catch {
            guard acceptsInteraction(context) else { return }
            interactionMessage = error.localizedDescription
        }
    }

    private func successHaptic() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func clearMessage() {
        interactionMessage = nil
    }

    private func start(
        page: VideoPageDTO?, position: Double?, autoplay: Bool, quality: Int? = nil,
        progressive: Bool = false, recovering: Bool = false
    ) {
        guard isActive else { return }
        qualityTask?.cancel()
        loadTask?.cancel()
        nextTask?.cancel()
        if isReady { recordProgress(force: true) }
        let targetCID = currentEpisode?.cid ?? page?.cid ?? detail?.cid
        let samePage = targetCID != nil && targetCID == playbackCID
        let session = AuthStore.shared.sessionID
        let canReuse = samePage && qualitySessionID == session
        let cached = canReuse && quality != nil ? playURL : nil
        let retryOptions = canReuse && progressive ? qualityOptions : []
        if !recovering || !canReuse {
            playerErrorCodes = []
            dashFailure = nil
        }
        pendingQualityMessage = nil
        qualityOptions = []
        currentQuality = nil
        playbackCID = targetCID
        if !samePage {
            contentID = UUID()
            danmakuLikes = DanmakuLikes()
            interactionRequestID = UUID()
            aiSummaryRequestID = UUID()
            aiSummary = nil
            aiSummaryAttempted = false
            isLoadingAISummary = false
            subtitleRequestID = UUID()
            selectedSubtitleTrack = nil
            isLiked = false
            coinCount = 0
            isFollowingAuthor = false
            isFavorited = false
            isInWatchLater = false
            resetDanmaku()
            extrasTask?.cancel()
            subtitleCues = []
            subtitleTracks = []
            chapters = []
            cloudResumePrompt = nil
            sponsorSession = nil
            highEnergyPoints = []
            onlineCountText = nil
            videoShot = nil
        }
        isReady = false
        canFallback = false
        isPreviewOnly = false
        audioOptions = []
        currentAudio = nil
        audioBadge = nil
        engine.stop(closeProxy: false)
        state = .loading
        didFinish = false
        playbackError = nil
        currentPage = page
        currentTime = position ?? 0
        resumePosition = position
        duration = 0
        bufferedTime = 0
        lastSavedProgress = 0
        lastCloudReportAt = .distantPast
        playURL = nil
        activeSubtitleText = nil
        engine.claimPlayback()
        if autoplay { engine.play() }
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                await AuthStore.shared.waitForSessionCookie()
                try Task.checkCancellation()
                let episode = self.currentEpisode
                if self.detail == nil {
                    let targetBVID = (episode?.bvid.isEmpty == false ? episode?.bvid : nil) ?? self.card.bvid
                    if !targetBVID.isEmpty {
                        if episode != nil {
                            let detail = try? await BiliAPI.detail(bvid: targetBVID)
                            try Task.checkCancellation()
                            self.detail = detail
                        } else {
                            let detail = try await BiliAPI.detail(bvid: targetBVID)
                            try Task.checkCancellation()
                            self.detail = detail
                            let saved = HistoryStore.shared.entries.first { $0.bvid == detail.bvid }
                            let requestedPage = self.initialPage
                            self.initialPage = nil
                            self.currentPage = Self.initialPlaybackPage(
                                pages: detail.pages ?? [], requestedPage: requestedPage, savedCID: saved?.cid
                            )
                            if let ratio = self.currentPage?.dimension?.aspectRatio ?? detail.dimension?.aspectRatio {
                                self.applyVideoAspectRatio(ratio)
                            }
                            if requestedPage == nil, let saved, !saved.isFinished, saved.progress > 5,
                               saved.cid == nil || saved.cid == self.currentPage?.cid || saved.cid == detail.cid {
                                self.resumePosition = saved.progress
                            }
                        }
                    }
                } else if let ratio = self.currentPage?.dimension?.aspectRatio ?? self.detail?.dimension?.aspectRatio {
                    self.applyVideoAspectRatio(ratio)
                }
                let cid: Int64
                if let ep = episode, ep.cid > 0 {
                    cid = ep.cid
                } else if let pageCid = self.currentPage?.cid {
                    cid = pageCid
                } else if let detailCid = self.detail?.cid {
                    cid = detailCid
                } else {
                    throw PlaybackError.noStream
                }
                self.playbackCID = cid
                let preferred = quality ?? self.manualQn ?? PlayerSettings.preferredQn
                let qn = preferred > 0 ? preferred : PlayerSettings.maxQn
                let result: PlayURL
                if let cached, !progressive, self.makeSelection(from: cached, qn: qn)?.qn == qn {
                    result = cached
                } else {
                    result = try await self.requestPlayURL(cid: cid, qn: qn, progressive: progressive)
                }
                try Task.checkCancellation()
                guard session == AuthStore.shared.sessionID else { return }
                self.qualitySessionID = session
                self.isPreviewOnly = result.isPreview == 1
                self.canFallback = !progressive && (result.dash != nil || result.durl?.isEmpty != false)
                guard let selection = self.makeSelection(from: result, qn: preferred) else {
                    self.qualityOptions = Self.availableQualities(result, selected: 0)
                    throw PlaybackError.noStream
                }
                if self.currentPage?.dimension?.aspectRatio == nil && self.detail?.dimension?.aspectRatio == nil,
                   let w = selection.width, let h = selection.height, w > 0, h > 0 {
                    self.applyVideoAspectRatio(CGFloat(w) / CGFloat(h))
                }
                self.playURL = result
                self.audioOptions = (try? result.dash?.audioTracks().map(\.quality)) ?? []
                self.qualityOptions = Self.availableQualities(result, selected: selection.qn, retryOptions: retryOptions)
                self.currentQuality = self.qualityOptions.first { $0.qn == selection.qn }
                if progressive {
                    self.pendingQualityMessage = "\(self.dashFailure ?? "DASH 播放失败")，已回退至\(self.currentQuality?.label ?? "兼容模式")"
                }
                self.engine.setVolume(self.currentVolume)
                self.engine.setMuted(self.isMuted)
                try await self.engine.load(
                    videoCandidates: selection.videoCandidates, audioTracks: selection.audioTracks,
                    videoBandwidth: selection.bandwidth, videoCodecs: selection.codecs, frameRate: selection.frameRate,
                    dolbyVision: selection.qn == 126,
                    width: selection.width, height: selection.height, startAt: self.resumePosition,
                    progressive: result.dash?.video.isEmpty == false ? nil : result
                )
                try Task.checkCancellation()
                let aid = episode.flatMap { $0.aid > 0 ? $0.aid : nil } ?? self.detail?.aid ?? 0
                let total = Double(self.currentPage?.duration?.value ?? self.detail?.duration?.value ?? 0)
                self.loadDanmaku(cid: cid, aid: aid, duration: total)
                if !samePage || cached == nil {
                    self.loadExtras(cid: cid, pgcClips: result.clipInfoList ?? [])
                }
                if self.related.isEmpty, episode == nil, let bvid = self.detail?.bvid {
                    let related = try? await BiliAPI.related(bvid: bvid)
                    try Task.checkCancellation()
                    self.related = related ?? []
                }
                await self.refreshInteractions()
            } catch {
                guard !Task.isCancelled else { return }
                self.handlePlaybackFailure(error.localizedDescription)
            }
        }
    }

    private func withPlaybackCode(_ message: String) -> String {
        guard let first = playerErrorCodes.first else { return message }
        return "\(message)\n\(first)"
    }

    private func handlePlaybackFailure(_ message: String) {
        guard canFallback else {
            fail(withPlaybackCode(message))
            return
        }
        if dashFailure == nil {
            let quality = currentQuality?.label ?? "DASH"
            dashFailure = playerErrorCodes.isEmpty ? "\(quality) · \(message)" : "\(quality) 播放失败"
        }
        let position = engine.pendingSeekTime ?? (isReady || currentTime > 0 ? currentTime : resumePosition)
        if var play = playURL, let qn = currentQuality?.qn, let streams = play.dash?.video,
           let alternative = Self.alternateVideos(in: streams, qn: qn) {
            play.dash?.video = alternative
            playURL = play
            start(page: currentPage, position: position, autoplay: engine.wantsPlayback, quality: qn, recovering: true)
        } else {
            start(page: currentPage, position: position, autoplay: engine.wantsPlayback, progressive: true, recovering: true)
        }
    }

    static func alternateVideos(
        in streams: [DASHStream], qn: Int, supportsAV1: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    ) -> [DASHStream]? {
        guard let failed = preferredVideo(in: streams, qn: qn, supportsAV1: supportsAV1), failed.id == qn else { return nil }
        let remaining = streams.filter { $0.id != qn || $0.baseURL != failed.baseURL || $0.backupURL != failed.backupURL }
        guard preferredVideo(in: remaining, qn: qn, supportsAV1: supportsAV1)?.id == qn else { return nil }
        return remaining
    }

    private func fail(_ message: String) {
        if isReady { resumePosition = currentTime }
        canFallback = false
        isReady = false
        engine.pause()
        playbackError = message
        state = .failed(message)
    }

    func selectSubtitle(_ track: SubtitleTrack?) async {
        let token = UUID()
        subtitleRequestID = token
        selectedSubtitleTrack = track
        subtitleCues = []
        activeSubtitleText = nil
        guard let track else { return }
        let cues = await BiliAPI.subtitleCues(from: track.url)
        guard subtitleRequestID == token, selectedSubtitleTrack?.id == track.id else { return }
        subtitleCues = cues
        updateActiveSubtitle(at: currentTime)
    }

    func setSleepTimer(_ mode: SleepTimerMode) {
        sleepTimer = mode
        switch mode {
        case .off, .endOfEpisode:
            sleepDeadline = nil
        case .minutes(let mins):
            sleepDeadline = Date().addingTimeInterval(TimeInterval(mins * 60))
        }
        interactionMessage = mode == .off ? "已关闭定时" : "定时关闭：\(mode.title)"
    }

    func jumpToCloudResume() {
        guard let target = cloudResumePrompt else { return }
        cloudResumePrompt = nil
        seek(to: target)
    }

    func dismissCloudResume() {
        cloudResumePrompt = nil
    }

    private func loadExtras(cid: Int64, pgcClips: [ClipInfoDTO] = []) {
        subtitleTracks = []
        selectedSubtitleTrack = nil
        subtitleCues = []
        activeSubtitleText = nil
        chapters = []
        cloudResumePrompt = nil
        skippedSegmentIDs = []
        highEnergyPoints = []
        onlineCountText = nil
        videoShot = nil
        extrasTask?.cancel()

        let bvid = activeBVID
        sponsorSession = SponsorBlockSession(bvid: bvid, pgcClips: pgcClips)
        let hasLocalResume = resumePosition != nil
        let shouldLoadTags = videoTags.isEmpty && !bvid.isEmpty
        extrasTask = Task { @MainActor [weak self] in
            guard let self else { return }
            async let extrasResult = bvid.isEmpty ? PlayerExtras.empty : BiliAPI.playerExtras(bvid: bvid, cid: cid)
            async let highEnergyTask = BiliAPI.highEnergyCurve(cid: cid)
            async let onlineTask = bvid.isEmpty ? nil : BiliAPI.onlineCount(bvid: bvid, cid: cid)
            async let shotTask = bvid.isEmpty ? nil : BiliAPI.videoShot(bvid: bvid, cid: cid)
            async let tagsTask = shouldLoadTags ? BiliAPI.videoTags(bvid: bvid) : self.videoTags
            let (extras, highEnergy, online, shot, tags) = await (
                extrasResult,
                highEnergyTask,
                onlineTask,
                shotTask,
                tagsTask
            )
            guard !Task.isCancelled, self.activeCid == cid else { return }
            self.subtitleTracks = extras.subtitles
            self.chapters = extras.chapters
            self.highEnergyPoints = highEnergy
            self.onlineCountText = online
            self.videoShot = shot
            if shouldLoadTags { self.videoTags = tags }

            if !hasLocalResume,
               extras.lastPlayCid == cid,
               let seconds = extras.lastPlayTimeSeconds,
               seconds > 5 {
                let total = self.duration > 0
                    ? self.duration
                    : Double(self.currentPage?.duration?.value ?? self.detail?.duration?.value ?? 0)
                if total <= 0 || total - seconds > 10 {
                    self.cloudResumePrompt = seconds
                }
            }
        }
    }

    private func updateActiveSubtitle(at time: Double) {
        guard !subtitleCues.isEmpty else {
            if activeSubtitleText != nil { activeSubtitleText = nil }
            return
        }
        let found = subtitleCues.first { time >= $0.from && time <= $0.to }?.content
        if activeSubtitleText != found {
            activeSubtitleText = found
        }
    }

    @MainActor
    @Observable
    final class SponsorBlockSession {
        private(set) var segments: [SponsorSegment]
        @ObservationIgnored private(set) var request: Task<Void, Never>?
        @ObservationIgnored private var observer: NSObjectProtocol?

        init(
            bvid: String, pgcClips: [ClipInfoDTO], defaults: UserDefaults = .standard,
            fetch: @escaping @MainActor (String) async -> [SponsorSegment] = SponsorBlockClient.segments
        ) {
            let clips = pgcClips.enumerated().compactMap { idx, clip -> SponsorSegment? in
                guard let start = clip.start, let end = clip.end, end > start + 1 else { return nil }
                let cat = (clip.clipType ?? "").uppercased().contains("ED") ? "outro" : "intro"
                return SponsorSegment(id: "pgc-\(idx)-\(start)", start: start, end: end, category: cat)
            }.sorted { $0.start < $1.start }
            segments = clips
            guard !bvid.isEmpty else { return }

            let refresh: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                guard PlayerSettings.allowsSponsorBlockLookup(in: defaults) else {
                    guard let request = self.request else { return }
                    request.cancel()
                    self.request = nil
                    self.segments = clips
                    return
                }
                guard self.request == nil else { return }
                self.request = Task { [weak self] in
                    guard !Task.isCancelled, PlayerSettings.allowsSponsorBlockLookup(in: defaults) else { return }
                    let remote = await fetch(bvid)
                    guard !Task.isCancelled, PlayerSettings.allowsSponsorBlockLookup(in: defaults) else { return }
                    self?.segments = (clips + remote).sorted { $0.start < $1.start }
                }
            }
            observer = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
            ) { _ in
                MainActor.assumeIsolated { refresh() }
            }
            refresh()
        }

        deinit {
            request?.cancel()
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }

    private func checkSponsorSkip(at time: Double) {
        guard PlayerSettings.sponsorBlockEnabled, isPlaying else { return }
        for seg in sponsorSegments where !skippedSegmentIDs.contains(seg.id) {
            if time >= seg.start && time < seg.end - 0.5 {
                skippedSegmentIDs.insert(seg.id)
                seek(to: seg.end)
                interactionMessage = "已跳过\(seg.displayTitle)"
                break
            }
        }
    }

    private func checkSleepTimer() {
        guard let deadline = sleepDeadline, Date() >= deadline else { return }
        sleepDeadline = nil
        sleepTimer = .off
        pause()
        interactionMessage = "定时已到，已暂停播放"
    }

    struct DanmakuSegmentQueue {
        private let prefetchLimit = 3
        private(set) var requestID = UUID()
        private(set) var current = 1
        private var total = 0
        private var pending: [Int] = []
        private var loaded: Set<Int> = []
        private var inFlight: Set<Int> = []
        private(set) var retries: [Int: (delay: Int, deadline: ContinuousClock.Instant)] = [:]

        var retryDeadline: ContinuousClock.Instant? {
            guard inFlight.count <= prefetchLimit, !inFlight.contains(current) else { return nil }
            return retries[current]?.deadline
        }

        mutating func cancel() {
            requestID = UUID()
            total = 0
            pending.removeAll()
            inFlight.removeAll()
            retries.removeAll()
        }

        mutating func claim(at time: Double, duration: Double, now: ContinuousClock.Instant = .now) -> [Int] {
            let count = max(total, BiliAPI.danmakuSegmentCount(for: duration))
            let offset = time.isFinite ? max(0, time) / BiliAPI.danmakuSegmentLength : 0
            current = 1 + Int(min(Double(count - 1), offset))
            if count > total {
                total = count
                pending = (0..<count).map { (current - 1 + $0) % count + 1 }
            }

            var requests: [Int] = []
            if inFlight.count <= prefetchLimit, !loaded.contains(current), (retries[current]?.deadline ?? now) <= now,
               inFlight.insert(current).inserted {
                requests.append(current)
            }
            guard !loaded.isEmpty || !retries.isEmpty else { return requests }
            while inFlight.count < prefetchLimit, !pending.isEmpty {
                let index = pending.removeFirst()
                guard !loaded.contains(index), retries[index] == nil, inFlight.insert(index).inserted else { continue }
                requests.append(index)
            }
            return requests
        }

        mutating func finish(
            _ index: Int, requestID: UUID, success: Bool, now: ContinuousClock.Instant = .now
        ) -> Bool {
            guard requestID == self.requestID, inFlight.remove(index) != nil else { return false }
            if success {
                loaded.insert(index)
                retries[index] = nil
            } else {
                let delay = min(30, (retries[index]?.delay ?? 1) * 2)
                retries[index] = (delay, now + .seconds(delay))
            }
            return true
        }
    }

    private func mergeDanmaku(_ incoming: [Danmaku]) {
        guard !incoming.isEmpty else { return }
        var appended: [Danmaku] = []
        appended.reserveCapacity(incoming.count)
        for item in incoming {
            if item.id != 0 {
                if seenDanmakuIDs.insert(item.id).inserted {
                    appended.append(item)
                }
            } else {
                appended.append(item)
            }
        }
        guard !appended.isEmpty else { return }
        danmakuItems.append(contentsOf: appended)
        danmakuItems.sort {
            if $0.progress != $1.progress { return $0.progress < $1.progress }
            return $0.weight > $1.weight
        }
        danmakuRevision += 1
    }

    private func cancelDanmakuRequests() {
        danmakuQueue.cancel()
        danmakuRetry?.task.cancel()
        danmakuRetry = nil
        for task in danmakuTasks.values { task.cancel() }
        danmakuTasks.removeAll()
    }

    private func resetDanmaku() {
        cancelDanmakuRequests()
        danmakuCID = nil
        danmakuAID = 0
        danmakuQueue = DanmakuSegmentQueue()
        seenDanmakuIDs.removeAll()
        danmakuItems = []
        lastSentDanmaku = nil
        danmakuRevision += 1
    }

    private var danmakuPosition: Double {
        isReady ? currentTime : (resumePosition ?? currentTime)
    }

    private func scheduleDanmakuRetry() {
        let deadline = danmakuQueue.retryDeadline
        guard danmakuRetry?.deadline != deadline else { return }
        danmakuRetry?.task.cancel()
        danmakuRetry = nil
        guard let deadline else { return }
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self, !Task.isCancelled else { return }
            self.danmakuRetry = nil
            self.ensureDanmakuSegment(at: self.danmakuPosition)
        }
        danmakuRetry = (deadline, task)
    }

    private func ensureDanmakuSegment(at timeSeconds: Double, duration: Double? = nil) {
        guard let cid = danmakuCID, danmakuAID > 0 else { return }
        let aid = danmakuAID
        let token = danmakuQueue.requestID
        let indices = danmakuQueue.claim(at: timeSeconds, duration: duration ?? self.duration)
        scheduleDanmakuRetry()
        for index in indices {
            let isFirstAttempt = danmakuQueue.retries[index] == nil
            danmakuTasks[index] = Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                let items = try? await BiliAPI.danmakuSegment(cid: cid, aid: aid, index: index)
                guard let self, !Task.isCancelled,
                      self.danmakuQueue.finish(index, requestID: token, success: items != nil) else { return }
                self.danmakuTasks[index] = nil
                if let items {
                    self.mergeDanmaku(items)
                } else if isFirstAttempt, index == self.danmakuQueue.current {
                    self.interactionMessage = "弹幕加载失败"
                }
                self.ensureDanmakuSegment(at: self.danmakuPosition)
            }
        }
    }

    private func loadDanmaku(cid: Int64, aid: Int64, duration: Double) {
        guard cid > 0, aid > 0 else { return }
        if let previous = danmakuCID, previous != cid {
            resetDanmaku()
        }
        danmakuCID = cid
        danmakuAID = aid
        let startSec = max(currentTime, resumePosition ?? 0)
        ensureDanmakuSegment(at: startSec, duration: max(duration, self.duration, engine.duration))
    }

    private func makeSelection(from play: PlayURL, qn: Int?) -> StreamSelection? {
        if let dash = play.dash, !dash.video.isEmpty {
            guard let video = Self.preferredVideo(in: dash.video, qn: qn) else { return nil }
            let videoCandidates = ([video.baseURL] + (video.backupURL ?? []))
                .compactMap(PlaybackBuilder.mediaURL)
            guard !videoCandidates.isEmpty else { return nil }

            guard let audioTracks = try? dash.audioTracks(preferred: preferredAudio) else { return nil }

            return StreamSelection(
                videoCandidates: videoCandidates,
                audioTracks: audioTracks,
                qn: video.id,
                bandwidth: video.bandwidth ?? 2_000_000,
                codecs: video.codecs,
                frameRate: video.frameRate,
                width: video.width,
                height: video.height
            )
        }

        if let segment = play.durl?.first,
           let raw = segment.url {
            let candidates = ([raw] + (segment.backupURL ?? []))
                .compactMap(PlaybackBuilder.mediaURL)
            guard !candidates.isEmpty else { return nil }
            return StreamSelection(
                videoCandidates: candidates,
                audioTracks: [],
                qn: play.quality ?? 0,
                bandwidth: 2_000_000,
                codecs: nil,
                frameRate: nil,
                width: nil,
                height: nil
            )
        }

        return nil
    }

    static func preferredVideo(in streams: [DASHStream], qn: Int?, supportsAV1: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) -> DASHStream? {
        let candidates = playableVideos(streams, supportsAV1: supportsAV1).sorted(by: isBetter)
        return candidates.first { $0.id == qn } ?? candidates.first
    }

    private static func playableVideos(_ streams: [DASHStream], supportsAV1: Bool) -> [DASHStream] {
        streams.filter { stream in
            let codec = stream.codecs?.prefix(4).lowercased()
            let isAV1 = stream.codecid == 13 || codec == "av01" || codec == "dav1"
            guard stream.id > 0, !isAV1 || supportsAV1 else { return false }
            return PlaybackBuilder.mediaURL(stream.baseURL) != nil
                || stream.backupURL?.contains(where: { PlaybackBuilder.mediaURL($0) != nil }) == true
        }
    }

    private static func isBetter(_ lhs: DASHStream, _ rhs: DASHStream) -> Bool {
        let lhsHeight = lhs.height ?? 0
        let rhsHeight = rhs.height ?? 0
        if lhsHeight != rhsHeight {
            return lhsHeight > rhsHeight
        }
        if lhs.id != rhs.id { return lhs.id > rhs.id }
        if codecRank(lhs) != codecRank(rhs) { return codecRank(lhs) > codecRank(rhs) }
        let lhsBandwidth = lhs.bandwidth ?? 0
        let rhsBandwidth = rhs.bandwidth ?? 0
        if lhsBandwidth != rhsBandwidth {
            return lhsBandwidth > rhsBandwidth
        }
        return false
    }

    private static func codecRank(_ stream: DASHStream) -> Int {
        if stream.id == 126 {
            switch stream.codecs?.prefix(4).lowercased() {
            case "dvh1": return 5
            case "hvc1": return 4
            case "dvhe", "hev1": return 3
            case "dav1", "av01": return 2
            default: return stream.codecid == 12 ? 3 : 1
            }
        }
        switch stream.codecid {
        case 12, 13: return 1
        case 7: return 2
        default: return 0
        }
    }

    static func availableQualities(
        _ play: PlayURL, selected: Int, retryOptions: [QualityOption] = [],
        supportsAV1: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    ) -> [QualityOption] {
        let streams = play.dash?.video ?? []
        var ids = Set(playableVideos(streams, supportsAV1: supportsAV1).map(\.id))
        let unavailable = Set(streams.map(\.id)).subtracting(ids)
        var descriptions: [Int: String] = [:]
        let qns = play.acceptQuality ?? []
        let labels = play.acceptDescription ?? []
        if qns.count == labels.count {
            for (qn, label) in zip(qns, labels) where !label.isEmpty && descriptions[qn] == nil {
                descriptions[qn] = label
            }
        }
        if retryOptions.isEmpty {
            ids.formUnion(qns)
            for format in play.supportFormats ?? [] {
                guard let qn = format.quality else { continue }
                ids.insert(qn)
                if let label = format.newDescription ?? format.displayDesc, !label.isEmpty {
                    descriptions[qn] = label
                }
            }
        } else {
            for option in retryOptions {
                ids.insert(option.qn)
                descriptions[option.qn] = option.label
            }
        }
        ids.subtract(unavailable)
        if selected > 0 { ids.insert(selected) }
        return ids.filter { $0 > 0 }.sorted(by: >).map { qn in
            QualityOption(qn: qn, label: descriptions[qn] ?? QualityOption.label(for: qn))
        }
    }

    private func syncEngineState() {
        if engine.position.isFinite, engine.position >= 0 {
            currentTime = engine.position
        }
        if engine.duration.isFinite, engine.duration > 0 {
            duration = engine.duration
        }
        if engine.bufferedDuration.isFinite, engine.bufferedDuration >= 0 {
            bufferedTime = engine.bufferedDuration
        }
        wantsPlayback = engine.wantsPlayback
        isPlaying = engine.isPlaying
        isBuffering = engine.isBuffering
        isHDR = engine.isHDR
        currentAudio = isReady && engine.player.currentItem?.status == .readyToPlay ? engine.audioQuality : nil
        switch currentAudio {
        case .dolby: audioBadge = engine.isAtmos ? "杜比全景声" : "杜比音频"
        case .lossless: audioBadge = "Hi-Res"
        default: audioBadge = nil
        }
        if let size = engine.player.currentItem?.presentationSize, size.width > 0, size.height > 0 {
            applyVideoAspectRatio(size.width / size.height)
        }
        if isReady && isActive {
            updateActiveSubtitle(at: currentTime)
            checkSponsorSkip(at: currentTime)
            checkSleepTimer()
            ensureDanmakuSegment(at: currentTime)
            recordProgress()
            syncNowPlaying()
        }
    }

    private func applyVideoAspectRatio(_ raw: CGFloat) {
        guard raw.isFinite, raw > 0.2, raw < 5.0 else { return }
        if abs(videoAspectRatio - raw) > 0.02 {
            videoAspectRatio = raw
        }
    }

    private func syncNowPlaying() {
        engine.updateNowPlaying(
            title: displayTitle,
            artist: detail?.owner?.name ?? card.ownerName,
            artworkURL: coverURL,
            duration: duration,
            elapsed: currentTime,
            rate: playbackRate,
            isPlaying: isPlaying
        )
    }

    private var lastSavedProgress: Double = 0
    private var lastCloudReportAt: Date = .distantPast

    private func handleEndFile() {
        guard isActive, isReady else { return }
        didFinish = true
        isPlaying = false
        if sleepTimer == .endOfEpisode {
            sleepTimer = .off
            sleepDeadline = nil
            return
        }

        let mode = Self.storedEndOfPlaybackMode()
        endOfPlaybackMode = mode

        switch mode {
        case .pause:
            return
        case .loop:
            nextTask?.cancel()
            nextTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self, self.isActive, self.didFinish else { return }
                self.didFinish = false
                self.engine.seek(to: 0)
                self.engine.play()
            }
            return
        case .autoNext:
            _ = scheduleAutoNextIfAvailable()
        case .autoRelated:
            if !scheduleAutoNextIfAvailable(), let nextRelated = related.first {
                scheduleAutoPlayVideo(nextRelated)
            }
        }
    }

    private func scheduleAutoNextIfAvailable() -> Bool {
        if let pages = detail?.pages,
           let current = currentPage,
           let index = pages.firstIndex(where: { $0.cid == current.cid }),
           index + 1 < pages.count {
            let next = pages[index + 1]
            nextTask?.cancel()
            nextTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isActive, self.didFinish,
                      self.currentPage?.cid == current.cid else { return }
                self.selectPage(next)
            }
            return true
        }

        if let ctx = bangumiContext,
           let current = currentEpisode,
           let index = ctx.episodes.firstIndex(where: { $0.id == current.id }),
           index + 1 < ctx.episodes.count {
            let nextEp = ctx.episodes[index + 1]
            nextTask?.cancel()
            nextTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isActive, self.didFinish,
                      self.currentEpisode?.id == current.id else { return }
                self.selectEpisode(nextEp)
            }
            return true
        }

        if let episodes = detail?.ugcSeason?.allEpisodes,
           let index = episodes.firstIndex(where: { $0.bvid == activeBVID }),
           index + 1 < episodes.count {
            scheduleAutoPlayVideo(episodes[index + 1].videoCard)
            return true
        }

        if PlaybackQueue.shared.hasNext {
            nextTask?.cancel()
            nextTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isActive, self.didFinish else { return }
                if let nextCard = PlaybackQueue.shared.nextVideo() {
                    self.onAutoPlayVideo?(nextCard)
                }
            }
            return true
        }

        return false
    }

    private func scheduleAutoPlayVideo(_ card: VideoCard) {
        nextTask?.cancel()
        nextTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.isActive, self.didFinish else { return }
            self.onAutoPlayVideo?(card)
        }
    }

    private func recordProgress(force: Bool = false) {
        let incognito = UserDefaults.standard.bool(forKey: PreferenceKeys.incognitoMode)
        if isIncognito != incognito {
            isIncognito = incognito
        }
        guard !incognito else { return }
        guard let detail else { return }
        let seconds = currentTime
        guard seconds.isFinite, seconds > 0 else { return }
        if !force, abs(seconds - lastSavedProgress) < 4 {
            return
        }
        lastSavedProgress = seconds
        HistoryStore.shared.record(
            bvid: detail.bvid,
            title: detail.title,
            coverURL: detail.coverURL ?? card.coverURL,
            ownerName: detail.owner?.name ?? card.ownerName,
            duration: currentPage?.duration?.value ?? detail.duration?.value ?? card.duration,
            progress: seconds,
            cid: currentPage?.cid ?? detail.cid
        )
        if AuthStore.shared.isLoggedIn,
           PlayerSettings.cloudHistorySyncEnabled,
           let cid = currentPage?.cid ?? Optional(detail.cid),
           force || Date().timeIntervalSince(lastCloudReportAt) >= 30 {
            lastCloudReportAt = Date()
            let aid = detail.aid
            let progressSec = Int(seconds)
            Task {
                await BiliAPI.reportHistory(aid: aid, cid: cid, progress: progressSec)
            }
        }
    }

    static func initialPlaybackPage(pages: [VideoPageDTO], requestedPage: Int?, savedCID: Int64?) -> VideoPageDTO? {
        if let requestedPage {
            return pages.first { $0.page == requestedPage } ?? pages.first
        }
        return pages.first { $0.cid == savedCID } ?? pages.first
    }

    private static func storedInitialPlaybackRate() -> Float {
        guard UserDefaults.standard.bool(forKey: PreferenceKeys.rememberPlaybackRate) else {
            return 1.0
        }
        let raw = UserDefaults.standard.object(forKey: PreferenceKeys.defaultPlaybackRate)
        let value: Double
        if let d = raw as? Double {
            value = d
        } else if let f = raw as? Float {
            value = Double(f)
        } else if let n = raw as? NSNumber {
            value = n.doubleValue
        } else {
            return 1.0
        }
        guard value.isFinite, value > 0 else { return 1.0 }
        return Float(min(max(value, 0.5), 2.0))
    }

    private static func storedEndOfPlaybackMode() -> EndOfPlaybackMode {
        if let raw = UserDefaults.standard.string(forKey: PreferenceKeys.endOfPlaybackMode),
           let parsed = EndOfPlaybackMode(rawValue: raw) {
            return parsed
        }
        return PlayerSettings.autoNextPage ? .autoNext : .pause
    }

    private struct StreamSelection {
        let videoCandidates: [URL]
        let audioTracks: [PlaybackAudioTrack]
        let qn: Int
        let bandwidth: Int
        let codecs: String?
        let frameRate: Double?
        let width: Int?
        let height: Int?
    }
}
