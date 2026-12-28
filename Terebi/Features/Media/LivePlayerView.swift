import AVFoundation
import Observation
import SwiftUI
import UIKit

struct LiveChatLog {
    private static let limit = 300
    private(set) var messages: [LiveChatMessage] = []
    private(set) var receivedCount = 0
    var uid: Int64 = 0 {
        didSet {
            guard uid != oldValue else { return }
            for index in messages.indices {
                messages[index].isSelf = uid > 0 && messages[index].uid == uid
            }
        }
    }

    mutating func append(_ message: LiveChatMessage, presentAtSend: Set<String> = []) -> Bool {
        guard insert(message, presentAtSend: presentAtSend) else { return false }
        receivedCount += 1
        trim()
        return true
    }

    mutating func mergeHistory(_ history: [LiveChatMessage]) {
        guard !history.isEmpty else { return }
        for message in history {
            _ = insert(message)
        }
        messages.sort { $0.timestamp < $1.timestamp }
        trim()
    }

    private mutating func insert(_ message: LiveChatMessage, presentAtSend: Set<String> = []) -> Bool {
        if let index = messages.lastIndex(where: { $0.id == message.id }) {
            if message.source == .realtime { messages[index].source = .realtime }
            return false
        }
        var item = message
        item.isSelf = uid > 0 && item.uid == uid
        if item.uid > 0, !item.isSuperChat, let index = messages.indices.last(where: { index in
            let other = messages[index]
            guard item.source != other.source, !other.isSuperChat,
                  !item.hasServerID || !other.hasServerID,
                  item.uid == other.uid, item.text == other.text else { return false }
            if item.source == .local, presentAtSend.contains(other.id) { return false }
            if item.source == .history || other.source == .history {
                return item.timestamp > 0 && floor(item.timestamp) == floor(other.timestamp)
            }
            return item.source == .local || abs(item.timestamp - other.timestamp) <= 10
        }) {
            let sawEcho = item.source == .realtime || messages[index].source == .realtime
            if !messages[index].hasServerID && (item.hasServerID || item.source == .realtime) {
                messages[index] = item
            }
            if sawEcho { messages[index].source = .realtime }
            return false
        }
        messages.append(item)
        return true
    }

    private mutating func trim() {
        if messages.count > Self.limit { messages.removeFirst(messages.count - Self.limit) }
    }
}

@MainActor
@Observable
final class LivePlayerViewModel {
    let engine = AVPlaybackEngine()
    let pip = PiPSession()
    let danmakuClient = LiveDanmakuClient()
    let overlayController = LiveDanmakuOverlayController()

    private(set) var roomId: Int64
    private(set) var anchorMid: Int64?
    private(set) var title: String
    private(set) var uname: String
    private(set) var faceURL: URL?
    private(set) var coverURL: URL?
    private(set) var areaName: String
    private(set) var onlineCount: Int
    private(set) var watchedText: String?
    private(set) var isLive = true
    private(set) var isFollowingAnchor = false

    private(set) var isPlaying = false
    private(set) var isBuffering = true
    private(set) var wantsPlayback = false
    private(set) var isMuted = false
    private(set) var isLoadingStream = true
    private(set) var streamError: String?
    private(set) var qualities: [LiveQualityOption] = []
    private(set) var currentQn = 10000
    private(set) var currentQualityLabel = "画质"
    private(set) var candidateCount = 0
    private(set) var lineOptions: [LiveLineOption] = []
    private(set) var currentLineIndex = 0

    var isDanmakuEnabled: Bool = PlayerSettings.danmakuEnabled
    private(set) var chat = LiveChatLog()
    private(set) var activeSuperChats: [LiveSuperChat] = []
    private(set) var emoticons: [LiveEmoticon] = []
    private(set) var emoticonGroups: [LiveEmoticonGroup] = []
    private(set) var isSending = false
    var draftMessage = ""
    var toastMessage: String?

    @ObservationIgnored private var streamCandidates: [URL] = []
    @ObservationIgnored private var failedLineAttempts = 0
    @ObservationIgnored private var superChatPruneTask: Task<Void, Never>?
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var lifecycleID = UUID()
    @ObservationIgnored private var sendRequestID = UUID()
    @ObservationIgnored private var streamRequestID = UUID()
    @ObservationIgnored private var lineRequestID = UUID()
    @ObservationIgnored private var chatSessionID = UUID()

    init(room: LiveRoomCard) {
        self.roomId = room.roomId
        self.anchorMid = room.uid
        self.title = room.title
        self.uname = room.uname
        self.faceURL = room.faceURL
        self.coverURL = room.coverURL
        self.areaName = room.areaName
        self.onlineCount = room.online
        bindCallbacks()
    }

    private func bindCallbacks() {
        engine.onStateChange = { [weak self] in
            guard let self else { return }
            self.isPlaying = self.engine.isPlaying
            self.isBuffering = self.engine.isBuffering
            self.wantsPlayback = self.engine.wantsPlayback
            self.isMuted = self.engine.isMuted
        }
        engine.onReady = { [weak self] in
            guard let self else { return }
            self.isLoadingStream = false
            self.streamError = nil
            self.failedLineAttempts = 0
            self.updateNowPlaying()
        }
        engine.onError = { [weak self] message in
            guard let self else { return }
            self.handlePlaybackError(message)
        }

        danmakuClient.onMessage = { [weak self] msg in
            self?.receiveChatMessage(msg)
        }
        danmakuClient.onSuperChat = { [weak self] sc in
            self?.receiveSuperChat(sc)
        }
        danmakuClient.onOnlineCount = { [weak self] count in
            guard let self, count > 0 else { return }
            self.onlineCount = count
        }
        danmakuClient.onWatchedChange = { [weak self] count, text in
            guard let self else { return }
            if let text, !text.isEmpty {
                self.watchedText = text
            }
            if self.onlineCount == 0, count > 0 {
                self.onlineCount = count
            }
        }
        danmakuClient.onRoomEnded = { [weak self] in
            guard let self else { return }
            self.isLive = false
            self.toastMessage = "主播已下播"
        }
    }

    @discardableResult
    func start(uid: Int64?, isLoggedIn: Bool) async -> UUID? {
        guard !Task.isCancelled else { return nil }
        let preservesPlayback = pip.isActive && engine.player.currentItem != nil
        let id = UUID()
        lifecycleID = id
        streamRequestID = UUID()
        lineRequestID = UUID()
        sendRequestID = UUID()
        isSending = false
        hasStarted = true
        isStopped = false
        chatSessionID = AuthStore.shared.sessionID
        chat.uid = uid ?? 0
        bindCallbacks()
        if !preservesPlayback {
            engine.stop()
            isLoadingStream = true
            streamError = nil
        }
        PlaybackCoordinator.shared.clearMiniPlayer()

        await loadRoomMeta(isLoggedIn: isLoggedIn, lifecycle: id)
        guard lifecycleID == id, !Task.isCancelled else { return id }

        startSuperChatPruneLoop()
        danmakuClient.connect(roomId: roomId, uid: chat.uid)

        let session = chatSessionID
        let historyUID = chat.uid
        async let streamTask: Void = startStream(qn: currentQn, preservingPlayback: preservesPlayback, lifecycle: id)
        async let historyTask = BiliAPI.liveHistoryDanmaku(roomId: roomId)
        async let emoticonTask = BiliAPI.liveEmoticons(roomId: roomId)

        let (history, loadedEmoticons) = await (historyTask, emoticonTask)
        await streamTask
        guard lifecycleID == id, !Task.isCancelled else { return id }

        if chatSessionID == session, chat.uid == historyUID {
            chat.mergeHistory(history)
        }
        applyEmoticons(loadedEmoticons)
        return id
    }

    func stopIfNotInPiP(lifecycle: UUID? = nil) {
        if let lifecycle, lifecycle != lifecycleID { return }
        lifecycleID = UUID()
        hasStarted = false
        streamRequestID = UUID()
        lineRequestID = UUID()
        sendRequestID = UUID()
        isSending = false
        isStopped = !pip.isActive
        superChatPruneTask?.cancel()
        superChatPruneTask = nil
        danmakuClient.disconnect()
        overlayController.clear()
        if !pip.isActive {
            engine.stop()
            engine.onReady = nil
            engine.onError = nil
            engine.onStateChange = nil
        }
    }

    func pauseIfNotInPiP() {
        if !pip.isActive {
            engine.pause()
        }
    }

    func resumeOnAppear() {
        if hasStarted && !isLoadingStream && streamError == nil && !engine.wantsPlayback {
            engine.play()
        }
    }

    func togglePlayPause() {
        engine.togglePlayPause()
        updateNowPlaying()
    }

    func toggleMute() {
        engine.setMuted(!isMuted)
    }

    func toggleDanmaku() {
        isDanmakuEnabled.toggle()
        UserDefaults.standard.set(isDanmakuEnabled, forKey: PlayerSettings.danmakuEnabledKey)
        if !isDanmakuEnabled {
            overlayController.clear()
        }
    }

    func selectQuality(_ qn: Int) {
        guard qn != currentQn else { return }
        currentQn = qn
        refreshQualityLabel()
        let lifecycle = lifecycleID
        Task { await startStream(qn: qn, lifecycle: lifecycle) }
    }

    func selectLine(_ index: Int) {
        guard index >= 0, index < streamCandidates.count, index != currentLineIndex else { return }
        currentLineIndex = index
        failedLineAttempts = 0
        let lifecycle = lifecycleID
        Task { await loadCurrentLine(lifecycle: lifecycle) }
    }

    func reconnectStream() {
        let lifecycle = lifecycleID
        Task { await startStream(qn: currentQn, lifecycle: lifecycle) }
    }

    func refreshHistoryAndReconnectWS(uid: Int64?) {
        guard hasStarted, !isStopped else { return }
        let lifecycle = lifecycleID
        let session = AuthStore.shared.sessionID
        if session != chatSessionID || chat.uid != (uid ?? 0) {
            sendRequestID = UUID()
            isSending = false
            if session != chatSessionID { danmakuClient.disconnect() }
            chatSessionID = session
            chat.uid = uid ?? 0
        }
        danmakuClient.connect(roomId: roomId, uid: chat.uid)
        Task {
            let history = await BiliAPI.liveHistoryDanmaku(roomId: roomId)
            guard lifecycleID == lifecycle, AuthStore.shared.sessionID == session,
                  chat.uid == (uid ?? 0), !Task.isCancelled else { return }
            chat.mergeHistory(history)
        }
    }

    func toggleFollowAnchor() async {
        guard let mid = anchorMid, mid > 0 else { return }
        let target = !isFollowingAnchor
        do {
            try await BiliAPI.setFollowing(mid: mid, following: target)
            isFollowingAnchor = target
        } catch {
            toastMessage = error.localizedDescription
        }
    }

    func likeAnchor(myMid: Int64) {
        guard let mid = anchorMid, mid > 0 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            await BiliAPI.likeLiveRoom(roomId: roomId, anchorMid: mid, uid: myMid)
            toastMessage = "已点赞直播间"
        }
    }

    func sendTextMessage(myMid: Int64, myName: String) {
        sendMessage(myMid: myMid, myName: myName, emoticon: nil)
    }

    func sendEmoticon(_ emoticon: LiveEmoticon, myMid: Int64, myName: String) {
        sendMessage(myMid: myMid, myName: myName, emoticon: emoticon)
    }

    private func sendMessage(myMid: Int64, myName: String, emoticon: LiveEmoticon?) {
        let draft = draftMessage
        let text = emoticon?.unique ?? draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, myMid > 0, !isSending, !isStopped else { return }
        let lifecycle = lifecycleID
        let session = AuthStore.shared.sessionID
        let request = UUID()
        sendRequestID = request
        isSending = true
        Task {
            defer {
                if sendRequestID == request { isSending = false }
            }
            do {
                guard sendRequestID == request, lifecycleID == lifecycle, AuthStore.shared.sessionID == session,
                      AuthStore.shared.profile?.mid == myMid, !Task.isCancelled else { return }
                let beforeSend = Set(chat.messages.map(\.id))
                let id = try await BiliAPI.sendLiveDanmaku(roomId: roomId, message: text, isEmoticon: emoticon != nil)
                guard sendRequestID == request, lifecycleID == lifecycle, AuthStore.shared.sessionID == session,
                      AuthStore.shared.profile?.mid == myMid, !Task.isCancelled else { return }
                if emoticon == nil, draftMessage == draft { draftMessage = "" }
                let label = emoticon.map { $0.emoji.isEmpty ? "[表情]" : $0.emoji } ?? text
                let local = LiveChatMessage(
                    id: id,
                    uid: myMid,
                    nickname: myName,
                    text: label,
                    timeText: "刚刚",
                    emoticonURL: emoticon?.url,
                    isSelf: true,
                    source: .local
                )
                receiveChatMessage(local, presentAtSend: beforeSend)
            } catch {
                guard sendRequestID == request, lifecycleID == lifecycle, AuthStore.shared.sessionID == session,
                      AuthStore.shared.profile?.mid == myMid, !Task.isCancelled else { return }
                toastMessage = error.localizedDescription
            }
        }
    }

    private func loadRoomMeta(isLoggedIn: Bool, lifecycle: UUID) async {
        if let info = try? await BiliAPI.liveRoomInfo(roomId: roomId) {
            guard lifecycleID == lifecycle, !Task.isCancelled else { return }
            roomId = info.roomId
            if info.uid > 0 { anchorMid = info.uid }
            title = info.title
            uname = info.uname
            if let face = info.faceURL { faceURL = face }
            if let cover = info.coverURL { coverURL = cover }
            if info.online > 0 { onlineCount = info.online }
            if !info.areaName.isEmpty { areaName = info.areaName }
            isLive = info.isLive
        }
        guard lifecycleID == lifecycle, !Task.isCancelled else { return }
        if isLoggedIn, let mid = anchorMid, mid > 0 {
            let following = (try? await BiliAPI.isFollowing(mid: mid)) ?? false
            guard lifecycleID == lifecycle, !Task.isCancelled else { return }
            isFollowingAnchor = following
        }
    }

    private func startStream(qn: Int, preservingPlayback: Bool = false, lifecycle: UUID? = nil) async {
        if let lifecycle, lifecycle != lifecycleID { return }
        guard !preservingPlayback, !isStopped, !Task.isCancelled else { return }
        let id = UUID()
        streamRequestID = id
        lineRequestID = UUID()
        isLoadingStream = true
        streamError = nil
        failedLineAttempts = 0
        do {
            let result = try await BiliAPI.livePlayStream(roomId: roomId, qn: qn)
            guard streamRequestID == id, !isStopped else { return }
            try Task.checkCancellation()
            if result.roomId > 0, result.roomId != roomId {
                roomId = result.roomId
                danmakuClient.connect(roomId: roomId, uid: chat.uid)
            }
            isLive = result.isLive
            qualities = result.qualities
            currentQn = result.currentQn
            refreshQualityLabel()
            streamCandidates = result.urls
            candidateCount = result.urls.count
            lineOptions = (0..<result.urls.count).map { LiveLineOption(id: $0) }
            currentLineIndex = 0
            guard !result.urls.isEmpty else {
                isLoadingStream = false
                streamError = isLive ? "当前直播间暂无兼容的 HLS 流" : "主播暂未开播"
                return
            }
            await loadCurrentLine()
        } catch is CancellationError {
            return
        } catch {
            guard streamRequestID == id, !isStopped, !Task.isCancelled else { return }
            isLoadingStream = false
            streamError = error.localizedDescription
        }
    }

    private func loadCurrentLine(lifecycle: UUID? = nil) async {
        if let lifecycle, lifecycle != lifecycleID { return }
        guard !streamCandidates.isEmpty, !isStopped, !Task.isCancelled else { return }
        let id = UUID()
        lineRequestID = id
        isLoadingStream = true
        streamError = nil
        let ordered = rotatedCandidates(startingAt: currentLineIndex)
        do {
            try await engine.loadLiveHLS(candidates: ordered, autoplay: true)
            guard lineRequestID == id, !isStopped, !Task.isCancelled else { return }
            updateNowPlaying()
        } catch is CancellationError {
            return
        } catch {
            guard lineRequestID == id, !isStopped, !Task.isCancelled else { return }
            isLoadingStream = false
            streamError = error.localizedDescription
        }
    }

    private func handlePlaybackError(_ message: String) {
        failedLineAttempts += 1
        if streamCandidates.count > 1, failedLineAttempts < streamCandidates.count {
            currentLineIndex = (currentLineIndex + 1) % streamCandidates.count
            let lifecycle = lifecycleID
            Task { await loadCurrentLine(lifecycle: lifecycle) }
        } else {
            isLoadingStream = false
            streamError = message
        }
    }

    private func rotatedCandidates(startingAt index: Int) -> [URL] {
        guard !streamCandidates.isEmpty else { return [] }
        let safeIndex = index % streamCandidates.count
        return Array(streamCandidates[safeIndex...]) + Array(streamCandidates[..<safeIndex])
    }

    private func refreshQualityLabel() {
        currentQualityLabel = qualities.first(where: { $0.qn == currentQn })?.desc ?? "画质"
    }

    private func updateNowPlaying() {
        engine.updateNowPlaying(
            title: title,
            artist: uname,
            artworkURL: coverURL ?? faceURL,
            duration: 0,
            elapsed: 0,
            rate: 1.0,
            isPlaying: engine.isPlaying || engine.wantsPlayback
        )
    }

    private func receiveChatMessage(_ msg: LiveChatMessage, presentAtSend: Set<String> = []) {
        guard chat.append(msg, presentAtSend: presentAtSend) else { return }
        if isDanmakuEnabled, !msg.text.isEmpty, msg.emoticonURL == nil {
            overlayController.emit(text: msg.text, colorHex: msg.colorHex, isSelf: msg.uid > 0 && msg.uid == chat.uid)
        }
    }

    private func receiveSuperChat(_ sc: LiveSuperChat) {
        pruneExpiredSuperChats()
        activeSuperChats.removeAll { $0.id == sc.id }
        activeSuperChats.insert(sc, at: 0)
        if activeSuperChats.count > 20 {
            activeSuperChats.removeLast(activeSuperChats.count - 20)
        }
    }

    private func startSuperChatPruneLoop() {
        superChatPruneTask?.cancel()
        superChatPruneTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { break }
                self?.pruneExpiredSuperChats()
            }
        }
    }

    private func pruneExpiredSuperChats() {
        let now = Date()
        let filtered = activeSuperChats.filter { $0.expiresAt > now }
        if filtered != activeSuperChats {
            activeSuperChats = filtered
        }
    }

    private func applyEmoticons(_ items: [LiveEmoticon]) {
        emoticons = items
        var order: [String] = []
        var grouped: [String: [LiveEmoticon]] = [:]
        for item in items {
            if grouped[item.pkgName] == nil {
                order.append(item.pkgName)
            }
            grouped[item.pkgName, default: []].append(item)
        }
        emoticonGroups = order.map { name in
            LiveEmoticonGroup(id: name, name: name, items: grouped[name] ?? [])
        }
    }
}

struct LiveEmoticonGroup: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let items: [LiveEmoticon]
}

struct LiveLineOption: Identifiable, Hashable, Sendable {
    let id: Int
    var title: String { "线路 \(id + 1)" }
}

struct LivePlayerView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var viewModel: LivePlayerViewModel
    @State private var viewport = AdaptiveViewport()
    @State private var danmakuStore = DanmakuSettingsStore.shared
    @State private var expanded = false
    @State private var isVideoFilled = false
    @State private var showsControls = true
    @State private var showLogin = false
    @State private var showChatInspector = true
    @State private var showEmoticonPicker = false
    @State private var showFullscreenCompose = false
    @State private var selectedSuperChat: LiveSuperChat?
    @State private var isOnScreen = false
    @State private var scene: UIWindowScene?
    @State private var screenAwakeToken = UUID()
    @FocusState private var isChatFocused: Bool

    init(room: LiveRoomCard) {
        _viewModel = State(initialValue: LivePlayerViewModel(room: room))
    }

    init(roomId: Int64) {
        let card = LiveRoomCard(
            roomId: roomId,
            title: "直播间 \(roomId)",
            coverURL: nil,
            uname: "主播",
            faceURL: nil,
            online: 0,
            areaName: ""
        )
        _viewModel = State(initialValue: LivePlayerViewModel(room: card))
    }

    private var isFullscreen: Bool {
        expanded || verticalSizeClass == .compact
    }

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var usesSplitLayout: Bool {
        !isFullscreen && isRegular && viewport.tier.usesSplitPlayer
    }

    private var showsSplitChat: Bool {
        usesSplitLayout && showChatInspector
    }

    var body: some View {
        LivePlayerBodyLayout(
            viewModel: viewModel,
            danmakuStyle: danmakuStore.style,
            isFullscreen: isFullscreen,
            isRegular: isRegular,
            usesSplitLayout: usesSplitLayout,
            showsSplitChat: showsSplitChat,
            sidebarWidth: viewport.tier.playerSidebarWidth,
            isLoggedIn: auth.isLoggedIn,
            myMid: auth.profile?.mid,
            isVideoFilled: $isVideoFilled,
            showsControls: $showsControls,
            isChatFocused: $isChatFocused,
            onScene: { windowScene in
                Task { @MainActor in scene = windowScene }
            },
            onToggleFullscreen: toggleFullscreen,
            onOpenFullscreenCompose: {
                if auth.isLoggedIn {
                    showFullscreenCompose = true
                } else {
                    showLogin = true
                }
            },
            onOpenEmoticonPicker: {
                if auth.isLoggedIn {
                    showEmoticonPicker = true
                } else {
                    showLogin = true
                }
            },
            onSelectSuperChat: { sc in
                selectedSuperChat = sc
            },
            onSendText: handleSendText,
            onLike: handleLike,
            onToggleFollow: handleToggleFollow,
            onRefreshChat: {
                viewModel.refreshHistoryAndReconnectWS(uid: auth.profile?.mid)
            }
        )
        .trackAdaptiveViewport(viewport)
        .background {
            if isFullscreen {
                Color.black.ignoresSafeArea()
            } else {
                Color(uiColor: .systemBackground).ignoresSafeArea()
            }
        }
        .navigationTitle(viewModel.uname)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(isFullscreen ? .hidden : .visible, for: .navigationBar)
        .toolbarVisibility(.hidden, for: .tabBar)
        .statusBarHidden(isFullscreen)
        .persistentSystemOverlays(isFullscreen ? .hidden : .automatic)
        .toolbar {
            if !isFullscreen {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    AirPlayRoutePicker(tintColor: .label)
                        .frame(width: 28, height: 28)
                        .accessibilityLabel("隔空播放")

                    if viewModel.pip.isSupported {
                        Button {
                            viewModel.pip.toggle()
                        } label: {
                            Image(systemName: viewModel.pip.isActive ? "pip.exit" : "pip.enter")
                        }
                        .disabled(!viewModel.pip.isPossible && !viewModel.pip.isActive)
                        .accessibilityLabel(viewModel.pip.isActive ? "退出画中画" : "开启画中画")
                    }

                    if usesSplitLayout {
                        Button {
                            withAnimation(.snappy(duration: 0.25)) {
                                showChatInspector.toggle()
                            }
                        } label: {
                            Image(systemName: "sidebar.trailing")
                        }
                        .accessibilityLabel(showChatInspector ? "收起弹幕栏" : "显示弹幕栏")
                    }
                }
            }
        }
        .onKeyPress(.space) {
            guard isOnScreen, !isChatFocused, !showLogin, !showFullscreenCompose else { return .ignored }
            viewModel.togglePlayPause()
            return .handled
        }
        #if targetEnvironment(macCatalyst)
        .background {
            if isOnScreen, !isChatFocused, !showLogin, !showFullscreenCompose, !showEmoticonPicker, selectedSuperChat == nil {
                ZStack {
                    Button { viewModel.togglePlayPause() } label: { EmptyView() }
                        .keyboardShortcut(.space, modifiers: [])
                    Button(action: toggleFullscreen) { EmptyView() }
                        .keyboardShortcut("f", modifiers: [])
                    Button { viewModel.toggleMute() } label: { EmptyView() }
                        .keyboardShortcut("m", modifiers: [])
                    if isFullscreen {
                        Button { expanded = false } label: { EmptyView() }
                            .keyboardShortcut(.escape, modifiers: [])
                    }
                }
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        #endif
        .sheet(isPresented: $showLogin) {
            LoginView()
        }
        .sheet(isPresented: $showEmoticonPicker) {
            LiveEmoticonPickerSheet(
                groups: viewModel.emoticonGroups,
                isSending: viewModel.isSending,
                onSelect: handleSendEmoticon
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showFullscreenCompose) {
            LiveFullscreenComposeSheet(
                draftMessage: $viewModel.draftMessage,
                emoticonGroups: viewModel.emoticonGroups,
                isSending: viewModel.isSending,
                onSendText: {
                    handleSendText()
                    showFullscreenCompose = false
                },
                onSelectEmoticon: { emoticon in
                    handleSendEmoticon(emoticon)
                    showFullscreenCompose = false
                }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $selectedSuperChat) { sc in
            LiveSuperChatDetailSheet(superChat: sc)
                .presentationDetents([.height(260)])
                .presentationDragIndicator(.visible)
        }
        .toast($viewModel.toastMessage)
        .onChange(of: verticalSizeClass) { _, size in
            if size == .regular {
                expanded = false
            }
        }
        .onChange(of: viewModel.isPlaying) { _, playing in
            ScreenAwakeController.shared.setActive(isOnScreen && playing, token: screenAwakeToken)
        }
        .onChange(of: "\(auth.sessionID)-\(auth.profile?.mid ?? 0)") { _, _ in
            viewModel.refreshHistoryAndReconnectWS(uid: auth.profile?.mid)
        }
        .task {
            let lifecycle = await viewModel.start(uid: auth.profile?.mid, isLoggedIn: auth.isLoggedIn)
            defer {
                if let lifecycle { viewModel.stopIfNotInPiP(lifecycle: lifecycle) }
            }
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(86_400 * 365))
        }
        .onAppear {
            isOnScreen = true
            ScreenAwakeController.shared.setActive(viewModel.isPlaying, token: screenAwakeToken)
            viewModel.resumeOnAppear()
        }
        .onDisappear {
            isOnScreen = false
            ScreenAwakeController.shared.setActive(false, token: screenAwakeToken)
            if expanded, let scene, scene.traitCollection.userInterfaceIdiom == .phone {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
            viewModel.pauseIfNotInPiP()
        }
    }

    private func toggleFullscreen() {
        let entering = !isFullscreen
        expanded = entering
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let scene, scene.traitCollection.userInterfaceIdiom == .phone else { return }
        let target: UIInterfaceOrientationMask = entering ? .landscape : .portrait
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { error in
            Task { @MainActor in
                viewModel.toastMessage = "无法旋转屏幕：\(error.localizedDescription)"
            }
        }
    }

    private func handleSendText() {
        guard auth.isLoggedIn, let profile = auth.profile else {
            showLogin = true
            return
        }
        viewModel.sendTextMessage(myMid: profile.mid, myName: profile.name)
    }

    private func handleSendEmoticon(_ emoticon: LiveEmoticon) {
        guard auth.isLoggedIn, let profile = auth.profile else {
            showLogin = true
            return
        }
        viewModel.sendEmoticon(emoticon, myMid: profile.mid, myName: profile.name)
        showEmoticonPicker = false
    }

    private func handleLike() {
        guard auth.isLoggedIn, let myMid = auth.profile?.mid else {
            showLogin = true
            return
        }
        viewModel.likeAnchor(myMid: myMid)
    }

    private func handleToggleFollow() {
        guard auth.isLoggedIn else {
            showLogin = true
            return
        }
        Task { await viewModel.toggleFollowAnchor() }
    }
}

private struct LivePlayerBodyLayout: View {
    let viewModel: LivePlayerViewModel
    let danmakuStyle: DanmakuStyle
    let isFullscreen: Bool
    let isRegular: Bool
    let usesSplitLayout: Bool
    let showsSplitChat: Bool
    let sidebarWidth: CGFloat
    let isLoggedIn: Bool
    let myMid: Int64?
    @Binding var isVideoFilled: Bool
    @Binding var showsControls: Bool
    var isChatFocused: FocusState<Bool>.Binding
    let onScene: (UIWindowScene?) -> Void
    let onToggleFullscreen: () -> Void
    let onOpenFullscreenCompose: () -> Void
    let onOpenEmoticonPicker: () -> Void
    let onSelectSuperChat: (LiveSuperChat) -> Void
    let onSendText: () -> Void
    let onLike: () -> Void
    let onToggleFollow: () -> Void
    let onRefreshChat: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                LivePlayerStageView(
                    viewModel: viewModel,
                    danmakuStyle: danmakuStyle,
                    isFullscreen: isFullscreen,
                    usesSplitLayout: usesSplitLayout,
                    maxHeight: (isFullscreen || usesSplitLayout) ? nil : (isRegular ? 520 : nil),
                    isVideoFilled: $isVideoFilled,
                    showsControls: $showsControls,
                    onScene: onScene,
                    onToggleFullscreen: onToggleFullscreen,
                    onOpenFullscreenCompose: onOpenFullscreenCompose
                )

                if !isFullscreen {
                    LiveAnchorHeader(
                        anchorMid: viewModel.anchorMid,
                        title: viewModel.title,
                        uname: viewModel.uname,
                        faceURL: viewModel.faceURL,
                        areaName: viewModel.areaName,
                        onlineCount: viewModel.onlineCount,
                        watchedText: viewModel.watchedText,
                        isLive: viewModel.isLive,
                        connectionState: viewModel.danmakuClient.connectionState,
                        isFollowing: viewModel.isFollowingAnchor,
                        isLoggedIn: isLoggedIn,
                        myMid: myMid,
                        isRegular: isRegular,
                        onLike: onLike,
                        onToggleFollow: onToggleFollow
                    )

                    if !usesSplitLayout {
                        Divider()

                        LiveChatPaneView(
                            viewModel: viewModel,
                            isChatFocused: isChatFocused,
                            isRegular: isRegular,
                            hasEmoticons: !viewModel.emoticonGroups.isEmpty,
                            onSelectSuperChat: onSelectSuperChat,
                            onOpenEmoticonPicker: onOpenEmoticonPicker,
                            onRefresh: onRefreshChat,
                            onSend: onSendText,
                            onLike: onLike
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if showsSplitChat {
                Divider()
                    .ignoresSafeArea(edges: .bottom)

                LiveChatPaneView(
                    viewModel: viewModel,
                    isChatFocused: isChatFocused,
                    isRegular: true,
                    hasEmoticons: !viewModel.emoticonGroups.isEmpty,
                    onSelectSuperChat: onSelectSuperChat,
                    onOpenEmoticonPicker: onOpenEmoticonPicker,
                    onRefresh: onRefreshChat,
                    onSend: onSendText,
                    onLike: onLike
                )
                .frame(width: sidebarWidth)
                .frame(maxHeight: .infinity)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: showsSplitChat)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LivePlayerStageView: View {
    let viewModel: LivePlayerViewModel
    let danmakuStyle: DanmakuStyle
    let isFullscreen: Bool
    let usesSplitLayout: Bool
    let maxHeight: CGFloat?
    @Binding var isVideoFilled: Bool
    @Binding var showsControls: Bool
    let onScene: (UIWindowScene?) -> Void
    let onToggleFullscreen: () -> Void
    let onOpenFullscreenCompose: () -> Void

    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea(edges: isFullscreen ? .all : [])

            NativePlayerView(
                engine: viewModel.engine,
                pip: viewModel.pip,
                danmakuItems: [],
                danmakuEnabled: false,
                danmakuStyle: danmakuStyle,
                subtitleText: nil,
                isVideoFilled: isVideoFilled,
                controlsVisible: showsControls,
                playing: viewModel.isPlaying,
                isLandscape: isFullscreen,
                onScene: onScene
            )
            .ignoresSafeArea(edges: isFullscreen ? .all : [])

            LiveDanmakuOverlayView(
                controller: viewModel.overlayController,
                isEnabled: viewModel.isDanmakuEnabled,
                isPlaying: viewModel.isPlaying || viewModel.wantsPlayback,
                style: danmakuStyle
            )
            .allowsHitTesting(false)

            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    TapGesture(count: 2)
                        .onEnded {
                            viewModel.togglePlayPause()
                            scheduleAutoHide()
                        }
                        .exclusively(
                            before: TapGesture(count: 1).onEnded {
                                withAnimation(.easeInOut(duration: 0.24)) {
                                    showsControls.toggle()
                                }
                                if showsControls {
                                    scheduleAutoHide()
                                } else {
                                    hideTask?.cancel()
                                }
                            }
                        )
                )

            if viewModel.streamError == nil {
                LiveStageControlsOverlay(
                    title: viewModel.title,
                    uname: viewModel.uname,
                    isLive: viewModel.isLive,
                    onlineCount: viewModel.onlineCount,
                    watchedText: viewModel.watchedText,
                    isPlaying: viewModel.wantsPlayback,
                    isMuted: viewModel.isMuted,
                    isDanmakuEnabled: viewModel.isDanmakuEnabled,
                    isVideoFilled: isVideoFilled,
                    isFullscreen: isFullscreen,
                    showsControls: showsControls,
                    qualities: viewModel.qualities,
                    currentQn: viewModel.currentQn,
                    currentQualityLabel: viewModel.currentQualityLabel,
                    lineOptions: viewModel.lineOptions,
                    currentLineIndex: viewModel.currentLineIndex,
                    pipSupported: viewModel.pip.isSupported,
                    pipActive: viewModel.pip.isActive,
                    pipPossible: viewModel.pip.isPossible,
                    onTogglePlayPause: {
                        viewModel.togglePlayPause()
                        scheduleAutoHide()
                    },
                    onToggleMute: {
                        viewModel.toggleMute()
                        scheduleAutoHide()
                    },
                    onToggleDanmaku: {
                        viewModel.toggleDanmaku()
                        scheduleAutoHide()
                    },
                    onToggleFill: {
                        isVideoFilled.toggle()
                        scheduleAutoHide()
                    },
                    onSelectQuality: { qn in
                        viewModel.selectQuality(qn)
                        scheduleAutoHide()
                    },
                    onSelectLine: { index in
                        viewModel.selectLine(index)
                        scheduleAutoHide()
                    },
                    onReconnect: {
                        viewModel.reconnectStream()
                        scheduleAutoHide()
                    },
                    onTogglePiP: {
                        viewModel.pip.toggle()
                        scheduleAutoHide()
                    },
                    onToggleFullscreen: {
                        onToggleFullscreen()
                        scheduleAutoHide()
                    },
                    onCompose: {
                        hideTask?.cancel()
                        onOpenFullscreenCompose()
                    }
                )
                .allowsHitTesting(showsControls)
                .accessibilityHidden(!showsControls)
            }

            if let errorText = viewModel.streamError {
                LiveStageErrorOverlay(
                    message: errorText,
                    coverURL: viewModel.coverURL,
                    isFullscreen: isFullscreen,
                    onExitFullscreen: isFullscreen ? onToggleFullscreen : nil,
                    onRetry: viewModel.reconnectStream
                )
            } else if viewModel.isLoadingStream || (viewModel.isBuffering && viewModel.wantsPlayback) {
                LiveStageLoadingOverlay(
                    isInitialLoad: viewModel.isLoadingStream,
                    coverURL: viewModel.coverURL,
                    isFullscreen: isFullscreen
                )
                .allowsHitTesting(false)
            }
        }
        #if targetEnvironment(macCatalyst)
        .onContinuousHover { phase in
            if case .active = phase {
                showsControls = true
                scheduleAutoHide()
            }
        }
        #endif
        .aspectRatio(isFullscreen || usesSplitLayout ? nil : 16 / 9, contentMode: .fit)
        .frame(
            maxWidth: .infinity,
            maxHeight: (isFullscreen || usesSplitLayout) ? .infinity : maxHeight
        )
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .onChange(of: viewModel.isPlaying) { _, playing in
            if playing {
                scheduleAutoHide()
            } else {
                hideTask?.cancel()
                withAnimation(.easeInOut(duration: 0.24)) {
                    showsControls = true
                }
            }
        }
        .onChange(of: isFullscreen) { _, _ in
            withAnimation(.easeInOut(duration: 0.22)) {
                showsControls = true
            }
            scheduleAutoHide()
        }
        .onAppear {
            scheduleAutoHide()
        }
        .onDisappear {
            hideTask?.cancel()
        }
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        guard !UIAccessibility.isVoiceOverRunning else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled, !UIAccessibility.isVoiceOverRunning, viewModel.isPlaying {
                withAnimation(.easeOut(duration: 0.3)) {
                    showsControls = false
                }
            }
        }
    }
}

private struct LiveStageLoadingOverlay: View {
    let isInitialLoad: Bool
    let coverURL: URL?
    let isFullscreen: Bool

    var body: some View {
        ZStack {
            if isInitialLoad, let coverURL {
                RemoteImage(url: coverURL, targetPixelWidth: 640, showsPlaceholderBackground: false)
                    .opacity(0.35)
                    .ignoresSafeArea(edges: isFullscreen ? .all : [])
            }
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                if isInitialLoad {
                    Text("正在连接直播流…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
    }
}

private struct LiveStageErrorOverlay: View {
    let message: String
    let coverURL: URL?
    let isFullscreen: Bool
    let onExitFullscreen: (() -> Void)?
    let onRetry: () -> Void

    var body: some View {
        ZStack {
            if let coverURL {
                RemoteImage(url: coverURL, targetPixelWidth: 640, showsPlaceholderBackground: false)
                    .opacity(0.25)
                    .ignoresSafeArea(edges: isFullscreen ? .all : [])
            }

            VStack(spacing: 12) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.9))
                Text(message)
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Button("重新加载", action: onRetry)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            .foregroundStyle(.white)

            if let onExitFullscreen {
                VStack {
                    HStack {
                        Button(action: onExitFullscreen) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 38, height: 38)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("退出全屏")
                        Spacer()
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
            }
        }
    }
}

private struct LiveStageControlsOverlay: View {
    let title: String
    let uname: String
    let isLive: Bool
    let onlineCount: Int
    let watchedText: String?
    let isPlaying: Bool
    let isMuted: Bool
    let isDanmakuEnabled: Bool
    let isVideoFilled: Bool
    let isFullscreen: Bool
    let showsControls: Bool
    let qualities: [LiveQualityOption]
    let currentQn: Int
    let currentQualityLabel: String
    let lineOptions: [LiveLineOption]
    let currentLineIndex: Int
    let pipSupported: Bool
    let pipActive: Bool
    let pipPossible: Bool
    let onTogglePlayPause: () -> Void
    let onToggleMute: () -> Void
    let onToggleDanmaku: () -> Void
    let onToggleFill: () -> Void
    let onSelectQuality: (Int) -> Void
    let onSelectLine: (Int) -> Void
    let onReconnect: () -> Void
    let onTogglePiP: () -> Void
    let onToggleFullscreen: () -> Void
    let onCompose: () -> Void

    @Namespace private var chromeNamespace

    private var audienceLabel: String? {
        if let watchedText, !watchedText.isEmpty {
            return watchedText
        }
        if onlineCount > 0 {
            return Formatters.count(onlineCount)
        }
        return nil
    }

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            ZStack {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [.black.opacity(0.6), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: isFullscreen ? 96 : 56)

                    Spacer(minLength: 0)

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.72)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: isFullscreen ? 104 : 64)
                }
                .ignoresSafeArea(edges: isFullscreen ? .all : [])
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(false)

                if showsControls {
                    VStack(spacing: 0) {
                        LiveStageTopControls(
                            title: title,
                            uname: uname,
                            isFullscreen: isFullscreen,
                            qualities: qualities,
                            currentQn: currentQn,
                            currentQualityLabel: currentQualityLabel,
                            lineOptions: lineOptions,
                            currentLineIndex: currentLineIndex,
                            pipSupported: pipSupported,
                            pipActive: pipActive,
                            pipPossible: pipPossible,
                            isVideoFilled: isVideoFilled,
                            chromeNamespace: chromeNamespace,
                            onExitFullscreen: onToggleFullscreen,
                            onSelectQuality: onSelectQuality,
                            onSelectLine: onSelectLine,
                            onReconnect: onReconnect,
                            onTogglePiP: onTogglePiP,
                            onToggleFill: onToggleFill
                        )
                        .transition(.opacity.combined(with: .offset(y: -8)))

                        Spacer(minLength: 0)

                        LiveStageBottomControls(
                            isLive: isLive,
                            audienceLabel: audienceLabel,
                            isPlaying: isPlaying,
                            isMuted: isMuted,
                            isDanmakuEnabled: isDanmakuEnabled,
                            isFullscreen: isFullscreen,
                            chromeNamespace: chromeNamespace,
                            onTogglePlayPause: onTogglePlayPause,
                            onToggleMute: onToggleMute,
                            onToggleDanmaku: onToggleDanmaku,
                            onCompose: onCompose,
                            onToggleFullscreen: onToggleFullscreen
                        )
                        .transition(.opacity.combined(with: .offset(y: 8)))
                    }
                    .padding(.horizontal, isFullscreen ? 20 : 12)
                    .padding(.vertical, isFullscreen ? 12 : 8)
                }
            }
        }
        .animation(.smooth(duration: 0.25), value: showsControls)
    }
}

private struct LiveStageTopControls: View {
    let title: String
    let uname: String
    let isFullscreen: Bool
    let qualities: [LiveQualityOption]
    let currentQn: Int
    let currentQualityLabel: String
    let lineOptions: [LiveLineOption]
    let currentLineIndex: Int
    let pipSupported: Bool
    let pipActive: Bool
    let pipPossible: Bool
    let isVideoFilled: Bool
    let chromeNamespace: Namespace.ID
    let onExitFullscreen: () -> Void
    let onSelectQuality: (Int) -> Void
    let onSelectLine: (Int) -> Void
    let onReconnect: () -> Void
    let onTogglePiP: () -> Void
    let onToggleFill: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if isFullscreen {
                Button(action: onExitFullscreen) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("liveExitFull", in: chromeNamespace)
                .accessibilityLabel("退出全屏")

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(uname)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                if !qualities.isEmpty {
                    Menu {
                        ForEach(qualities) { q in
                            Button {
                                onSelectQuality(q.qn)
                            } label: {
                                if q.qn == currentQn {
                                    Label(q.desc, systemImage: "checkmark")
                                } else {
                                    Text(q.desc)
                                }
                            }
                        }
                    } label: {
                        Text(currentQualityLabel)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if lineOptions.count > 1 {
                    Menu {
                        ForEach(lineOptions) { line in
                            Button {
                                onSelectLine(line.id)
                            } label: {
                                if line.id == currentLineIndex {
                                    Label(line.title, systemImage: "checkmark")
                                } else {
                                    Text(line.title)
                                }
                            }
                        }
                    } label: {
                        Text("线路\(currentLineIndex + 1)")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8)
                            .frame(height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onReconnect) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新直播流")

                if isFullscreen {
                    AirPlayRoutePicker(tintColor: .white)
                        .scaleEffect(0.76)
                        .frame(width: 32, height: 34)
                        .accessibilityLabel("隔空播放")

                    if pipSupported {
                        Button(action: onTogglePiP) {
                            Image(systemName: pipActive ? "pip.exit" : "pip.enter")
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: 32, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!pipPossible && !pipActive)
                        .accessibilityLabel(pipActive ? "退出画中画" : "开启画中画")
                    }

                    Button(action: onToggleFill) {
                        Image(systemName: isVideoFilled ? "rectangle.arrowtriangle.2.inward" : "arrow.up.left.and.arrow.down.right.rectangle")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 32, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isVideoFilled ? "适应画面" : "铺满画面")
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 36)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectID("liveTopActions", in: chromeNamespace)
        }
    }
}

private struct LiveStageBottomControls: View {
    let isLive: Bool
    let audienceLabel: String?
    let isPlaying: Bool
    let isMuted: Bool
    let isDanmakuEnabled: Bool
    let isFullscreen: Bool
    let chromeNamespace: Namespace.ID
    let onTogglePlayPause: () -> Void
    let onToggleMute: () -> Void
    let onToggleDanmaku: () -> Void
    let onCompose: () -> Void
    let onToggleFullscreen: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTogglePlayPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .glassEffectID("livePlayPause", in: chromeNamespace)
            .sensoryFeedback(.impact(weight: .light), trigger: isPlaying)
            .accessibilityLabel(isPlaying ? "暂停直播" : "播放直播")

            LiveStatusBadge(isLive: isLive, audienceLabel: audienceLabel)

            if isFullscreen {
                Button(action: onCompose) {
                    Text("发一条弹幕…")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.86))
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("liveCompose", in: chromeNamespace)
            }

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                Button(action: onToggleMute) {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 14, weight: .medium))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isMuted ? "取消静音" : "静音")

                Button(action: onToggleDanmaku) {
                    Image(systemName: isDanmakuEnabled ? "captions.bubble.fill" : "captions.bubble")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isDanmakuEnabled ? .white : .white.opacity(0.5))
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isDanmakuEnabled ? "关闭画面弹幕" : "开启画面弹幕")

                Button(action: onToggleFullscreen) {
                    Image(systemName: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFullscreen ? "退出全屏" : "全屏播放")
            }
            .padding(.horizontal, 4)
            .frame(height: 36)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectID("liveBottomActions", in: chromeNamespace)
        }
    }
}

private struct LiveStatusBadge: View {
    let isLive: Bool
    let audienceLabel: String?

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isLive ? Color.red : Color.secondary)
                .frame(width: 7, height: 7)

            Text(isLive ? "LIVE" : "未开播")
                .font(.caption2.weight(.bold))
                .tracking(0.5)

            if let audienceLabel, isLive {
                Text("·")
                    .foregroundStyle(.white.opacity(0.6))
                Text(audienceLabel)
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.88))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct LiveAnchorHeader: View {
    let anchorMid: Int64?
    let title: String
    let uname: String
    let faceURL: URL?
    let areaName: String
    let onlineCount: Int
    let watchedText: String?
    let isLive: Bool
    let connectionState: LiveDanmakuClient.ConnectionState
    let isFollowing: Bool
    let isLoggedIn: Bool
    let myMid: Int64?
    let isRegular: Bool
    let onLike: () -> Void
    let onToggleFollow: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let mid = anchorMid {
                NavigationLink {
                    UserProfileView(mid: mid)
                } label: {
                    LiveAnchorInfoLabel(
                        title: title,
                        uname: uname,
                        faceURL: faceURL,
                        areaName: areaName,
                        onlineCount: onlineCount,
                        watchedText: watchedText,
                        isLive: isLive,
                        connectionState: connectionState
                    )
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
            } else {
                LiveAnchorInfoLabel(
                    title: title,
                    uname: uname,
                    faceURL: faceURL,
                    areaName: areaName,
                    onlineCount: onlineCount,
                    watchedText: watchedText,
                    isLive: isLive,
                    connectionState: connectionState
                )
            }

            Spacer(minLength: 8)

            if anchorMid != nil, myMid != nil, isLoggedIn {
                Button(action: onLike) {
                    Image(systemName: "hand.thumbsup")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .tint(.secondary)
                .accessibilityLabel("点赞直播间")
            }

            if anchorMid != nil {
                if isFollowing {
                    Button("已关注", action: onToggleFollow)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .tint(.secondary)
                } else {
                    Button("关注", action: onToggleFollow)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
        .padding(.vertical, 12)
    }
}

private struct LiveAnchorInfoLabel: View {
    let title: String
    let uname: String
    let faceURL: URL?
    let areaName: String
    let onlineCount: Int
    let watchedText: String?
    let isLive: Bool
    let connectionState: LiveDanmakuClient.ConnectionState

    private var connectionIndicatorColor: Color {
        switch connectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected: return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            RemoteImage(url: faceURL, targetPixelWidth: 96)
                .frame(width: 38, height: 38)
                .clipShape(Circle())
                .overlay {
                    Circle()
                        .strokeBorder(isLive ? Color.biliPinkText : Color.primary.opacity(0.08), lineWidth: isLive ? 1.5 : 0.5)
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Circle()
                        .fill(connectionIndicatorColor)
                        .frame(width: 6, height: 6)
                    Text(uname)
                    if !areaName.isEmpty {
                        Text("·")
                        Text(areaName)
                    }
                    if let watchedText, !watchedText.isEmpty {
                        Text("·")
                        Text("\(watchedText)看过")
                    } else if onlineCount > 0 {
                        Text("·")
                        Text("\(Formatters.count(onlineCount))人气")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
    }
}

private struct LiveChatPaneView: View {
    let viewModel: LivePlayerViewModel
    var isChatFocused: FocusState<Bool>.Binding
    let isRegular: Bool
    let hasEmoticons: Bool
    let onSelectSuperChat: (LiveSuperChat) -> Void
    let onOpenEmoticonPicker: () -> Void
    let onRefresh: () -> Void
    let onSend: () -> Void
    let onLike: () -> Void

    @State private var isAutoScrollPaused = false
    @State private var unreadCount = 0

    var body: some View {
        @Bindable var bindableVM = viewModel
        VStack(spacing: 0) {
            if !viewModel.activeSuperChats.isEmpty {
                LiveSuperChatStrip(
                    superChats: viewModel.activeSuperChats,
                    isRegular: isRegular,
                    onSelect: onSelectSuperChat
                )
                Divider()
            }

            LiveChatScrollList(
                messages: viewModel.chat.messages,
                receivedCount: viewModel.chat.receivedCount,
                isRegular: isRegular,
                isAutoScrollPaused: $isAutoScrollPaused,
                unreadCount: $unreadCount
            )
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                LiveChatInputBar(
                    draftMessage: $bindableVM.draftMessage,
                    isSending: viewModel.isSending,
                    hasEmoticons: hasEmoticons,
                    isChatFocused: isChatFocused,
                    isRegular: isRegular,
                    onOpenEmoticonPicker: onOpenEmoticonPicker,
                    onRefresh: onRefresh,
                    onSend: onSend,
                    onLike: onLike
                )
            }
        }
    }
}

private struct LiveSuperChatStrip: View {
    let superChats: [LiveSuperChat]
    let isRegular: Bool
    let onSelect: (LiveSuperChat) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(superChats) { sc in
                    Button {
                        onSelect(sc)
                    } label: {
                        HStack(spacing: 6) {
                            RemoteImage(url: sc.faceURL, targetPixelWidth: 64)
                                .frame(width: 22, height: 22)
                                .clipShape(Circle())
                            Text("¥\(sc.price)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                            Text(sc.text)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)
                                .frame(maxWidth: 140, alignment: .leading)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(hexString: sc.backgroundBottomColorHex) ?? Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, isRegular ? 16 : AppMetrics.pageMargin)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
    }
}

private struct LiveChatScrollList: View {
    let messages: [LiveChatMessage]
    let receivedCount: Int
    let isRegular: Bool
    @Binding var isAutoScrollPaused: Bool
    @Binding var unreadCount: Int

    private static let bottomAnchorID = "live-chat-bottom-anchor"

    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if messages.isEmpty {
                            Text("实时弹幕已就绪，发一条聊聊吧")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 28)
                        } else {
                            ForEach(messages) { msg in
                                LiveChatMessageRow(message: msg)
                            }
                        }
                        Color.clear
                            .frame(height: 1)
                            .id(Self.bottomAnchorID)
                    }
                    .padding(.horizontal, isRegular ? 16 : AppMetrics.pageMargin)
                    .padding(.vertical, 10)
                }
                .onScrollGeometryChange(for: Bool.self) { geo in
                    let distance = max(0, geo.contentSize.height - geo.visibleRect.maxY)
                    return distance < 64
                } action: { _, isNearBottom in
                    if isNearBottom {
                        if isAutoScrollPaused {
                            isAutoScrollPaused = false
                            unreadCount = 0
                        }
                    } else if !messages.isEmpty {
                        isAutoScrollPaused = true
                    }
                }
                .onChange(of: receivedCount) { previous, current in
                    guard isAutoScrollPaused, current > previous else { return }
                    unreadCount = min(999, unreadCount + current - previous)
                }
                .onChange(of: messages.last?.id, initial: true) { _, newID in
                    guard newID != nil, !isAutoScrollPaused else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                    }
                }

                if isAutoScrollPaused {
                    Button {
                        isAutoScrollPaused = false
                        unreadCount = 0
                        withAnimation(.snappy(duration: 0.24)) {
                            proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down")
                                .font(.caption2.weight(.bold))
                            Text(unreadCount > 0 ? "\(unreadCount) 条新消息" : "回到底部")
                                .font(.caption.weight(.semibold).monospacedDigit())
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.snappy(duration: 0.22), value: isAutoScrollPaused)
        }
    }
}

private struct LiveChatMessageRow: View {
    let message: LiveChatMessage

    private var nicknameColor: Color {
        if message.isSuperChat { return .white }
        if let hex = message.unameColor, let parsed = Color(hexString: hex) {
            return parsed
        }
        return message.isSelf ? Color.accentColor : Color.secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if message.isSuperChat {
                HStack(spacing: 6) {
                    Text("SC ¥\(message.price)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.2), in: Capsule())
                    Text(message.nickname)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)

                Text(message.text)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .top, spacing: 6) {
                    if let medalName = message.medalName, message.medalLevel > 0 {
                        HStack(spacing: 2) {
                            Text(medalName)
                            Text("\(message.medalLevel)")
                                .monospacedDigit()
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        if let emoURL = message.emoticonURL {
                            HStack(alignment: .center, spacing: 6) {
                                Text(message.nickname)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(nicknameColor)
                                RemoteImage(
                                    url: emoURL,
                                    contentMode: .fit,
                                    targetPixelWidth: 120,
                                    showsPlaceholderBackground: false
                                )
                                .frame(width: 44, height: 44)
                            }
                        } else {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(message.nickname)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(nicknameColor)
                                Text(message.text)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, message.isSuperChat ? 8 : 6)
        .background(
            message.isSuperChat
                ? AnyShapeStyle(Color(hexString: message.backgroundColorHex ?? "") ?? Color.accentColor)
                : AnyShapeStyle(Color(uiColor: .secondarySystemBackground)),
            in: RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous)
        )
    }
}

private struct LiveChatInputBar: View {
    @Binding var draftMessage: String
    let isSending: Bool
    let hasEmoticons: Bool
    var isChatFocused: FocusState<Bool>.Binding
    let isRegular: Bool
    let onOpenEmoticonPicker: () -> Void
    let onRefresh: () -> Void
    let onSend: () -> Void
    let onLike: () -> Void
    @Namespace private var barNamespace

    private var canSend: Bool {
        !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSending
    }

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 10) {
                Button(action: hasEmoticons ? onOpenEmoticonPicker : onRefresh) {
                    Image(systemName: hasEmoticons ? "face.smiling" : "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .glassEffectID("emoticon", in: barNamespace)
                .accessibilityLabel(hasEmoticons ? "直播表情" : "刷新弹幕")

                TextField("发一条直播弹幕…", text: $draftMessage)
                    .font(.subheadline)
                    .focused(isChatFocused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID("input", in: barNamespace)
                    .submitLabel(.send)
                    .onSubmit(onSend)

                if canSend {
                    Button(action: onSend) {
                        if isSending {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 22, height: 22)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.subheadline.weight(.bold))
                                .frame(width: 22, height: 22)
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .controlSize(.regular)
                    .glassEffectID("send", in: barNamespace)
                    .disabled(isSending)
                    .accessibilityLabel("发送弹幕")
                } else {
                    Button(action: onLike) {
                        Image(systemName: "heart.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.biliPinkText)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .glassEffectID("like", in: barNamespace)
                    .accessibilityLabel("点赞直播间")
                }
            }
        }
        .padding(.horizontal, isRegular ? 16 : AppMetrics.pageMargin)
        .padding(.vertical, 8)
        .animation(.snappy(duration: 0.24), value: canSend)
    }
}

private struct LiveEmoticonPickerSheet: View {
    let groups: [LiveEmoticonGroup]
    let isSending: Bool
    let onSelect: (LiveEmoticon) -> Void

    @State private var selectedGroupID: String = ""

    private var activeGroup: LiveEmoticonGroup? {
        groups.first(where: { $0.id == selectedGroupID }) ?? groups.first
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if groups.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(groups) { group in
                                let isSelected = group.id == (activeGroup?.id ?? "")
                                Button(group.name) {
                                    selectedGroupID = group.id
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                                .tint(isSelected ? Color.accentColor : Color.secondary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    .scrollIndicators(.hidden)
                    Divider()
                }

                if let group = activeGroup, !group.items.isEmpty {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 64, maximum: 84), spacing: 12)],
                            spacing: 12
                        ) {
                            ForEach(group.items) { emo in
                                Button {
                                    onSelect(emo)
                                } label: {
                                    VStack(spacing: 4) {
                                        RemoteImage(
                                            url: emo.url,
                                            contentMode: .fit,
                                            targetPixelWidth: 120,
                                            showsPlaceholderBackground: false
                                        )
                                        .frame(width: 52, height: 52)
                                        if !emo.emoji.isEmpty {
                                            Text(emo.emoji)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(6)
                                    .background(
                                        Color(uiColor: .secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(isSending)
                            }
                        }
                        .padding(16)
                    }
                } else {
                    ContentUnavailableView("暂无可用直播表情", systemImage: "face.smiling")
                }
            }
            .navigationTitle("直播表情")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear {
            if selectedGroupID.isEmpty, let first = groups.first {
                selectedGroupID = first.id
            }
        }
    }
}

private struct LiveFullscreenComposeSheet: View {
    @Binding var draftMessage: String
    let emoticonGroups: [LiveEmoticonGroup]
    let isSending: Bool
    let onSendText: () -> Void
    let onSelectEmoticon: (LiveEmoticon) -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    TextField("发一条直播弹幕…", text: $draftMessage)
                        .textFieldStyle(.roundedBorder)
                        .focused($isFocused)
                        .submitLabel(.send)
                        .onSubmit(onSendText)

                    Button("发送", action: onSendText)
                        .buttonStyle(.borderedProminent)
                        .disabled(isSending || draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                if let firstGroup = emoticonGroups.first, !firstGroup.items.isEmpty {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 60, maximum: 76), spacing: 10)],
                            spacing: 10
                        ) {
                            ForEach(firstGroup.items) { emo in
                                Button {
                                    onSelectEmoticon(emo)
                                } label: {
                                    RemoteImage(
                                        url: emo.url,
                                        contentMode: .fit,
                                        targetPixelWidth: 120,
                                        showsPlaceholderBackground: false
                                    )
                                    .frame(width: 48, height: 48)
                                    .padding(6)
                                    .background(
                                        Color(uiColor: .secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(isSending)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                    }
                } else {
                    Spacer()
                }
            }
            .navigationTitle("发送直播弹幕")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear {
            isFocused = true
        }
    }
}

private struct LiveSuperChatDetailSheet: View {
    let superChat: LiveSuperChat

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                RemoteImage(url: superChat.faceURL, targetPixelWidth: 96)
                    .frame(width: 42, height: 42)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(superChat.nickname)
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("醒目留言 · ¥\(superChat.price)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.88))
                }
                Spacer()
            }

            Text(superChat.text)
                .font(.body.weight(.medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(hexString: superChat.backgroundBottomColorHex) ?? Color.accentColor)
    }
}

@MainActor
final class LiveDanmakuOverlayController {
    weak var canvas: LiveDanmakuCanvasUIView?

    func emit(text: String, colorHex: UInt32, isSelf: Bool) {
        canvas?.emit(text: text, colorHex: colorHex, isSelf: isSelf)
    }

    func clear() {
        canvas?.clearAll()
    }
}

private struct LiveDanmakuOverlayView: UIViewRepresentable {
    let controller: LiveDanmakuOverlayController
    let isEnabled: Bool
    let isPlaying: Bool
    let style: DanmakuStyle

    func makeUIView(context: Context) -> LiveDanmakuCanvasUIView {
        let view = LiveDanmakuCanvasUIView()
        controller.canvas = view
        return view
    }

    func updateUIView(_ uiView: LiveDanmakuCanvasUIView, context: Context) {
        controller.canvas = uiView
        uiView.configure(isEnabled: isEnabled, isPlaying: isPlaying, style: style)
    }

    static func dismantleUIView(_ uiView: LiveDanmakuCanvasUIView, coordinator: ()) {
        uiView.stop()
    }
}

final class LiveDanmakuCanvasUIView: UIView {
    private struct ActiveLiveBullet {
        let layer: CALayer
        let size: CGSize
        let lane: Int
        let startTime: Double
        let duration: Double
    }

    private final class DisplayLinkProxy: NSObject {
        weak var owner: LiveDanmakuCanvasUIView?

        init(owner: LiveDanmakuCanvasUIView) {
            self.owner = owner
        }

        @objc func tick(_ link: CADisplayLink) {
            owner?.tick(link)
        }
    }

    private var style: DanmakuStyle = PlayerSettings.danmakuStyle
    private var isEnabled = true
    private var isPlaying = true
    private var displayLink: CADisplayLink?
    private var activeBullets: [ActiveLiveBullet] = []
    private let bitmapCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        return cache
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopDisplayLink()
        } else if isEnabled && isPlaying && !activeBullets.isEmpty {
            startDisplayLink()
        }
    }

    func configure(isEnabled: Bool, isPlaying: Bool, style: DanmakuStyle) {
        if self.style.fontScale != style.fontScale
            || self.style.strokeStyle != style.strokeStyle
            || self.style.fontWeight != style.fontWeight {
            bitmapCache.removeAllObjects()
        }
        self.style = style
        self.isEnabled = isEnabled
        self.isPlaying = isPlaying

        if !isEnabled {
            isHidden = true
            clearAll()
            return
        }

        isHidden = false
        for bullet in activeBullets {
            bullet.layer.opacity = Float(style.opacity)
        }
        if isPlaying && !activeBullets.isEmpty {
            startDisplayLink()
        } else if !isPlaying {
            stopDisplayLink()
        }
    }

    func emit(text: String, colorHex: UInt32, isSelf: Bool) {
        guard isEnabled, bounds.width > 40, bounds.height > 40 else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !isSelf {
            if style.blockWords.contains(where: { trimmed.localizedCaseInsensitiveContains($0) }) {
                return
            }
            let maxCount = isCompactStage ? 22 : 46
            if activeBullets.count >= maxCount { return }
        }

        let effectiveColor: UInt32 = (style.showColor || isSelf) ? colorHex : 0xFFFFFF
        guard let image = renderBullet(text: trimmed, colorHex: effectiveColor, isSelf: isSelf) else { return }

        let now = CACurrentMediaTime()
        let laneHeight = currentLaneHeight
        let topInset: CGFloat = isCompactStage ? 6 : 12
        let usableHeight = max(laneHeight, bounds.height - topInset * 2)
        let totalLanes = max(1, Int(usableHeight / laneHeight))
        let maxLanes = max(1, Int((usableHeight * CGFloat(style.area)) / laneHeight))
        let safeSpeed = (style.speedScale.isFinite && style.speedScale > 0) ? style.speedScale : 1.0
        let baseSpeed: CGFloat = isCompactStage ? 105 : 138
        let travel = Double(bounds.width / baseSpeed)
        let lengthBonus = Double(image.size.width / (baseSpeed * 2.1))
        let duration = max(4.2, min(11.0, (travel + lengthBonus) / safeSpeed))

        let slots = activeBullets.map {
            DanmakuLanePlanner.ActiveSlot(
                mode: 1,
                lane: $0.lane,
                width: $0.size.width,
                startTime: $0.startTime,
                duration: $0.duration
            )
        }
        guard let lane = DanmakuLanePlanner.pickLane(
            mode: 1,
            width: image.size.width,
            startTime: now,
            duration: duration,
            viewWidth: bounds.width,
            maxLanes: maxLanes,
            active: slots,
            totalLanes: totalLanes,
            preventOverlap: style.preventOverlap
        ) else { return }

        let layer = CALayer()
        layer.anchorPoint = .zero
        layer.bounds = CGRect(origin: .zero, size: image.size)
        layer.contents = image.cgImage
        layer.contentsScale = image.scale
        layer.opacity = Float(style.opacity)
        layer.position = CGPoint(x: bounds.width, y: topInset + CGFloat(lane) * laneHeight)
        self.layer.addSublayer(layer)

        activeBullets.append(
            ActiveLiveBullet(
                layer: layer,
                size: image.size,
                lane: lane,
                startTime: now,
                duration: duration
            )
        )

        if isPlaying {
            startDisplayLink()
        }
    }

    func clearAll() {
        stopDisplayLink()
        for bullet in activeBullets {
            bullet.layer.removeFromSuperlayer()
        }
        activeBullets.removeAll()
    }

    func stop() {
        clearAll()
    }

    private var isCompactStage: Bool {
        bounds.height < 280
    }

    private var currentLaneHeight: CGFloat {
        let fontSize = max(11, (isCompactStage ? 13.5 : 18.0) * CGFloat(style.fontScale))
        let font = UIFont.systemFont(ofSize: fontSize, weight: style.fontWeight.uiWeight)
        return DanmakuLanePlanner.laneHeight(
            fontLineHeight: font.lineHeight,
            extraSpacing: style.lineSpacing.extraPoints
        )
    }

    private func startDisplayLink() {
        guard displayLink == nil, window != nil else { return }
        let proxy = DisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func tick(_ link: CADisplayLink) {
        guard isEnabled, !isHidden else {
            stopDisplayLink()
            return
        }
        let now = link.timestamp
        let width = bounds.width
        let topInset: CGFloat = isCompactStage ? 6 : 12
        let laneHeight = currentLaneHeight

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        activeBullets.removeAll { bullet in
            let progress = (now - bullet.startTime) / bullet.duration
            if progress >= 1.0 {
                bullet.layer.removeFromSuperlayer()
                return true
            }
            let x = width - (width + bullet.size.width) * CGFloat(max(0, progress))
            let y = topInset + CGFloat(bullet.lane) * laneHeight
            bullet.layer.position = CGPoint(x: x, y: y)
            return false
        }
        CATransaction.commit()

        if activeBullets.isEmpty {
            stopDisplayLink()
        }
    }

    private func renderBullet(text: String, colorHex: UInt32, isSelf: Bool) -> UIImage? {
        let fontSize = max(11, (isCompactStage ? 13.5 : 18.0) * CGFloat(style.fontScale))
        let key = "\(colorHex)#\(Int(fontSize * 10))#\(style.strokeStyle.rawValue)#\(style.fontWeight.rawValue)#\(isSelf ? 1 : 0)#\(text)" as NSString
        if let cached = bitmapCache.object(forKey: key) {
            return cached
        }

        let font = UIFont.systemFont(ofSize: fontSize, weight: style.fontWeight.uiWeight)
        let color = UIColor(
            red: CGFloat((colorHex >> 16) & 0xFF) / 255,
            green: CGFloat((colorHex >> 8) & 0xFF) / 255,
            blue: CGFloat(colorHex & 0xFF) / 255,
            alpha: 1
        )

        var fillAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        var strokeAttrs: [NSAttributedString.Key: Any]?

        switch style.strokeStyle {
        case .outline:
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.55)
            shadow.shadowBlurRadius = 2.0
            shadow.shadowOffset = CGSize(width: 0, height: 1)
            strokeAttrs = [
                .font: font,
                .strokeColor: UIColor.black.withAlphaComponent(0.88),
                .strokeWidth: 3.2,
                .shadow: shadow,
            ]
        case .heavy:
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.72)
            shadow.shadowBlurRadius = 2.5
            shadow.shadowOffset = CGSize(width: 0, height: 1.2)
            strokeAttrs = [
                .font: font,
                .strokeColor: UIColor.black.withAlphaComponent(0.96),
                .strokeWidth: 5.0,
                .shadow: shadow,
            ]
        case .shadow:
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.85)
            shadow.shadowBlurRadius = 3.5
            shadow.shadowOffset = CGSize(width: 0, height: 1.5)
            fillAttrs[.shadow] = shadow
        case .none:
            break
        }

        let fillAttr = NSAttributedString(string: text, attributes: fillAttrs)
        let textSize = fillAttr.size()
        let padX: CGFloat = isSelf ? 10 : 5
        let padY: CGFloat = isSelf ? 5 : 4
        let canvasSize = CGSize(width: ceil(textSize.width) + padX * 2, height: ceil(textSize.height) + padY * 2)

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        let image = renderer.image { ctx in
            let drawRect = CGRect(x: padX, y: padY, width: ceil(textSize.width), height: ceil(textSize.height))
            if isSelf {
                let borderRect = CGRect(origin: .zero, size: canvasSize).insetBy(dx: 1, dy: 1)
                let path = UIBezierPath(roundedRect: borderRect, cornerRadius: borderRect.height / 2)
                UIColor.black.withAlphaComponent(0.32).setFill()
                path.fill()
                UIColor.white.withAlphaComponent(0.85).setStroke()
                path.lineWidth = 1.2
                path.stroke()
            }
            if let strokeAttrs {
                NSAttributedString(string: text, attributes: strokeAttrs).draw(in: drawRect)
            }
            fillAttr.draw(in: drawRect)
            _ = ctx
        }

        bitmapCache.setObject(image, forKey: key)
        return image
    }
}

private extension Color {
    init?(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
