import AVFoundation
import AVKit
import SwiftUI

struct OfflinePlayerView: View {
    let item: OfflineDownload
    @State private var player: AVPlayer?
    @State private var errorText: String?
    @State private var reloadID = UUID()
    @State private var screenAwake = OfflinePlaybackScreenAwake()

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
            } else if let errorText {
                ContentUnavailableView {
                    Label("无法播放离线视频", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorText)
                } actions: {
                    Button("重试") { reloadID = UUID() }
                }
            } else {
                ProgressView("正在打开离线文件")
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reloadID) { await prepare() }
        .onDisappear {
            player?.pause()
            screenAwake.detach()
        }
    }

    @MainActor
    private func prepare() async {
        player?.pause()
        screenAwake.detach()
        player = nil
        errorText = nil
        do {
            let files = try DownloadStore.shared.localURLs(for: item)
            let video = AVURLAsset(url: files.video)
            let duration = try await video.load(.duration)
            guard duration.isNumeric, duration.seconds > 0 else { throw OfflineDownloadError.noStream }
            let composition = AVMutableComposition()
            guard let sourceVideo = try await video.loadTracks(withMediaType: .video).first,
                  let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw OfflineDownloadError.noStream
            }
            try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: sourceVideo, at: .zero)
            videoTrack.preferredTransform = try await sourceVideo.load(.preferredTransform)
            let audio = files.audio.map { AVURLAsset(url: $0) } ?? video
            if let sourceAudio = try await audio.loadTracks(withMediaType: .audio).first,
               let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let audioDuration = try await audio.load(.duration)
                let end = CMTimeMinimum(duration, audioDuration)
                if end.isNumeric, end.seconds > 0 {
                    try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: end), of: sourceAudio, at: .zero)
                }
            } else if files.audio != nil {
                throw OfflineDownloadError.noStream
            }
            try Task.checkCancellation()
            PlaybackCoordinator.shared.pauseAll()
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
            let next = AVPlayer(playerItem: AVPlayerItem(asset: composition))
            player = next
            screenAwake.attach(to: next)
            next.play()
        } catch {
            guard !Task.isCancelled else { return }
            errorText = error.localizedDescription
        }
    }
}

@MainActor
private final class OfflinePlaybackScreenAwake {
    private let token = UUID()
    private weak var player: AVPlayer?
    private var observation: NSKeyValueObservation?

    func attach(to player: AVPlayer) {
        detach()
        self.player = player
        observation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] observedPlayer, _ in
            Task { @MainActor [weak self, weak observedPlayer] in
                guard let self, let observedPlayer, self.player === observedPlayer else { return }
                ScreenAwakeController.shared.setActive(observedPlayer.timeControlStatus == .playing, token: self.token)
            }
        }
    }

    func detach() {
        player = nil
        observation?.invalidate()
        observation = nil
        ScreenAwakeController.shared.setActive(false, token: token)
    }

    deinit {
        observation?.invalidate()
        let token = token
        Task { @MainActor in
            ScreenAwakeController.shared.setActive(false, token: token)
        }
    }
}
