import Observation
import SwiftUI
import UIKit

@MainActor
final class ScreenAwakeController {
    static let shared = ScreenAwakeController()

    private var activeTokens: Set<UUID> = []
    #if targetEnvironment(macCatalyst)
    private var displayActivity: NSObjectProtocol?
    #endif

    private init() {}

    func setActive(_ active: Bool, token: UUID) {
        if active {
            activeTokens.insert(token)
        } else {
            activeTokens.remove(token)
        }
        #if targetEnvironment(macCatalyst)
        if !activeTokens.isEmpty, displayActivity == nil {
            displayActivity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled], reason: "正在播放视频")
        } else if activeTokens.isEmpty, let activity = displayActivity {
            ProcessInfo.processInfo.endActivity(activity)
            displayActivity = nil
        }
        #else
        UIApplication.shared.isIdleTimerDisabled = !activeTokens.isEmpty
        #endif
    }
}

enum PlayMode: String, CaseIterable, Hashable, Sendable {
    case watch = "看"
    case listen = "听"
}

@MainActor
@Observable
final class PlaybackCoordinator {
    static let shared = PlaybackCoordinator()

    private var visible: PlayerViewModel?
    @ObservationIgnored private var onAdvance: ((PlayerViewModel) -> Void)?
    var playMode: PlayMode = .watch
    var miniSession: PlayerViewModel?

    init() {}

    func enter(_ session: PlayerViewModel, onAdvance: ((PlayerViewModel) -> Void)? = nil) {
        if visible !== session { visible?.leave() }
        if miniSession !== session { clearMiniPlayer() }
        playMode = .watch
        session.engine.setVideoTrackEnabled(true)
        visible = session
        self.onAdvance = onAdvance
        configureAutoAdvance(for: session)
        session.activate()
    }

    func setPlayMode(_ mode: PlayMode, for viewModel: PlayerViewModel) {
        playMode = mode
        viewModel.engine.setVideoTrackEnabled(mode == .watch)
    }

    func enterBackgroundListen(_ viewModel: PlayerViewModel) {
        playMode = .listen
        viewModel.engine.setVideoTrackEnabled(false)
        minimize(viewModel)
    }

    func minimize(_ viewModel: PlayerViewModel) {
        if miniSession !== viewModel { miniSession?.close() }
        miniSession = viewModel
    }

    func onLeavePage(_ viewModel: PlayerViewModel) {
        guard visible === viewModel else { return }
        visible = nil
        onAdvance = nil
        if playMode == .listen || viewModel.pip.isActive {
            minimize(viewModel)
        } else if miniSession !== viewModel {
            viewModel.leave()
        }
    }

    private func configureAutoAdvance(for session: PlayerViewModel) {
        session.onAutoPlayVideo = { [weak self, weak session] card in
            guard let self, let session else { return }
            self.advance(from: session, to: card)
        }
    }

    private func advance(from session: PlayerViewModel, to card: VideoCard) {
        guard visible === session || miniSession === session,
              !card.bvid.isEmpty, card.bvid != session.activeBVID else { return }
        let next = PlayerViewModel(card: card)
        let mode = playMode
        let wasVisible = visible === session
        let wasMini = miniSession === session
        session.onAutoPlayVideo = nil
        session.close()
        configureAutoAdvance(for: next)
        if wasVisible { visible = next }
        if wasMini { miniSession = next }
        PlaybackQueue.shared.syncCurrent(bvid: card.bvid)
        next.activate()
        setPlayMode(mode, for: next)
        if wasVisible { onAdvance?(next) }
    }

    var showsMiniBar: Bool {
        miniSession != nil && visible == nil
    }

    func pauseAll() {
        visible?.pause()
        if miniSession !== visible { miniSession?.pause() }
    }

    func reloadStreamsForSessionChange() {
        visible?.reloadStreams()
        if miniSession !== visible { miniSession?.reloadStreams() }
    }

    func clearMiniPlayer() {
        miniSession?.close()
        miniSession = nil
        playMode = .watch
    }
}
