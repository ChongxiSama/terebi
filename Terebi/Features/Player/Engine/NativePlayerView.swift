import AVFoundation
import AVKit
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class PiPSession: NSObject, AVPictureInPictureControllerDelegate {
    let isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    private(set) var isActive = false
    private(set) var isPossible = false
    private var controller: AVPictureInPictureController?
    private var observation: NSKeyValueObservation?

    func attach(_ layer: AVPlayerLayer) {
        guard isSupported, !isActive else { return }
        controller = AVPictureInPictureController(playerLayer: layer)
        controller?.delegate = self
        observation = controller?.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            Task { @MainActor in
                guard self?.controller === controller else { return }
                self?.isPossible = controller.isPictureInPicturePossible
            }
        }
    }

    func toggle() {
        if isActive { controller?.stopPictureInPicture() }
        else if isPossible { controller?.startPictureInPicture() }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.isActive = true }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.isActive = false }
    }
}

struct NativePlayerView: UIViewRepresentable {
    let engine: AVPlaybackEngine
    let pip: PiPSession
    let danmakuItems: [Danmaku]
    var danmakuRevision: Int = 0
    var lastSentDanmaku: Danmaku? = nil
    let danmakuEnabled: Bool
    let danmakuStyle: DanmakuStyle
    let subtitleText: String?
    let isVideoFilled: Bool

    var controlsVisible = false
    var playing = false
    var playbackRate: Float = 1.0
    var isLandscape = false
    var onScene: ((UIWindowScene?) -> Void)? = nil

    final class Canvas: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        let danmaku = DanmakuCanvasView()
        let caption = UILabel()
        var sceneChanged: ((UIWindowScene?) -> Void)?
        var controlsVisible = false
        var isLandscape = false
        var preventSubtitleOverlap = true
        weak var attachedPlayer: AVPlayer?
        weak var pipSession: PiPSession?
        private var backgroundObserver: NSObjectProtocol?
        private var foregroundObserver: NSObjectProtocol?

        func startBackgroundObservers() {
            #if !targetEnvironment(macCatalyst)
            guard backgroundObserver == nil else { return }
            let center = NotificationCenter.default
            backgroundObserver = center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let allowsBackgroundAudio = PlayerSettings.backgroundPlaybackEnabled
                        || PlaybackCoordinator.shared.playMode == .listen
                    guard allowsBackgroundAudio, self.pipSession?.isActive != true else { return }
                    // Detach AVPlayerLayer in background so iOS keeps audio playing without PiP.
                    self.playerLayer.player = nil
                }
            }
            foregroundObserver = center.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let player = self.attachedPlayer else { return }
                    if self.playerLayer.player !== player {
                        self.playerLayer.player = player
                    }
                }
            }
            #endif
        }

        func stopBackgroundObservers() {
            if let backgroundObserver {
                NotificationCenter.default.removeObserver(backgroundObserver)
                self.backgroundObserver = nil
            }
            if let foregroundObserver {
                NotificationCenter.default.removeObserver(foregroundObserver)
                self.foregroundObserver = nil
            }
        }

        deinit {
            if let backgroundObserver {
                NotificationCenter.default.removeObserver(backgroundObserver)
            }
            if let foregroundObserver {
                NotificationCenter.default.removeObserver(foregroundObserver)
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            sceneChanged?(window?.windowScene)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let controlsClearance: CGFloat = isLandscape
                ? min(92, bounds.height * 0.28)
                : min(44, bounds.height * 0.22)
            let captionBottom = safeAreaInsets.bottom + (controlsVisible ? controlsClearance : 8)
            let maxCaptionWidth = max(0, safeAreaLayoutGuide.layoutFrame.width - 32)
            let size = caption.sizeThatFits(CGSize(width: maxCaptionWidth, height: 64))
            let paddedWidth = min(maxCaptionWidth, size.width + 16)
            let paddedHeight = size.height + 6
            caption.frame = CGRect(
                x: bounds.midX - paddedWidth / 2,
                y: max(0, bounds.height - captionBottom - paddedHeight),
                width: paddedWidth,
                height: paddedHeight
            )

            // Keep danmaku frame independent of caption visibility to prevent full-screen flicker on cue changes.
            let danmakuTop = max(safeAreaInsets.top, 6)
            let horizontalInsetLeft = isLandscape ? safeAreaInsets.left : 0
            let horizontalInsetRight = isLandscape ? safeAreaInsets.right : 0
            danmaku.frame = bounds.inset(
                by: UIEdgeInsets(
                    top: danmakuTop,
                    left: horizontalInsetLeft,
                    bottom: safeAreaInsets.bottom,
                    right: horizontalInsetRight
                )
            )
            danmaku.updateBottomAvoidanceInset(computedBottomAvoidanceInset())
        }

        func computedBottomAvoidanceInset() -> CGFloat {
            var inset: CGFloat = 0
            if preventSubtitleOverlap, !caption.isHidden, caption.frame.height > 0 {
                let captionTopInDanmaku = caption.frame.minY - danmaku.frame.minY
                inset = max(inset, max(0, danmaku.bounds.height - captionTopInDanmaku + 6))
            }
            if controlsVisible {
                let controlsInset: CGFloat = isLandscape ? 82 : 36
                inset = max(inset, controlsInset)
            }
            return inset
        }
    }

    func makeUIView(context: Context) -> Canvas {
        let view = Canvas()
        view.isUserInteractionEnabled = false
        view.clipsToBounds = true
        view.sceneChanged = onScene
        view.attachedPlayer = engine.player
        view.pipSession = pip
        view.playerLayer.player = engine.player
        view.startBackgroundObservers()
        view.addSubview(view.danmaku)
        view.danmaku.player = engine.player
        let caption = view.caption
        caption.font = .systemFont(ofSize: 16, weight: .medium)
        caption.textColor = .white
        caption.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        caption.layer.cornerRadius = 6
        caption.clipsToBounds = true
        caption.numberOfLines = 2
        caption.textAlignment = .center
        caption.isHidden = true
        view.addSubview(caption)
        pip.attach(view.playerLayer)
        return view
    }

    func updateUIView(_ view: Canvas, context: Context) {
        let targetGravity: AVLayerVideoGravity = isVideoFilled ? .resizeAspectFill : .resizeAspect
        if view.playerLayer.videoGravity != targetGravity {
            view.playerLayer.videoGravity = targetGravity
        }

        let normalizedSubtitle = subtitleText.flatMap { $0.isEmpty ? nil : $0 }
        let layoutNeedsUpdate = view.controlsVisible != controlsVisible
            || view.isLandscape != isLandscape
            || view.preventSubtitleOverlap != danmakuStyle.preventSubtitleOverlap
            || view.caption.text != normalizedSubtitle

        if layoutNeedsUpdate {
            view.controlsVisible = controlsVisible
            view.isLandscape = isLandscape
            view.preventSubtitleOverlap = danmakuStyle.preventSubtitleOverlap
            let caption = view.caption
            if let text = normalizedSubtitle {
                caption.text = text
                caption.isHidden = false
            } else {
                caption.text = nil
                caption.isHidden = true
            }
            view.setNeedsLayout()
        }

        view.danmaku.configure(
            items: danmakuItems,
            revision: danmakuRevision,
            lastSent: lastSentDanmaku,
            enabled: danmakuEnabled,
            style: danmakuStyle,
            isPlaying: playing,
            playbackRate: playbackRate,
            bottomAvoidanceInset: view.computedBottomAvoidanceInset()
        )
    }

    static func dismantleUIView(_ view: Canvas, coordinator: ()) {
        view.stopBackgroundObservers()
        view.danmaku.stop()
    }
}
