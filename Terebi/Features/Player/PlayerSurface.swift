import AVFoundation
import AVKit
import ImageIO
import MediaPlayer
import SwiftUI
import UIKit

@MainActor
private final class SystemVolumeController {
    weak var slider: UISlider?

    var currentVolume: Double {
        let sessionVolume = Double(AVAudioSession.sharedInstance().outputVolume)
        if sessionVolume > 0 || slider == nil {
            return min(max(sessionVolume, 0), 1)
        }
        return min(max(Double(slider?.value ?? 0), 0), 1)
    }

    func setVolume(_ value: Double) {
        let clamped = Float(min(max(value, 0), 1))
        guard let slider else { return }
        slider.setValue(clamped, animated: false)
        slider.sendActions(for: .valueChanged)
    }
}

private struct SystemVolumeBridge: UIViewRepresentable {
    let controller: SystemVolumeController

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
        view.clipsToBounds = true
        // Keep alpha non-zero and not hidden so iOS suppresses the overlapping system volume HUD.
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        attachSlider(from: view)
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        if controller.slider == nil {
            attachSlider(from: uiView)
        }
    }

    private func attachSlider(from volumeView: MPVolumeView) {
        if let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first {
            controller.slider = slider
        } else {
            Task { @MainActor in
                controller.slider = volumeView.subviews.compactMap { $0 as? UISlider }.first
            }
        }
    }
}

struct AirPlayRoutePicker: UIViewRepresentable {
    var tintColor: UIColor = .white
    var activeTintColor: UIColor = UIColor(named: "AccentColor") ?? .systemPink

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
    }
}

actor VideoShotSheetCache {
    static let shared = VideoShotSheetCache()

    private let cache: NSCache<NSURL, CGImage> = {
        let c = NSCache<NSURL, CGImage>()
        c.countLimit = 8
        return c
    }()
    private var inFlight: [URL: Task<CGImage?, Never>] = [:]

    func clearAll() {
        cache.removeAllObjects()
    }

    func sheetImage(for url: URL) async -> CGImage? {
        if let hit = cache.object(forKey: url as NSURL) {
            return hit
        }
        if let existing = inFlight[url] {
            return await existing.value
        }
        let task = Task<CGImage?, Never> {
            defer { inFlight[url] = nil }
            var request = URLRequest(url: url)
            request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return nil }
            cache.setObject(image, forKey: url as NSURL)
            return image
        }
        inFlight[url] = task
        return await task.value
    }
}

struct PlayerTapPair {
    private static let interval: TimeInterval = 0.28
    private static let radius: CGFloat = 40

    private var time: TimeInterval?
    private var point = CGPoint.zero
    private var wasVisible = false

    mutating func register(at location: CGPoint, time now: TimeInterval, width: CGFloat, visible: Bool) -> Bool? {
        if let time, (0...Self.interval).contains(now - time),
           hypot(location.x - point.x, location.y - point.y) <= Self.radius,
           Self.zone(location.x, width: width) == Self.zone(point.x, width: width) {
            self.time = nil
            return wasVisible
        }
        time = now
        point = location
        wasVisible = visible
        return nil
    }

    private static func zone(_ x: CGFloat, width: CGFloat) -> Int {
        x < width / 3 ? -1 : (x > width / 3 * 2 ? 1 : 0)
    }
}

struct PlayerSurface: View {
    private static let controlsAnimation = Animation.easeOut(duration: 0.16)
    private static let longPressRate: Float = 2

    let viewModel: PlayerViewModel
    let onRetry: () -> Void

    let isLandscape: Bool
    var showsTopOverlayBar: Bool = true
    var isModal: Bool = false
    var stageCornerRadius: CGFloat = 0
    @Binding var expanded: Bool
    @Binding var isVideoFilled: Bool
    @Binding var showsControls: Bool
    let onBack: () -> Void
    var onSceneChange: ((UIWindowScene?) -> Void)? = nil
    var onReturnHome: (() -> Void)? = nil
    let onListenInBackground: () -> Void
    let onComposeDanmaku: () -> Void
    var onOpenDanmakuSettings: (() -> Void)? = nil
    var onInspectDanmaku: (() -> Void)? = nil
    var onOpenQueue: (() -> Void)? = nil

    @State private var scene: UIWindowScene?
    @State private var danmakuStore = DanmakuSettingsStore.shared
    @State private var showLandscapeDanmakuDrawer = false
    @State private var presentedMenu: ObjectIdentifier?
    @State private var hideTask: Task<Void, Never>?
    @State private var screenAwakeToken = UUID()
    @State private var volumeController = SystemVolumeController()
    @State private var suppressSingleTapUntil: TimeInterval = 0
    @State private var taps = PlayerTapPair()

    @State private var seekOverlayAmount = 0
    @State private var seekOverlaySide: SeekSide?
    @State private var seekOverlayTask: Task<Void, Never>?

    @GestureState private var isLongPressHolding = false
    @GestureState private var isPanActive = false
    @State private var longPressEngineID: ObjectIdentifier?
    @State private var isScrubbing = false
    @State private var scrubTarget: Double = 0

    @State private var dragMode: DragMode = .none
    @State private var dragStartValue: Double = 0

    @State private var hudIcon: String?
    @State private var hudValue: Double = 0
    @State private var hudTask: Task<Void, Never>?

    @State private var statusPill: String?
    @State private var statusPillTask: Task<Void, Never>?
    @Namespace private var feedbackNamespace
    @Namespace private var chromeNamespace

    enum SeekSide {
        case left, right
    }

    private enum DragMode {
        case none, horizontal, brightness, volume
    }

    private var gesturesLocked: Bool {
        showLandscapeDanmakuDrawer
    }

    private var isLongPressSpeedActive: Bool {
        longPressEngineID == ObjectIdentifier(viewModel.engine)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                ZStack {
                    Color.black

                    NativePlayerView(
                        engine: viewModel.engine,
                        pip: viewModel.pip,
                        danmakuItems: viewModel.danmakuItems,
                        danmakuRevision: viewModel.danmakuRevision,
                        lastSentDanmaku: viewModel.lastSentDanmaku,
                        danmakuEnabled: viewModel.isDanmakuOn,
                        danmakuStyle: danmakuStore.style,
                        subtitleText: viewModel.activeSubtitleText,
                        isVideoFilled: isVideoFilled,
                        controlsVisible: showsControls && viewModel.isReady && !showLandscapeDanmakuDrawer,
                        playing: viewModel.isPlaying,
                        playbackRate: isLongPressSpeedActive ? Self.longPressRate : viewModel.playbackRate,
                        isLandscape: isLandscape,
                        onScene: { windowScene in
                            Task { @MainActor in
                                scene = windowScene
                                onSceneChange?(windowScene)
                            }
                        }
                    )
                    .id(ObjectIdentifier(viewModel.engine))
                }
                .clipShape(RoundedRectangle(cornerRadius: stageCornerRadius, style: .continuous))
                .ignoresSafeArea(edges: isLandscape ? .all : [])

                gestureLayer(size: proxy.size)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("视频播放器")
                    .accessibilityAction(named: viewModel.wantsPlayback ? "暂停" : "播放") {
                        viewModel.togglePlayPause()
                        scheduleAutoHide()
                    }
                    .accessibilityAction(named: "快进 10 秒") {
                        viewModel.skip(by: 10)
                        scheduleAutoHide()
                    }
                    .accessibilityAction(named: "快退 10 秒") {
                        viewModel.skip(by: -10)
                        scheduleAutoHide()
                    }
                    .accessibilityAction(named: "显示控制栏") {
                        showsControls = true
                        scheduleAutoHide()
                    }

                if viewModel.isReady {
                    controlsOverlay
                        .allowsHitTesting(showsControls && !showLandscapeDanmakuDrawer)
                        .accessibilityHidden(!showsControls || showLandscapeDanmakuDrawer)

                    feedbackOverlays

                    if isLandscape && showLandscapeDanmakuDrawer {
                        ZStack(alignment: .trailing) {
                            Color.black.opacity(0.18)
                                .ignoresSafeArea()
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    withAnimation(.snappy(duration: 0.26)) {
                                        showLandscapeDanmakuDrawer = false
                                    }
                                }

                            DanmakuLandscapeDrawer(
                                isDanmakuOn: viewModel.isDanmakuOn,
                                onToggleDanmaku: viewModel.toggleDanmaku,
                                onClose: {
                                    withAnimation(.snappy(duration: 0.26)) {
                                        showLandscapeDanmakuDrawer = false
                                    }
                                }
                            )
                            .padding(.vertical, 12)
                            .padding(.trailing, 16)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                        .zIndex(20)
                    }
                }

                if viewModel.isReady && (!isLandscape || isLongPressSpeedActive) && viewModel.duration > 0 {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        PlayerAmbientProgressBar(viewModel: viewModel)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: stageCornerRadius, style: .continuous))
                    .opacity((showsControls || isScrubbing) ? 0 : 1)
                    .animation(Self.controlsAnimation, value: showsControls || isScrubbing)
                    .allowsHitTesting(false)
                }

                if viewModel.isReady && viewModel.isBuffering && viewModel.wantsPlayback {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                        .allowsHitTesting(false)
                }

                if !viewModel.isReady {
                    if let error = viewModel.playbackError ?? viewModel.state.errorMessage {
                        errorContent(error)
                    } else {
                        loadingContent
                    }
                }

                if showsTopOverlayBar && !viewModel.isReady {
                    VStack {
                        HStack {
                            leadingNavControl
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(.horizontal, isLandscape ? 16 : 12)
                    .padding(.top, isLandscape ? 8 : 8)
                }
            }
        }
        .background {
            #if !targetEnvironment(macCatalyst)
            SystemVolumeBridge(controller: volumeController)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            #endif
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        #if targetEnvironment(macCatalyst)
        .onContinuousHover { phase in
            if case .active = phase {
                showsControls = true
                scheduleAutoHide()
            }
        }
        #endif
        .onChange(of: viewModel.isPlaying) { _, playing in
            updateScreenAwake()
            if playing {
                scheduleAutoHide()
            }
        }
        .onChange(of: viewModel.wantsPlayback) { _, wantsPlayback in
            if wantsPlayback {
                scheduleAutoHide()
            } else if !isLongPressSpeedActive {
                hideTask?.cancel()
                withAnimation(Self.controlsAnimation) {
                    showsControls = true
                }
            }
        }
        .onChange(of: isLandscape) { _, landscape in
            taps = PlayerTapPair()
            isScrubbing = false
            dragMode = .none
            if !landscape {
                showLandscapeDanmakuDrawer = false
            }
            withAnimation(Self.controlsAnimation) {
                showsControls = true
            }
            scheduleAutoHide()
        }
        .sensoryFeedback(.impact(weight: .light), trigger: expanded)
        .sensoryFeedback(.selection, trigger: viewModel.playbackRate)
        .sensoryFeedback(.selection, trigger: viewModel.isDanmakuOn)
        .onChange(of: showsControls) { _, visible in
            if visible && dragMode == .none {
                hudTask?.cancel()
                hudIcon = nil
            }
        }
        .onChange(of: ObjectIdentifier(viewModel.engine)) { _, _ in
            taps = PlayerTapPair()
        }
        .onChange(of: isScrubbing || gesturesLocked || !viewModel.isReady) { _, blocked in
            if blocked { taps = PlayerTapPair() }
        }
        .onChange(of: isLongPressHolding) { _, holding in
            if !holding && isLongPressSpeedActive {
                endLongPressSpeed()
            }
        }
        .onChange(of: isPanActive) { _, active in
            if !active, dragMode != .none {
                dragMode = .none
                if isScrubbing {
                    isScrubbing = false
                }
                if showsControls {
                    scheduleAutoHide()
                }
            }
        }
        .onAppear {
            updateScreenAwake()
            scheduleAutoHide()
        }
        .onDisappear {
            taps = PlayerTapPair()
            ScreenAwakeController.shared.setActive(false, token: screenAwakeToken)
            hideTask?.cancel()
            seekOverlayTask?.cancel()
            hudTask?.cancel()
            statusPillTask?.cancel()
            endLongPressSpeed()
        }
    }

    private func gestureLayer(size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { value in
                handleTap(at: value.location, width: size.width)
            })
            #if !targetEnvironment(macCatalyst)
            .simultaneousGesture(longPressSpeedGesture)
            .simultaneousGesture(panGesture(size: size))
            .simultaneousGesture(pinchFillGesture)
            #endif
    }

    private func handleTap(at point: CGPoint, width: CGFloat) {
        let now = CACurrentMediaTime()
        guard viewModel.isReady, width > 0, !gesturesLocked, !isLongPressSpeedActive,
              dragMode == .none, !isScrubbing else { return }
        let previous = taps.register(at: point, time: now, width: width, visible: showsControls)
        guard previous != nil || now >= suppressSingleTapUntil else { return }
        withAnimation(Self.controlsAnimation) {
            showsControls = previous ?? !showsControls
        }
        guard previous != nil else {
            if showsControls {
                scheduleAutoHide()
            } else {
                hideTask?.cancel()
            }
            return
        }
        #if targetEnvironment(macCatalyst)
        toggleFullscreen()
        #else
        let third = width / 3
        if point.x < third {
            triggerDoubleTapSeek(delta: -10, side: .left)
        } else if point.x > third * 2 {
            triggerDoubleTapSeek(delta: 10, side: .right)
        } else {
            viewModel.togglePlayPause()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            scheduleAutoHide()
        }
        #endif
    }

    private var longPressSpeedGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.35)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($isLongPressHolding) { value, state, _ in
                if case .second(true, _) = value {
                    state = true
                }
            }
            .onChanged { value in
                guard case .second(true, _) = value else { return }
                if !isLongPressSpeedActive {
                    guard !gesturesLocked, !isScrubbing, viewModel.isReady, dragMode == .none else { return }
                    beginLongPressSpeed()
                }
            }
            .onEnded { _ in
                endLongPressSpeed()
            }
    }

    private func panGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isPanActive) { _, state, _ in
                state = true
            }
            .onChanged { value in
                guard !isLongPressHolding, !isLongPressSpeedActive else { return }
                let translation = value.translation
                if dragMode == .none {
                    guard !gesturesLocked, !isScrubbing else { return }
                    let dx = abs(translation.width)
                    let dy = abs(translation.height)
                    guard max(dx, dy) > 8 else { return }
                    if !isLandscape && value.startLocation.x < 24 && translation.width > dy {
                        return
                    }
                    taps = PlayerTapPair()
                    if dx > dy {
                        guard viewModel.isReady else { return }
                        dragMode = .horizontal
                        dragStartValue = viewModel.currentTime
                        scrubTarget = dragStartValue
                        isScrubbing = true
                        suppressSingleTapUntil = CACurrentMediaTime() + 0.4
                        hideTask?.cancel()
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.55)
                    } else if value.startLocation.x < size.width / 2 {
                        dragMode = .brightness
                        dragStartValue = currentScreenBrightness
                        suppressSingleTapUntil = CACurrentMediaTime() + 0.4
                        hideTask?.cancel()
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.45)
                    } else {
                        dragMode = .volume
                        dragStartValue = volumeController.currentVolume
                        suppressSingleTapUntil = CACurrentMediaTime() + 0.4
                        hideTask?.cancel()
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.45)
                    }
                }

                switch dragMode {
                case .horizontal:
                    let duration = max(viewModel.duration, 1)
                    let span = min(duration, max(90, duration * 0.4))
                    let delta = Double(translation.width / max(size.width, 1)) * span
                    scrubTarget = max(0, min(duration, dragStartValue + delta))
                    isScrubbing = true
                case .brightness:
                    let delta = Double(-translation.height / max(size.height * 0.75, 1))
                    let next = max(0, min(1, dragStartValue + delta))
                    setScreenBrightness(next)
                    showHUD(icon: "sun.max.fill", value: next)
                case .volume:
                    let delta = Double(-translation.height / max(size.height * 0.75, 1))
                    let next = max(0, min(1, dragStartValue + delta))
                    volumeController.setVolume(next)
                    let icon = next <= 0.01 ? "speaker.slash.fill" : (next < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                    showHUD(icon: icon, value: next)
                case .none:
                    break
                }
            }
            .onEnded { _ in
                let endedMode = dragMode
                if endedMode != .none {
                    suppressSingleTapUntil = CACurrentMediaTime() + 0.35
                }
                if endedMode == .horizontal {
                    if viewModel.isReady {
                        viewModel.seek(to: scrubTarget)
                    }
                    isScrubbing = false
                }
                dragMode = .none
                if endedMode != .none, showsControls {
                    scheduleAutoHide()
                }
            }
    }

    private var pinchFillGesture: some Gesture {
        MagnifyGesture()
            .onEnded { value in
                guard !gesturesLocked, !isScrubbing else { return }
                taps = PlayerTapPair()
                suppressSingleTapUntil = CACurrentMediaTime() + 0.35
                if value.magnification > 1.15, !isVideoFilled {
                    isVideoFilled = true
                    showStatusPill("铺满画面")
                } else if value.magnification < 0.88, isVideoFilled {
                    isVideoFilled = false
                    showStatusPill("适应画面")
                }
                if showsControls {
                    scheduleAutoHide()
                }
            }
    }

    private func beginLongPressSpeed() {
        taps = PlayerTapPair()
        longPressEngineID = ObjectIdentifier(viewModel.engine)
        suppressSingleTapUntil = CACurrentMediaTime() + 0.4
        hideTask?.cancel()
        viewModel.engine.setSpeed(Self.longPressRate)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func endLongPressSpeed() {
        guard isLongPressSpeedActive else { return }
        suppressSingleTapUntil = CACurrentMediaTime() + 0.35
        longPressEngineID = nil
        viewModel.engine.setSpeed(viewModel.playbackRate)
        if showsControls {
            scheduleAutoHide()
        }
    }

    private var controlsOverlay: some View {
        GlassEffectContainer(spacing: 8) {
            ZStack {
                ZStack {
                    Color.black.opacity(0.22)
                    VStack(spacing: 0) {
                        if showsTopOverlayBar {
                            LinearGradient(
                                colors: [.black.opacity(0.55), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: isLandscape ? 104 : 68)
                        }
                        Spacer(minLength: 0)
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.7)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: isLandscape ? 132 : 72)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: stageCornerRadius, style: .continuous))
                .ignoresSafeArea(edges: isLandscape ? .all : [])
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(false)

                if showsControls {
                    VStack(spacing: 0) {
                        if showsTopOverlayBar {
                            topBar
                                .transition(.opacity.combined(with: .offset(y: -8)))
                        }
                        if viewModel.isPreviewOnly {
                            Text("试看片段")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .glassEffect(.regular, in: .capsule)
                                .glassEffectTransition(.materialize)
                                .padding(.top, 4)
                        }
                        Spacer(minLength: 0)
                        PlayerBottomBar(
                            viewModel: viewModel,
                            isLandscape: isLandscape,
                            chromeNamespace: chromeNamespace,
                            isScrubbing: $isScrubbing,
                            scrubTarget: $scrubTarget,
                            onCancelHide: { hideTask?.cancel() },
                            onScheduleHide: { scheduleAutoHide() },
                            onMenuChange: menuChanged,
                            onToggleFullscreen: { toggleFullscreen() },
                            onComposeDanmaku: onComposeDanmaku,
                            onOpenDanmakuSettings: openDanmakuSettings
                        )
                        .transition(.opacity.combined(with: .offset(y: 10)))
                    }
                    .padding(.horizontal, isLandscape ? 24 : 12)
                    .padding(.top, isLandscape ? 12 : 8)
                    .padding(.bottom, isLandscape ? 14 : 4)
                }
            }
        }
        .animation(Self.controlsAnimation, value: showsControls)
    }

    private var showsHomeShortcut: Bool {
        onReturnHome != nil && !isModal
    }

    @ViewBuilder
    private var leadingNavControl: some View {
        if showsHomeShortcut {
            HStack(spacing: 0) {
                Button {
                    if isLandscape { toggleFullscreen() } else { onBack() }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(isLandscape ? "退出全屏" : "返回")

                Divider()
                    .frame(height: 16)
                    .overlay(.white.opacity(0.22))

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if isLandscape {
                        expanded = false
                        if let scene, scene.traitCollection.userInterfaceIdiom == .phone {
                            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
                        }
                    }
                    onReturnHome?()
                } label: {
                    Image(systemName: "house")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel("返回主页")
            }
            .padding(.horizontal, 2)
            .frame(minHeight: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectID("leadingNavPill", in: chromeNamespace)
            .glassEffectTransition(.materialize)
        } else {
            Button {
                if isLandscape { toggleFullscreen() } else { onBack() }
            } label: {
                Image(systemName: (!isLandscape && isModal) ? "chevron.down" : "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .glassEffectID("leadingNavPill", in: chromeNamespace)
            .glassEffectTransition(.materialize)
            .hoverEffect(.highlight)
            .accessibilityLabel(isLandscape ? "退出全屏" : (isModal ? "收起播放器" : "返回"))
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            leadingNavControl

            if isLandscape {
                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let online = viewModel.onlineCountText {
                        Text("\(online) 人正在看")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            }

            Spacer(minLength: 12)

            HStack(spacing: 2) {
                if isLandscape {
                    AirPlayRoutePicker(tintColor: .white)
                        .scaleEffect(0.78)
                        .frame(width: 44, height: 44)
                        .accessibilityLabel("隔空播放")

                    Button {
                        triggerBackgroundListen()
                    } label: {
                        Image(systemName: "headphones")
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("后台听视频")
                }

                if viewModel.pip.isSupported {
                    Button {
                        viewModel.pip.toggle()
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: viewModel.pip.isActive ? "pip.exit" : "pip.enter")
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.pip.isPossible && !viewModel.pip.isActive)
                    .accessibilityLabel(viewModel.pip.isActive ? "退出画中画" : "画中画")
                }

                PlayerOptionsMenu(
                    viewModel: viewModel,
                    isVideoFilled: $isVideoFilled,
                    onStatusPill: { showStatusPill($0) },
                    onOpenDanmakuSettings: openDanmakuSettings,
                    onInspectDanmaku: onInspectDanmaku,
                    onOpenQueue: onOpenQueue,
                    onListenInBackground: isLandscape ? nil : triggerBackgroundListen,
                    includesPiP: false,
                    onMenuChange: menuChanged,
                    compactIconSize: 34
                )
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectID("topRightPill", in: chromeNamespace)
            .glassEffectTransition(.materialize)
        }
    }

    private var feedbackOverlays: some View {
        GlassEffectContainer(spacing: 12) {
            ZStack {
                if isLongPressSpeedActive {
                    VStack {
                        longPressSpeedPill
                            .padding(.top, (showsControls && showsTopOverlayBar) ? (isLandscape ? 58 : 52) : (isLandscape ? 22 : 14))
                        Spacer()
                    }
                }

                if isScrubbing {
                    ScrubPreviewOverlay(
                        videoShot: viewModel.videoShot,
                        targetTime: scrubTarget,
                        duration: viewModel.duration
                    )
                }

                if let side = seekOverlaySide, seekOverlayAmount != 0 {
                    HStack {
                        if side == .right { Spacer() }
                        Label(
                            side == .left ? "快退 \(abs(seekOverlayAmount)) 秒" : "快进 \(abs(seekOverlayAmount)) 秒",
                            systemImage: side == .left ? "gobackward.10" : "goforward.10"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .glassEffectID("seekPill", in: feedbackNamespace)
                        .glassEffectTransition(.matchedGeometry)
                        .padding(.horizontal, 28)
                        if side == .left { Spacer() }
                    }
                }

                if let hudIcon {
                    VStack {
                        HStack(spacing: 10) {
                            Image(systemName: hudIcon)
                                .font(.subheadline.weight(.semibold))
                                .contentTransition(.symbolEffect(.replace))
                                .foregroundStyle(.white)
                            ProgressView(value: hudValue, total: 1)
                                .frame(width: 96)
                                .tint(.white)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .glassEffectID("hudPill", in: feedbackNamespace)
                        .glassEffectTransition(.matchedGeometry)
                        .padding(.top, (showsControls && showsTopOverlayBar) ? (isLandscape ? 58 : 52) : (isLandscape ? 30 : 16))
                        Spacer()
                    }
                }

                if let statusPill {
                    Text(statusPill)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassEffect(.regular, in: .capsule)
                        .glassEffectID("statusPill", in: feedbackNamespace)
                        .glassEffectTransition(.matchedGeometry)
                }
            }
        }
        .allowsHitTesting(false)
        .animation(.snappy(duration: 0.24), value: isLongPressSpeedActive)
        .animation(.snappy(duration: 0.24), value: hudIcon)
        .animation(.snappy(duration: 0.24), value: seekOverlaySide)
        .animation(.snappy(duration: 0.24), value: statusPill)
    }

    private var longPressSpeedPill: some View {
        HStack(spacing: 6) {
            Image(systemName: "forward.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)

            Text("2× 倍速播放")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("speedPill", in: feedbackNamespace)
        .glassEffectTransition(.matchedGeometry)
    }

    private func triggerDoubleTapSeek(delta: Int, side: SeekSide) {
        viewModel.skip(by: Double(delta))
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        if seekOverlaySide == side {
            seekOverlayAmount += delta
        } else {
            seekOverlaySide = side
            seekOverlayAmount = delta
        }

        seekOverlayTask?.cancel()
        seekOverlayTask = Task {
            try? await Task.sleep(for: .seconds(0.8))
            if !Task.isCancelled {
                seekOverlaySide = nil
                seekOverlayAmount = 0
            }
        }
        scheduleAutoHide()
    }

    private func openDanmakuSettings() {
        if isLandscape {
            hideTask?.cancel()
            withAnimation(.snappy(duration: 0.26)) {
                showsControls = false
                showLandscapeDanmakuDrawer = true
            }
        } else {
            onOpenDanmakuSettings?()
        }
    }

    private func triggerBackgroundListen() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if isLandscape {
            expanded = false
            if let scene, scene.traitCollection.userInterfaceIdiom == .phone {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        }
        onListenInBackground()
    }

    private func updateScreenAwake() {
        ScreenAwakeController.shared.setActive(viewModel.isPlaying, token: screenAwakeToken)
    }

    private func menuChanged(_ id: ObjectIdentifier, _ presented: Bool) {
        if presented {
            taps = PlayerTapPair()
            presentedMenu = id
            hideTask?.cancel()
        } else if presentedMenu == id {
            presentedMenu = nil
            scheduleAutoHide()
        }
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        guard presentedMenu == nil, !UIAccessibility.isVoiceOverRunning else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, presentedMenu == nil, !UIAccessibility.isVoiceOverRunning,
                  viewModel.isPlaying, !isScrubbing, !isLongPressSpeedActive, dragMode == .none else { return }
            withAnimation(Self.controlsAnimation) {
                showsControls = false
            }
        }
    }

    private func showHUD(icon: String, value: Double) {
        hudIcon = icon
        hudValue = value
        hudTask?.cancel()
        hudTask = Task {
            try? await Task.sleep(for: .seconds(0.9))
            if !Task.isCancelled {
                hudIcon = nil
            }
        }
    }

    private func showStatusPill(_ text: String) {
        statusPill = text
        statusPillTask?.cancel()
        statusPillTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled {
                statusPill = nil
            }
        }
    }

    private var currentScreenBrightness: Double {
        Double(scene?.screen.brightness ?? 0.5)
    }

    private func setScreenBrightness(_ value: Double) {
        scene?.screen.brightness = CGFloat(value)
    }

    private func toggleFullscreen() {
        let entering = !isLandscape
        expanded = entering
        guard let scene, scene.traitCollection.userInterfaceIdiom == .phone else { return }
        let target: UIInterfaceOrientationMask = entering ? .landscape : .portrait
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { error in
            Task { @MainActor in
                showStatusPill("无法旋转屏幕，\(error.localizedDescription)")
            }
        }
        scheduleAutoHide()
    }

    private var loadingContent: some View {
        ZStack {
            Color.black.overlay { RemoteImage(url: viewModel.coverURL) }.clipped()
                .opacity(0.42)
                .clipShape(RoundedRectangle(cornerRadius: stageCornerRadius, style: .continuous))
                .ignoresSafeArea(edges: isLandscape ? .all : [])
            VStack(spacing: 10) {
                ProgressView()
                    .tint(.white)
                if viewModel.state.isLoading {
                    Text("加载中…")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
    }

    private func errorContent(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("重试", action: onRetry)
                .buttonStyle(.glass)
        }
        .foregroundStyle(.white)
    }
}

private struct PlayerAmbientProgressBar: View {
    let viewModel: PlayerViewModel

    var body: some View {
        let total = max(viewModel.duration, 1)
        let played = CGFloat(min(max(viewModel.currentTime / total, 0), 1))
        let buffered = CGFloat(min(max(viewModel.bufferedTime / total, 0), 1))

        ZStack(alignment: .leading) {
            Rectangle()
                .fill(.white.opacity(0.20))

            if buffered > 0 {
                Rectangle()
                    .fill(.white.opacity(0.32))
                    .scaleEffect(x: buffered, y: 1, anchor: .leading)
            }

            Rectangle()
                .fill(Color.accentColor)
                .scaleEffect(x: played, y: 1, anchor: .leading)
        }
        .frame(height: 2)
    }
}

private struct ScrubPreviewOverlay: View {
    let videoShot: VideoShotData?
    let targetTime: Double
    let duration: Double

    @State private var croppedFrame: CGImage?

    private var frameSpec: (url: URL, normalizedRect: CGRect)? {
        videoShot?.frame(at: targetTime)
    }

    private var taskKey: String {
        guard let spec = frameSpec else { return "none" }
        return "\(spec.url.absoluteString)-\(Int(spec.normalizedRect.origin.x * 1000))-\(Int(spec.normalizedRect.origin.y * 1000))"
    }

    var body: some View {
        VStack(spacing: 8) {
            if let croppedFrame {
                Image(decorative: croppedFrame, scale: 1)
                    .resizable()
                    .aspectRatio(16 / 9, contentMode: .fill)
                    .frame(width: 144, height: 81)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.white.opacity(0.32), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.55), radius: 10, y: 4)
            }

            Text("\(Formatters.duration(Int(targetTime))) / \(Formatters.duration(Int(duration)))")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
        }
        .task(id: taskKey) {
            guard let spec = frameSpec else {
                croppedFrame = nil
                return
            }
            guard let sheet = await VideoShotSheetCache.shared.sheetImage(for: spec.url), !Task.isCancelled else {
                return
            }
            let rect = CGRect(
                x: spec.normalizedRect.origin.x * CGFloat(sheet.width),
                y: spec.normalizedRect.origin.y * CGFloat(sheet.height),
                width: spec.normalizedRect.size.width * CGFloat(sheet.width),
                height: spec.normalizedRect.size.height * CGFloat(sheet.height)
            ).integral
            if let cropped = sheet.cropping(to: rect) {
                croppedFrame = cropped
            }
        }
    }
}

private struct PlayerBottomBar: View {
    let viewModel: PlayerViewModel
    let isLandscape: Bool
    let chromeNamespace: Namespace.ID
    @Binding var isScrubbing: Bool
    @Binding var scrubTarget: Double
    let onCancelHide: () -> Void
    let onScheduleHide: () -> Void
    let onMenuChange: (ObjectIdentifier, Bool) -> Void
    let onToggleFullscreen: () -> Void
    let onComposeDanmaku: () -> Void
    let onOpenDanmakuSettings: () -> Void

    var body: some View {
        if isLandscape {
            VStack(spacing: 4) {
                progressRow
                landscapeActionsRow
            }
        } else {
            VStack(spacing: 2) {
                progressRow
                HStack(spacing: 8) {
                    Button {
                        viewModel.togglePlayPause()
                        onScheduleHide()
                    } label: {
                        Image(systemName: viewModel.wantsPlayback ? "pause.fill" : "play.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .hoverEffect(.highlight)
                    .sensoryFeedback(.impact(weight: .light), trigger: viewModel.wantsPlayback)
                    .accessibilityLabel(viewModel.wantsPlayback ? "暂停" : "播放")

                    #if targetEnvironment(macCatalyst)
                    desktopVolumeControl
                    #endif

                    Spacer(minLength: 0)

                    Button {
                        viewModel.toggleDanmaku()
                        onScheduleHide()
                    } label: {
                        Image(systemName: viewModel.isDanmakuOn ? "captions.bubble.fill" : "captions.bubble")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(viewModel.isDanmakuOn ? .white : .white.opacity(0.5))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .hoverEffect(.highlight)
                    .accessibilityLabel(viewModel.isDanmakuOn ? "关闭弹幕" : "开启弹幕")

                    Button(action: onOpenDanmakuSettings) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("弹幕设置")

                    Button(action: onToggleFullscreen) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("全屏播放")
                }
                .frame(minHeight: 44)
            }
        }
    }

    private var progressRow: some View {
        PlayerProgressRow(
            viewModel: viewModel,
            isScrubbing: $isScrubbing,
            scrubTarget: $scrubTarget,
            onCancelHide: onCancelHide,
            onScheduleHide: onScheduleHide
        )
    }

    private var conciseQualityLabel: String {
        guard let label = viewModel.currentQuality?.label else { return "清晰度" }
        let parts = label.split(separator: " ")
        if parts.count >= 2 {
            return String(parts.last ?? Substring(label))
        }
        return label
    }

    #if targetEnvironment(macCatalyst)
    private var desktopVolumeControl: some View {
        HStack(spacing: 6) {
            Button {
                viewModel.toggleMute()
                onScheduleHide()
            } label: {
                Image(systemName: viewModel.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(viewModel.isMuted ? "取消静音" : "静音")
            Slider(
                value: Binding(get: { viewModel.currentVolume }, set: { viewModel.setVolume($0) }),
                in: 0...1,
                onEditingChanged: { editing in
                    if editing { onCancelHide() } else { onScheduleHide() }
                }
            )
            .frame(width: 84)
            .accessibilityLabel("播放器音量")
        }
        .foregroundStyle(.white)
        .tint(.white)
    }
    #endif

    private func landscapeMenu(_ title: String, items: @escaping @MainActor () -> [PlayerMenuItem]) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .accessibilityHidden(true)
            .overlay {
                PlayerMenuButton(title: title, onMenuChange: onMenuChange, items: items)
            }
    }

    private var landscapeActionsRow: some View {
        ViewThatFits(in: .horizontal) {
            landscapeActionsContent
            ScrollView(.horizontal) {
                landscapeActionsContent
            }
            .scrollIndicators(.hidden)
        }
    }

    private var landscapeActionsContent: some View {
        HStack(spacing: 12) {
                #if targetEnvironment(macCatalyst)
                desktopVolumeControl
                #endif
                Button {
                    viewModel.togglePlayPause()
                    onScheduleHide()
                } label: {
                    Image(systemName: viewModel.wantsPlayback ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .offset(x: viewModel.wantsPlayback ? 0 : 1)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("playPause", in: chromeNamespace)
                .glassEffectTransition(.materialize)
                .hoverEffect(.highlight)
                .sensoryFeedback(.impact(weight: .light), trigger: viewModel.wantsPlayback)
                .accessibilityLabel(viewModel.wantsPlayback ? "暂停" : "播放")

                HStack(spacing: 0) {
                    Button {
                        viewModel.toggleDanmaku()
                        onScheduleHide()
                    } label: {
                        Image(systemName: viewModel.isDanmakuOn ? "captions.bubble.fill" : "captions.bubble")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(viewModel.isDanmakuOn ? .white : .white.opacity(0.48))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(viewModel.isDanmakuOn ? "关闭弹幕" : "开启弹幕")

                    Divider()
                        .frame(height: 16)
                        .overlay(.white.opacity(0.22))

                    Button(action: onOpenDanmakuSettings) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("弹幕设置")

                    Divider()
                        .frame(height: 16)
                        .overlay(.white.opacity(0.22))

                    Button(action: onComposeDanmaku) {
                        Text("发弹幕…")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("danmakuPill", in: chromeNamespace)
                .glassEffectTransition(.materialize)

                Spacer(minLength: 12)

                HStack(spacing: 2) {
                    if !viewModel.qualityOptions.isEmpty {
                        landscapeMenu(conciseQualityLabel) { PlayerMenuItems.quality(viewModel) }
                    }

                    landscapeMenu(abs(viewModel.playbackRate - 1) < 0.01 ? "倍速" : String(format: "%.3g×", viewModel.playbackRate)) {
                        PlayerMenuItems.rates(viewModel)
                    }

                    if (viewModel.bangumiContext?.episodes.count ?? 0) > 1 || (viewModel.detail?.pages?.count ?? 0) > 1 {
                        landscapeMenu("选集") { PlayerMenuItems.episodes(viewModel) }
                    }

                    Divider()
                        .frame(height: 16)
                        .overlay(.white.opacity(0.22))

                    Button(action: onToggleFullscreen) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("退出全屏")
                }
                .padding(.leading, 4)
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("actionsPill", in: chromeNamespace)
                .glassEffectTransition(.materialize)
            }
            .padding(.vertical, 2)
    }
}

private struct PlayerProgressRow: View {
    let viewModel: PlayerViewModel
    @Binding var isScrubbing: Bool
    @Binding var scrubTarget: Double
    let onCancelHide: () -> Void
    let onScheduleHide: () -> Void

    private var activePosition: Double {
        isScrubbing ? scrubTarget : viewModel.currentTime
    }

    private var chapterMarkers: [Double] {
        guard viewModel.duration > 0 else { return [] }
        return viewModel.chapters
            .map { $0.from / viewModel.duration }
            .filter { $0 > 0.02 && $0 < 0.98 }
    }

    private var sponsorMarks: [ScrubSponsorMark] {
        guard viewModel.duration > 0 else { return [] }
        let total = viewModel.duration
        return viewModel.sponsorSegments.compactMap { seg in
            let start = min(max(seg.start / total, 0), 1)
            let end = min(max(seg.end / total, 0), 1)
            guard end > start else { return nil }
            return ScrubSponsorMark(id: seg.id, startRatio: start, endRatio: end, category: seg.category)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(Formatters.duration(Int(activePosition)))
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
                .fixedSize()

            PlayerScrubBar(
                currentTime: activePosition,
                duration: viewModel.duration,
                chapterMarkers: chapterMarkers,
                highEnergyPoints: viewModel.highEnergyPoints,
                sponsorMarks: sponsorMarks,
                isScrubbing: $isScrubbing,
                scrubTarget: $scrubTarget,
                onCancelHide: onCancelHide,
                onSeekCommit: { target in
                    viewModel.seek(to: target)
                    onScheduleHide()
                }
            )

            Text(Formatters.duration(Int(viewModel.duration)))
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
                .fixedSize()
        }
    }
}

private struct ScrubSponsorMark: Identifiable, Equatable {
    let id: String
    let startRatio: Double
    let endRatio: Double
    let category: String

    var tintColor: Color {
        switch category {
        case "sponsor": return Color.green
        case "intro": return Color.cyan
        case "outro": return Color.blue
        case "selfpromo": return Color.yellow
        case "interaction": return Color.pink
        default: return Color.orange
        }
    }
}

struct HighEnergyCurveShape: Shape {
    let points: [Double]
    var closed: Bool = true

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard points.count >= 2, rect.width > 0, rect.height > 0 else { return path }

        let count = points.count
        let coords: [CGPoint] = points.enumerated().map { index, raw in
            let x = rect.minX + rect.width * CGFloat(index) / CGFloat(count - 1)
            let clamped = min(max(raw, 0), 1)
            let y = rect.maxY - CGFloat(clamped) * (rect.height - 2)
            return CGPoint(x: x, y: y)
        }

        if closed {
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: coords[0])
        } else {
            path.move(to: coords[0])
        }

        for i in 1..<coords.count {
            let prev = coords[i - 1]
            let curr = coords[i]
            let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
            path.addQuadCurve(to: mid, control: prev)
        }
        if let last = coords.last {
            path.addLine(to: last)
        }
        if closed {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

private struct HighEnergyCurveOverlay: View {
    let points: [Double]
    let isScrubbing: Bool

    var body: some View {
        ZStack {
            HighEnergyCurveShape(points: points, closed: true)
                .fill(
                    LinearGradient(
                        colors: [
                            .white.opacity(isScrubbing ? 0.38 : 0.22),
                            .white.opacity(0.03),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            HighEnergyCurveShape(points: points, closed: false)
                .stroke(.white.opacity(isScrubbing ? 0.52 : 0.26), lineWidth: 1)
        }
        .frame(height: isScrubbing ? 24 : 18)
        .padding(.horizontal, 6)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.2), value: isScrubbing)
    }
}

private struct ScrubTrackMarksOverlay: View {
    let sponsorMarks: [ScrubSponsorMark]
    let chapterMarkers: [Double]

    var body: some View {
        GeometryReader { proxy in
            let horizontalInset: CGFloat = 6
            let usableWidth = max(0, proxy.size.width - horizontalInset * 2)
            let midY = proxy.size.height * 0.5

            ZStack(alignment: .leading) {
                ForEach(sponsorMarks) { mark in
                    let x = horizontalInset + usableWidth * CGFloat(mark.startRatio)
                    let width = max(3, usableWidth * CGFloat(mark.endRatio - mark.startRatio))
                    Capsule()
                        .fill(mark.tintColor.opacity(0.85))
                        .frame(width: width, height: 3.5)
                        .position(x: x + width * 0.5, y: midY)
                }

                ForEach(chapterMarkers, id: \.self) { ratio in
                    let x = horizontalInset + usableWidth * CGFloat(ratio)
                    Circle()
                        .fill(.white.opacity(0.8))
                        .frame(width: 3, height: 3)
                        .position(x: x, y: midY)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct PlayerScrubBar: View {
    let currentTime: Double
    let duration: Double
    var chapterMarkers: [Double] = []
    var highEnergyPoints: [Double] = []
    var sponsorMarks: [ScrubSponsorMark] = []
    @Binding var isScrubbing: Bool
    @Binding var scrubTarget: Double
    let onCancelHide: () -> Void
    let onSeekCommit: (Double) -> Void

    private var safeDuration: Double { max(duration, 1) }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { min(max(isScrubbing ? scrubTarget : currentTime, 0), safeDuration) },
            set: { newValue in
                scrubTarget = min(max(newValue, 0), safeDuration)
            }
        )
    }

    var body: some View {
        Slider(
            value: sliderBinding,
            in: 0...safeDuration,
            onEditingChanged: { editing in
                if editing {
                    scrubTarget = currentTime
                    isScrubbing = true
                    onCancelHide()
                } else {
                    isScrubbing = false
                    onSeekCommit(scrubTarget)
                }
            }
        )
        .tint(.white)
        .sliderThumbVisibility(.hidden)
        .controlSize(.mini)
        .disabled(duration <= 0)
        .overlay {
            if !sponsorMarks.isEmpty || !chapterMarkers.isEmpty {
                ScrubTrackMarksOverlay(
                    sponsorMarks: sponsorMarks,
                    chapterMarkers: chapterMarkers
                )
            }
        }
        .overlay(alignment: .top) {
            if highEnergyPoints.count >= 2 && duration > 0 {
                HighEnergyCurveOverlay(
                    points: highEnergyPoints,
                    isScrubbing: isScrubbing
                )
                .offset(y: isScrubbing ? -14 : -10)
            }
        }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: isScrubbing)
        .accessibilityLabel("播放进度")
        .accessibilityAdjustableAction { direction in
            guard duration.isFinite, duration > 0 else { return }
            let delta: Double
            switch direction {
            case .increment: delta = 10
            case .decrement: delta = -10
            @unknown default: return
            }
            onCancelHide()
            isScrubbing = false
            scrubTarget = min(max(currentTime + delta, 0), duration)
            onSeekCommit(scrubTarget)
        }
        .accessibilityValue("\(Formatters.duration(Int(currentTime))) / \(Formatters.duration(Int(duration)))")
    }
}
