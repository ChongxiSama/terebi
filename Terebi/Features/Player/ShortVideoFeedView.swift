import AVKit
import SwiftUI

struct ShortVideoFeedView: View {
    let videos: [VideoCard]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var currentID: String?
    @State private var tasks: [String: Task<Void, Never>] = [:]
    @State private var errors: [String: String] = [:]
    @State private var pool: [String: AVPlaybackEngine] = [:]
    @State private var screenAwakeToken = UUID()
    @State private var isOnScreen = false
    @State private var playbackStates: [String: ShortPlaybackState] = [:]

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()

            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(videos) { video in
                        ShortVideoPage(
                            video: video,
                            engine: pool[video.bvid],
                            isCurrent: currentID == video.bvid,
                            playbackState: playbackStates[video.bvid] ?? ShortPlaybackState(),
                            error: errors[video.bvid],
                            retry: {
                                remove(video.bvid)
                                reconcilePool()
                            }
                        )
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(video.bvid)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $currentID)
            .ignoresSafeArea()

            Button {
                stopAll()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.small)
            .environment(\.colorScheme, .dark)
            .padding(.leading, 16)
            .padding(.top, 10)
            .hoverEffect(.highlight)
            .accessibilityLabel("关闭短视频")

            if horizontalSizeClass == .regular && videos.count > 1 {
                GlassEffectContainer(spacing: 12) {
                    VStack(spacing: 12) {
                        Button {
                            stepPage(by: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .disabled(!canStep(by: -1))
                        .accessibilityLabel("上一个视频")

                        Button {
                            stepPage(by: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .disabled(!canStep(by: 1))
                        .accessibilityLabel("下一个视频")
                    }
                }
                .environment(\.colorScheme, .dark)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .padding(.trailing, 20)
            }
        }
        .background {
            ZStack {
                Button { stepPage(by: -1) } label: { EmptyView() }
                    .keyboardShortcut(.upArrow, modifiers: [])
                Button { stepPage(by: 1) } label: { EmptyView() }
                    .keyboardShortcut(.downArrow, modifiers: [])
                Button { toggleCurrentPlayPause() } label: { EmptyView() }
                    .keyboardShortcut(.space, modifiers: [])
                Button {
                    stopAll()
                    dismiss()
                } label: { EmptyView() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onAppear {
            isOnScreen = true
            PlaybackCoordinator.shared.clearMiniPlayer()
            if currentID == nil {
                currentID = videos.first?.bvid
            }
            reconcilePool()
        }
        .onChange(of: currentID) { _, _ in
            reconcilePool()
        }
        .onDisappear {
            isOnScreen = false
            ScreenAwakeController.shared.setActive(false, token: screenAwakeToken)
            stopAll()
        }
    }

    private func reconcilePool() {
        guard let activeID = currentID,
              let activeIndex = videos.firstIndex(where: { $0.bvid == activeID })
        else {
            for engine in pool.values { engine.pause() }
            updateScreenAwake()
            return
        }

        let keepRange = max(0, activeIndex - 1)...min(videos.count - 1, activeIndex + 1)
        let keepIDs = Set(keepRange.map { videos[$0].bvid })

        for bvid in pool.keys where !keepIDs.contains(bvid) {
            remove(bvid)
        }

        for idx in keepRange {
            let video = videos[idx]
            let id = video.bvid
            if pool[id] == nil {
                let engine = AVPlaybackEngine()
                pool[id] = engine
                playbackStates[id] = ShortPlaybackState()
                engine.onReady = { [weak engine] in
                    guard let engine, pool[id] === engine else { return }
                    playbackStates[id, default: ShortPlaybackState()].isReady = true
                    updatePlaybackState(id: id, engine: engine)
                }
                engine.onStateChange = { [weak engine] in
                    guard let engine, pool[id] === engine else { return }
                    updatePlaybackState(id: id, engine: engine)
                }
                engine.onError = { [weak engine] message in
                    guard let engine, pool[id] === engine else { return }
                    engine.pause()
                    errors[id] = message
                    updateScreenAwake()
                }
                engine.onEndFile = { [weak engine] in
                    guard let engine, pool[id] === engine, currentID == id else { return }
                    engine.seek(to: 0)
                    engine.play()
                }
                tasks[id] = Task {
                    do { try await prepare(video: video, engine: engine) }
                    catch { if !Task.isCancelled { engine.onError?(error.localizedDescription) } }
                }
            }
            if id == activeID { pool[id]?.play() } else { pool[id]?.pause() }
        }
        updateScreenAwake()
    }

    private func updatePlaybackState(id: String, engine: AVPlaybackEngine) {
        var state = playbackStates[id] ?? ShortPlaybackState()
        state.isPlaying = engine.isPlaying
        state.wantsPlayback = engine.wantsPlayback
        state.isBuffering = engine.isBuffering
        playbackStates[id] = state
        updateScreenAwake()
    }

    private func updateScreenAwake() {
        let playing = currentID.map { playbackStates[$0]?.isPlaying == true && errors[$0] == nil } ?? false
        ScreenAwakeController.shared.setActive(isOnScreen && playing, token: screenAwakeToken)
    }

    private func remove(_ id: String) {
        tasks.removeValue(forKey: id)?.cancel()
        errors[id] = nil
        pool.removeValue(forKey: id)?.stop()
        playbackStates[id] = nil
        updateScreenAwake()
    }

    private func prepare(video: VideoCard, engine: AVPlaybackEngine) async throws {
        let detail = try await BiliAPI.detail(bvid: video.bvid)
        let play = try await BiliAPI.playURL(
            bvid: video.bvid,
            cid: detail.cid,
            qn: 80,
            fnval: 4048
        )
        try Task.checkCancellation()

        if let dash = play.dash,
           let stream = dash.video.first(where: { $0.codecid == 7 }) ?? dash.video.first {
            let vCands = PlaybackBuilder.candidates(base: stream.baseURL, backup: stream.backupURL)
            guard !vCands.isEmpty else { throw PlaybackError.noStream }
            try await engine.load(
                videoCandidates: vCands,
                audioTracks: try dash.audioTracks(),
                videoBandwidth: stream.bandwidth ?? 1_500_000,
                videoCodecs: stream.codecs,
                frameRate: stream.frameRate,
                dolbyVision: stream.id == 126,
                width: stream.width,
                height: stream.height,
                startAt: nil
            )
        } else if let raw = play.durl?.first?.url {
            let candidates = PlaybackBuilder.candidates(base: raw, backup: play.durl?.first?.backupURL)
            guard !candidates.isEmpty else { throw PlaybackError.noStream }
            try await engine.load(
                videoCandidates: candidates,
                audioTracks: [],
                videoBandwidth: 1_500_000,
                videoCodecs: nil,
                width: nil,
                height: nil,
                startAt: nil,
                progressive: play
            )
        } else { throw PlaybackError.noStream }
    }

    private func stopAll() {
        for id in pool.keys { remove(id) }
    }

    private func canStep(by delta: Int) -> Bool {
        guard let activeID = currentID,
              let index = videos.firstIndex(where: { $0.bvid == activeID })
        else { return false }
        return videos.indices.contains(index + delta)
    }

    private func stepPage(by delta: Int) {
        guard let activeID = currentID,
              let index = videos.firstIndex(where: { $0.bvid == activeID }),
              videos.indices.contains(index + delta)
        else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            currentID = videos[index + delta].bvid
        }
    }

    private func toggleCurrentPlayPause() {
        guard let activeID = currentID, let engine = pool[activeID] else { return }
        if engine.wantsPlayback { engine.pause() } else { engine.play() }
    }
}

private struct ShortPlaybackState: Equatable {
    var isReady = false
    var isPlaying = false
    var wantsPlayback = false
    var isBuffering = false
}

private struct ShortVideoPage: View {
    let video: VideoCard
    let engine: AVPlaybackEngine?
    let isCurrent: Bool
    let playbackState: ShortPlaybackState
    let error: String?
    let retry: () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black

            if let error {
                VStack(spacing: 12) {
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("重试", action: retry)
                        .buttonStyle(.glassProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let engine {
                Button {
                    guard isCurrent else { return }
                    if engine.wantsPlayback { engine.pause() } else { engine.play() }
                } label: {
                    ShortPlayerLayer(player: engine.player)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playbackState.wantsPlayback ? "暂停视频" : "播放视频")
            }

            if error == nil && !playbackState.isReady {
                RemoteImage(
                    url: video.coverURL,
                    contentMode: .fit,
                    targetPixelWidth: 720,
                    showsPlaceholderBackground: false
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
                ProgressView("加载视频…")
                    .tint(.white)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            } else if error == nil && playbackState.isBuffering {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }

            if error == nil, playbackState.isReady, !playbackState.wantsPlayback, isCurrent {
                Image(systemName: "play.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }

            LinearGradient(
                colors: [.clear, .black.opacity(0.7)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 180)
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 6) {
                if !video.ownerName.isEmpty {
                    Text("@\(video.ownerName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                }
                Text(video.title)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
            }
            .padding(.horizontal, 16)
            .safeAreaPadding(.bottom, 16)
        }
    }
}

struct ShortPlayerLayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerContainer {
        let view = PlayerLayerContainer()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerLayerContainer, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerLayerContainer: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
