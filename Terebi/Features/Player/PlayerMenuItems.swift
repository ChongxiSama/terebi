import SwiftUI

@MainActor
enum PlayerMenuItems {
    static func quality(_ model: PlayerViewModel) -> [PlayerMenuItem] {
        model.qualityOptions.map { option in
            .action(option.label, selected: option.qn == model.currentQuality?.qn) { model.selectQuality(option) }
        }
    }

    static func rates(_ model: PlayerViewModel) -> [PlayerMenuItem] {
        let rates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
        return rates.map { rate in
            let title = rate == 1 ? "1.0× 正常" : String(format: "%.3g×", rate)
            return .action(title, selected: abs(model.playbackRate - rate) < 0.01) { model.setRate(rate) }
        }
    }

    static func episodes(_ model: PlayerViewModel) -> [PlayerMenuItem] {
        if let episodes = model.bangumiContext?.episodes, episodes.count > 1 {
            return episodes.map { episode in
                let title = episode.longTitle.isEmpty ? "第 \(episode.title) 话" : "第 \(episode.title) 话 \(episode.longTitle)"
                return .action(title, selected: episode.id == model.currentEpisode?.id) { model.selectEpisode(episode) }
            }
        }
        return (model.detail?.pages ?? []).enumerated().map { index, page in
            .action("P\(index + 1) \(page.part ?? "")", selected: page.cid == model.currentPage?.cid) { model.selectPage(page) }
        }
    }
}

struct PlayerOptionsMenu: View {
    @State private var showsPlaybackDiagnostics = false
    let viewModel: PlayerViewModel
    @Binding var isVideoFilled: Bool
    var onStatusPill: ((String) -> Void)? = nil
    var onOpenDanmakuSettings: (() -> Void)? = nil
    var onInspectDanmaku: (() -> Void)? = nil
    var onOpenQueue: (() -> Void)? = nil
    var onListenInBackground: (() -> Void)? = nil
    var includesPiP: Bool = false
    var onMenuChange: ((ObjectIdentifier, Bool) -> Void)? = nil
    var compactIconSize: CGFloat? = nil

    var body: some View {
        let size = compactIconSize ?? 36
        Image(systemName: "ellipsis")
            .font(.system(size: 14, weight: .semibold))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            .overlay {
                PlayerMenuButton(title: "播放设置", onMenuChange: onMenuChange, items: menuItems)
            }
            .alert("播放错误详情", isPresented: $showsPlaybackDiagnostics) {
                Button("复制") {
                    UIPasteboard.general.string = viewModel.playbackDiagnostics
                }
                Button("关闭", role: .cancel) {}
            } message: {
                Text(viewModel.playbackDiagnostics ?? "")
            }
    }

    private func menuItems() -> [PlayerMenuItem] {
        var items: [PlayerMenuItem] = []
        let queue = PlaybackQueue.shared
        if let onOpenDanmakuSettings {
            items.append(.action("弹幕设置", icon: "slider.horizontal.3", perform: onOpenDanmakuSettings))
        }
        if let onInspectDanmaku {
            items.append(.action("查看画面弹幕", icon: "text.bubble", perform: onInspectDanmaku))
        }
        if let onOpenQueue, !queue.isEmpty {
            items.append(.action("播放队列 (\(queue.items.count))", icon: "list.bullet.below.rectangle", perform: onOpenQueue))
        }
        if let onListenInBackground {
            items.append(.action("后台听视频", icon: "headphones", perform: onListenInBackground))
        }
        items.append(.action(
            "缓存视频", icon: "arrow.down.circle",
            enabled: !viewModel.activeBVID.isEmpty || viewModel.currentEpisode != nil,
            perform: viewModel.downloadCurrentVideo
        ))
        if viewModel.playbackDiagnostics != nil {
            items.append(.action("播放错误详情", icon: "exclamationmark.triangle") {
                showsPlaybackDiagnostics = true
            })
        }
        if includesPiP, viewModel.pip.isSupported {
            let pip = viewModel.pip
            items.append(.action(
                pip.isActive ? "退出画中画" : "画中画",
                icon: pip.isActive ? "pip.exit" : "pip.enter",
                enabled: pip.isPossible || pip.isActive
            ) { pip.toggle() })
        }
        if !viewModel.qualityOptions.isEmpty {
            let title = "清晰度" + (viewModel.currentQuality.map { " · \($0.label)" } ?? "")
            items.append(.submenu(title, icon: "sparkles.tv", children: PlayerMenuItems.quality(viewModel)))
        }
        if viewModel.audioOptions.count > 1 {
            let title = "音质 · \(viewModel.currentAudio?.rawValue ?? "加载中")"
            if viewModel.isReady {
                let options: [PlayerMenuItem] = viewModel.audioOptions.map { option in
                    .action(option.rawValue, selected: option == viewModel.currentAudio) {
                        viewModel.selectAudio(option)
                    }
                }
                items.append(.submenu(title, icon: "waveform", children: options))
            } else {
                items.append(.action(title, icon: "waveform", enabled: false) {})
            }
        }
        let rate = String(format: "%.3g×", viewModel.playbackRate)
        items.append(.submenu("倍速 \(rate)", icon: "speedometer", children: PlayerMenuItems.rates(viewModel)))
        if !viewModel.subtitleTracks.isEmpty {
            let off = PlayerMenuItem.action("关闭字幕", selected: viewModel.selectedSubtitleTrack == nil) {
                Task { await viewModel.selectSubtitle(nil) }
            }
            let tracks: [PlayerMenuItem] = viewModel.subtitleTracks.map { track in
                .action(track.title, selected: track.id == viewModel.selectedSubtitleTrack?.id) {
                    Task { await viewModel.selectSubtitle(track) }
                }
            }
            items.append(.submenu("CC 字幕", icon: "text.bubble", children: [off] + tracks))
        }
        let endMode = viewModel.endOfPlaybackMode
        items.append(.submenu("播完行为 · \(endMode.title)", icon: endMode.systemImage, children: EndOfPlaybackMode.allCases.map { mode in
            .action(mode.title, icon: mode.systemImage, selected: mode == endMode) { viewModel.setEndOfPlaybackMode(mode) }
        }))
        let timer = viewModel.sleepTimer
        let modes: [PlayerViewModel.SleepTimerMode] = [.off, .endOfEpisode, .minutes(15), .minutes(30), .minutes(60)]
        items.append(.submenu(timer == .off ? "定时关闭" : "定时关闭 · \(timer.title)", icon: "moon", children: modes.map { mode in
            .action(mode.title, selected: mode == timer) { viewModel.setSleepTimer(mode) }
        }))
        items.append(.action(
            isVideoFilled ? "适应画面" : "铺满画面",
            icon: isVideoFilled ? "rectangle.arrowtriangle.2.inward" : "arrow.up.left.and.arrow.down.right.rectangle"
        ) {
            isVideoFilled.toggle()
            onStatusPill?(isVideoFilled ? "铺满画面" : "适应画面")
        })
        return items
    }
}
