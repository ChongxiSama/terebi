import AVFAudio
import AVFoundation
import Foundation
import MediaPlayer
import UIKit

@MainActor
final class AVPlaybackEngine {
    let player = AVPlayer()

    private static weak var owner: AVPlaybackEngine?
    private(set) var wantsPlayback = false
    private var videoEnabled = true
    private var seekID = 0
    private var seeking = false
    private var previewSeekInFlight = false
    private var queuedPreviewTime: Double?
    private var failureObserver: NSObjectProtocol?
    var onRemoteAction: (() -> Void)?
    var onReady: (() -> Void)?
    private let proxy = DASHProxyServer()
    private var currentRate: Float = 1.0
    private var loadToken = UUID()
    private(set) var pendingSeekTime: Double?
    private var retryDirect: (() async throws -> Void)?
    private var retryAudio: (() async throws -> Void)?
    private var playbackRetryTask: Task<Void, Never>?
    private(set) var audioQuality: PlaybackAudioQuality?
    private(set) var isAtmos = false

    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var bufferEmptyObserver: NSKeyValueObservation?
    private var keepUpObserver: NSKeyValueObservation?
    private var timeControlObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var resumeAfterInterruption = false
    private var nowPlayingTitle: String?
    private var nowPlayingArtist: String?
    private var nowPlayingArtworkURL: URL?
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?

    var onStateChange: (() -> Void)?
    var onEndFile: (() -> Void)?
    var onError: ((String) -> Void)?
    var onItemFailure: (([String]) -> Void)?

    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var isHDR = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var bufferedDuration: Double = 0
    var isMuted: Bool { player.isMuted }

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        observeAudioSession()
        observePlayer()
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        statusObserver?.invalidate()
        bufferEmptyObserver?.invalidate()
        keepUpObserver?.invalidate()
        timeControlObserver?.invalidate()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
        for (command, token) in remoteTargets {
            command.removeTarget(token)
        }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        proxy.stop()
    }

    func load(
        videoCandidates: [URL],
        audioTracks: [PlaybackAudioTrack],
        videoBandwidth: Int,
        videoCodecs: String?,
        frameRate: Double? = nil,
        dolbyVision: Bool = false,
        width: Int?,
        height: Int?,
        startAt: Double?,
        progressive: PlayURL? = nil
    ) async throws {
        try Task.checkCancellation()
        let token = UUID()
        loadToken = token
        retryAudio = nil
        retryDirect = nil
        audioQuality = nil
        isAtmos = false
        guard !videoCandidates.isEmpty else { throw PlaybackError.noStream }
        pendingSeekTime = startAt
        isBuffering = true
        isHDR = false
        onStateChange?()

        do {
            if let progressive, (progressive.durl?.count ?? 0) > 1 {
                let prepared = try await PlaybackBuilder.makeItem(from: progressive)
                try Task.checkCancellation()
                guard token == loadToken else { throw CancellationError() }
                install(prepared.item)
                return
            }
            if let first = videoCandidates.first, first.pathExtension.lowercased() == "m3u8" {
                let referer = (first.host?.contains("bilivideo") == true && audioTracks.isEmpty)
                    ? "https://live.bilibili.com/"
                    : "https://www.bilibili.com/"
                let localURL = try await proxy.registerLiveHLS(candidates: videoCandidates, referer: referer)
                guard !Task.isCancelled, loadToken == token else {
                    proxy.unregisterSession(for: localURL)
                    throw CancellationError()
                }
                let item = AVPlayerItem(url: localURL)
                item.preferredForwardBufferDuration = 4
                install(item)
                proxy.retainSession(for: localURL)
                return
            }

            async let videoIdxResult = progressive == nil ? proxy.fetchSegmentIndex(for: videoCandidates) : nil
            var remaining = audioTracks[...]
            var selected: PlaybackAudioTrack?
            var aIdx: ISOBMFFIndex?
            var aCandidateIndex = 0
            while let track = remaining.popFirst() {
                guard !Task.isCancelled, loadToken == token else { throw CancellationError() }
                if let result = await proxy.fetchSegmentIndex(for: track.candidates),
                   track.matches(result.index.audioSampleEntry) {
                    selected = track
                    aIdx = result.index
                    aCandidateIndex = result.candidateIndex
                    break
                }
            }
            let vResult = await videoIdxResult
            let vIdx = vResult?.index
            let vCandidateIndex = vResult?.candidateIndex ?? 0
            guard !Task.isCancelled, loadToken == token else { throw CancellationError() }

            guard audioTracks.isEmpty || selected != nil else { throw PlaybackError.audioIndexUnavailable }
            if progressive == nil && vIdx == nil {
                throw PlaybackError.videoIndexUnavailable
            }

            let isHDRStream = dolbyVision || vIdx?.videoRange == "HLG" || vIdx?.videoRange == "PQ" ||
                videoCodecs?.lowercased().hasPrefix("dv") == true
            var rate = frameRate.flatMap(DASHStream.validFrameRate)
            if isHDRStream, rate == nil, videoCandidates.indices.contains(vCandidateIndex) {
                let url = videoCandidates[vCandidateIndex]
                let asset = AVURLAsset(url: url, options: [PlaybackBuilder.headersOptionKey: PlaybackBuilder.headers])
                if let track = try? await asset.loadTracks(withMediaType: .video).first,
                   let fps = try? await track.load(.nominalFrameRate) {
                    rate = DASHStream.validFrameRate(Double(fps))
                }
                guard !Task.isCancelled, loadToken == token else { throw CancellationError() }
            }
            let descriptor = DASHProxyServer.StreamDescriptor(
                videoCandidates: videoCandidates,
                audioCandidates: selected?.candidates ?? [],
                videoBandwidth: videoBandwidth,
                videoCodecs: videoCodecs,
                width: width,
                height: height,
                videoIndex: vIdx,
                audioIndex: aIdx,
                audioCodec: selected?.codec ?? "mp4a.40.2",
                audioBandwidth: selected?.bandwidth ?? 0,
                frameRate: rate,
                initialVideoIndex: vCandidateIndex,
                initialAudioIndex: aCandidateIndex
            )

            let localURL = try await proxy.register(descriptor: descriptor)
            guard !Task.isCancelled, loadToken == token else {
                proxy.unregisterSession(for: localURL)
                throw CancellationError()
            }

            let item = AVPlayerItem(url: localURL)
            audioQuality = selected?.quality
            isAtmos = selected?.codec == "ec-3" && aIdx?.jocComplexity != nil
            if isHDRStream {
                let hasAudio = aIdx != nil
                let length = vIdx?.totalDuration
                retryDirect = { [weak self] in
                    guard let self, self.loadToken == token else { throw CancellationError() }
                    let direct = try await PlaybackBuilder.directItem(master: localURL, hasAudio: hasAudio)
                    guard !Task.isCancelled, self.loadToken == token else { throw CancellationError() }
                    self.install(direct, length: length)
                }
            }
            if !remaining.isEmpty {
                let alternatives = Array(remaining)
                let retryRate = rate
                retryAudio = { [weak self] in
                    guard let self, self.loadToken == token else { throw CancellationError() }
                    try await self.load(
                        videoCandidates: videoCandidates, audioTracks: alternatives,
                        videoBandwidth: videoBandwidth, videoCodecs: videoCodecs, frameRate: retryRate, dolbyVision: dolbyVision,
                        width: width, height: height, startAt: self.pendingSeekTime ?? self.position
                    )
                }
            }
            item.preferredForwardBufferDuration = 12
            install(item, length: vIdx?.totalDuration)
            proxy.retainSession(for: localURL)
        } catch {
            if token == loadToken {
                isBuffering = false
                onStateChange?()
            }
            throw error
        }
    }

    func loadLiveHLS(
        candidates: [URL],
        referer: String = "https://live.bilibili.com/",
        autoplay: Bool = true
    ) async throws {
        try Task.checkCancellation()
        let token = UUID()
        loadToken = token
        guard !candidates.isEmpty else { throw PlaybackError.noStream }
        pendingSeekTime = nil
        isBuffering = true
        isHDR = false
        onStateChange?()

        do {
            let localURL = try await proxy.registerLiveHLS(candidates: candidates, referer: referer)
            guard !Task.isCancelled, loadToken == token else {
                proxy.unregisterSession(for: localURL)
                throw CancellationError()
            }

            let item = AVPlayerItem(url: localURL)
            item.preferredForwardBufferDuration = 4
            item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
            install(item)
            proxy.retainSession(for: localURL)
            if autoplay {
                play()
            }
        } catch {
            if token == loadToken {
                isBuffering = false
                onStateChange?()
            }
            throw error
        }
    }

    private func install(_ item: AVPlayerItem, length: Double? = nil) {
        seekID += 1
        seeking = false
        previewSeekInFlight = false
        queuedPreviewTime = nil
        position = pendingSeekTime ?? 0
        duration = length ?? 0
        bufferedDuration = 0
        observeItem(item)
        player.replaceCurrentItem(with: item)
        if wantsPlayback && pendingSeekTime == nil { player.rate = currentRate }
    }

    func claimPlayback() {
        guard Self.owner !== self else { return }
        Self.owner?.releasePlayback()
        Self.owner = self
        configureAudioSession()
        configureRemoteCommands()
    }

    func releasePlayback() {
        resumeAfterInterruption = false
        pause()
        guard Self.owner === self else { return }
        Self.owner = nil
        artworkTask?.cancel()
        artworkTask = nil
        for (command, token) in remoteTargets {
            command.removeTarget(token)
            command.isEnabled = false
        }
        remoteTargets.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func play() {
        claimPlayback()
        configureAudioSession()
        wantsPlayback = true
        if let item = player.currentItem, item.duration.seconds.isFinite, item.duration.seconds > 0,
           item.currentTime() >= item.duration, !seeking {
            seek(to: 0)
        }
        if pendingSeekTime == nil && player.currentItem != nil { player.rate = currentRate }
        refreshNowPlayingFromEngine()
        onStateChange?()
    }

    func pause() {
        wantsPlayback = false
        player.pause()
        isPlaying = false
        isBuffering = false
        refreshNowPlayingFromEngine()
        onStateChange?()
    }

    func togglePlayPause() {
        if wantsPlayback { pause() } else { play() }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        if pendingSeekTime != nil {
            pendingSeekTime = clamped
            position = clamped
            onStateChange?()
            return
        }
        guard let item = player.currentItem else { return }
        seekID += 1
        let id = seekID
        seeking = true
        position = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] finished in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item, self.seekID == id else { return }
                self.seeking = false
                let actual = item.currentTime().seconds
                if actual.isFinite { self.position = actual }
                if finished && self.wantsPlayback { self.player.rate = self.currentRate }
                self.refreshNowPlayingFromEngine()
                self.onStateChange?()
            }
        }
    }

    func pauseForShuttle() {
        player.pause()
        previewSeekInFlight = false
        queuedPreviewTime = nil
    }

    func previewSeek(to seconds: Double) {
        guard seconds.isFinite, let item = player.currentItem else { return }
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        position = clamped
        onStateChange?()

        if previewSeekInFlight {
            queuedPreviewTime = clamped
            return
        }

        previewSeekInFlight = true
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.3, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item else { return }
                self.previewSeekInFlight = false
                if let next = self.queuedPreviewTime {
                    self.queuedPreviewTime = nil
                    self.previewSeek(to: next)
                }
            }
        }
    }

    func endShuttle(at seconds: Double?, restoreRate: Float) {
        previewSeekInFlight = false
        queuedPreviewTime = nil
        currentRate = restoreRate
        if let seconds {
            seek(to: seconds)
        } else {
            setSpeed(restoreRate)
        }
    }

    func setSpeed(_ rate: Float) {
        guard rate.isFinite, rate > 0 else { return }
        currentRate = rate
        if wantsPlayback && pendingSeekTime == nil && player.currentItem != nil { player.rate = rate }
        refreshNowPlayingFromEngine()
    }

    func setVolume(_ volume: Double) {
        player.volume = Float(min(max(volume, 0), 1))
    }

    func setMuted(_ muted: Bool) {
        player.isMuted = muted
        onStateChange?()
    }

    func setVideoTrackEnabled(_ enabled: Bool) {
        videoEnabled = enabled
        guard let item = player.currentItem else { return }
        for track in item.tracks {
            if track.assetTrack?.mediaType == .video {
                track.isEnabled = enabled
            }
        }
    }

    func stop(closeProxy: Bool = true) {
        playbackRetryTask?.cancel()
        playbackRetryTask = nil
        retryAudio = nil
        retryDirect = nil
        audioQuality = nil
        isAtmos = false
        releasePlayback()
        statusObserver?.invalidate()
        bufferEmptyObserver?.invalidate()
        keepUpObserver?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        endObserver = nil
        failureObserver = nil
        loadToken = UUID()
        seekID += 1
        pendingSeekTime = nil
        duration = 0
        seeking = false
        previewSeekInFlight = false
        queuedPreviewTime = nil
        player.replaceCurrentItem(with: nil)
        if closeProxy { proxy.stop() } else { proxy.unregisterAll() }
        isPlaying = false
        isBuffering = false
        position = 0
        bufferedDuration = 0
        artworkTask?.cancel()
        artworkTask = nil
        nowPlayingTitle = nil
        nowPlayingArtist = nil
        nowPlayingArtworkURL = nil
        nowPlayingArtwork = nil
        onStateChange?()
    }

    func updateNowPlaying(
        title: String,
        artist: String?,
        artworkURL: URL? = nil,
        duration: Double,
        elapsed: Double,
        rate: Float,
        isPlaying: Bool
    ) {
        guard Self.owner === self else { return }
        nowPlayingTitle = title
        nowPlayingArtist = artist

        if artworkURL != nowPlayingArtworkURL {
            nowPlayingArtworkURL = artworkURL
            nowPlayingArtwork = nil
            artworkTask?.cancel()
            if let artworkURL {
                artworkTask = Task { @MainActor [weak self] in
                    var request = URLRequest(url: artworkURL)
                    request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
                    guard let (data, _) = try? await URLSession.shared.data(for: request),
                          !Task.isCancelled,
                          let image = UIImage(data: data),
                          let self,
                          Self.owner === self,
                          self.nowPlayingArtworkURL == artworkURL
                    else { return }
                    self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    self.refreshNowPlayingFromEngine()
                }
            }
        }

        publishNowPlayingInfo(
            title: title,
            artist: artist,
            duration: duration,
            elapsed: elapsed,
            rate: rate,
            isPlaying: isPlaying
        )
    }

    private func refreshNowPlayingFromEngine() {
        guard Self.owner === self, let title = nowPlayingTitle else { return }
        publishNowPlayingInfo(
            title: title,
            artist: nowPlayingArtist,
            duration: duration,
            elapsed: position,
            rate: currentRate,
            isPlaying: isPlaying || wantsPlayback
        )
    }

    private func publishNowPlayingInfo(
        title: String,
        artist: String?,
        duration: Double,
        elapsed: Double,
        rate: Float,
        isPlaying: Bool
    ) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let artist, !artist.isEmpty {
            info[MPMediaItemPropertyArtist] = artist
        }
        if let artwork = nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if elapsed.isFinite, elapsed >= 0 {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func observePlayer() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard !self.seeking, self.pendingSeekTime == nil, let current = self.player.currentItem else { return }
                let sec = current.currentTime().seconds
                if sec.isFinite, sec >= 0 {
                    self.position = sec
                }
                if let itemDuration = self.player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                }
                self.bufferedDuration = Self.computeBufferedEnd(for: current, position: self.position)
                self.onStateChange?()
            }
        }

        timeControlObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch player.timeControlStatus {
                case .playing:
                    self.isPlaying = true
                    self.isBuffering = false
                case .waitingToPlayAtSpecifiedRate:
                    self.isPlaying = false
                    self.isBuffering = true
                case .paused:
                    self.isPlaying = false
                    self.isBuffering = false
                @unknown default:
                    break
                }
                self.onStateChange?()
            }
        }
    }

    private func observeItem(_ item: AVPlayerItem) {
        statusObserver?.invalidate()
        bufferEmptyObserver?.invalidate()
        keepUpObserver?.invalidate()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }

        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self, weak item] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item else { return }
                self.fail(error ?? item.error, item: item)
            }
        }
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.isBuffering = false
                    if let itemDur = item.duration.seconds as Double?, itemDur.isFinite, itemDur > 0 {
                        self.duration = itemDur
                    }
                    if let resume = self.pendingSeekTime {
                        self.pendingSeekTime = nil
                        self.seek(to: resume)
                    }
                    self.setVideoTrackEnabled(self.videoEnabled)
                    self.onReady?()
                    Task { [weak self] in
                        if let tracks = try? await item.asset.loadTracks(withMediaType: .video),
                           let first = tracks.first,
                           let chars = try? await first.load(.mediaCharacteristics) {
                            guard let self, self.player.currentItem === item else { return }
                            self.isHDR = chars.contains(.containsHDRVideo)
                            self.onStateChange?()
                        }
                    }
                    self.onStateChange?()
                case .failed:
                    self.fail(item.error, item: item)
                default:
                    break
                }
            }
        }

        bufferEmptyObserver = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                if self?.player.currentItem === item && item.isPlaybackBufferEmpty {
                    self?.isBuffering = true
                    self?.onStateChange?()
                }
            }
        }

        keepUpObserver = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                if self?.player.currentItem === item && item.isPlaybackLikelyToKeepUp {
                    self?.isBuffering = false
                    self?.onStateChange?()
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor [weak self] in
                guard let self, let item, self.player.currentItem === item, !self.seeking else { return }
                self.wantsPlayback = false
                self.isPlaying = false
                self.onStateChange?()
                self.onEndFile?()
            }
        }
    }

    private static func computeBufferedEnd(for item: AVPlayerItem, position: Double) -> Double {
        let ranges = item.loadedTimeRanges.map(\.timeRangeValue)
        guard !ranges.isEmpty else { return 0 }
        for range in ranges {
            let start = range.start.seconds
            let end = (range.start + range.duration).seconds
            if start.isFinite, end.isFinite, position >= start - 0.5, position <= end + 0.5 {
                return end
            }
        }
        return ranges.compactMap { range -> Double? in
            let end = (range.start + range.duration).seconds
            return end.isFinite ? end : nil
        }.max() ?? 0
    }

    private static func causes(_ error: Error?) -> [NSError] {
        var result: [NSError] = []
        var current = error as NSError?
        while let cause = current, result.count < 8 {
            result.append(cause)
            current = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }

    static func errorCodes(_ error: Error?, logDomain: String? = nil, logCode: Int? = nil) -> [String] {
        var codes: [String] = []
        for cause in causes(error) {
            let value = "\(cause.domain) \(cause.code)"
            if !codes.contains(value) { codes.append(value) }
        }
        if let logDomain, let logCode {
            let value = "\(logDomain) \(logCode)"
            if !codes.contains(value) { codes.append(value) }
        }
        return codes
    }

    static func shouldRetryDirect(_ error: Error?, logDomain: String?, logCode: Int?) -> Bool {
        if logDomain == NSURLErrorDomain && logCode == NSURLErrorUnsupportedURL { return true }
        return causes(error).contains { $0.domain == NSURLErrorDomain && $0.code == NSURLErrorUnsupportedURL }
    }

    func prepareForRetry() {
        pendingSeekTime = pendingSeekTime ?? position
        player.replaceCurrentItem(with: nil)
        isBuffering = true
        onStateChange?()
    }

    private func fail(_ error: Error?, item: AVPlayerItem? = nil) {
        let event = item?.errorLog()?.events.last
        let cause = error ?? player.error
        let codes = Self.errorCodes(cause, logDomain: event?.errorDomain, logCode: event?.errorStatusCode)
        if !codes.isEmpty, item != nil || !(cause is PlaybackError) { onItemFailure?(codes) }
        let direct = Self.shouldRetryDirect(cause, logDomain: event?.errorDomain, logCode: event?.errorStatusCode) ? retryDirect : nil
        retryDirect = nil
        if let retry = direct ?? retryAudio {
            if direct == nil {
                retryAudio = nil
                audioQuality = nil
                isAtmos = false
            }
            prepareForRetry()
            playbackRetryTask?.cancel()
            playbackRetryTask = Task { [weak self] in
                do {
                    try await retry()
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { return }
                    self?.fail(error)
                }
            }
            return
        }
        isBuffering = false
        onError?(error?.localizedDescription ?? "播放失败")
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType)
            else { return }
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0

            Task { @MainActor [weak self] in
                guard let self, Self.owner === self else { return }
                switch type {
                case .began:
                    self.resumeAfterInterruption = self.wantsPlayback
                    self.pause()
                case .ended:
                    let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                    if options.contains(.shouldResume), self.resumeAfterInterruption {
                        self.play()
                    }
                    self.resumeAfterInterruption = false
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
                  reason == .oldDeviceUnavailable
            else { return }
            Task { @MainActor [weak self] in
                guard Self.owner === self else { return }
                self?.pause()
            }
        }
    }

    private func configureRemoteCommands() {
        guard remoteTargets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [15]

        let playToken = center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, Self.owner === self else { return }
                self.onRemoteAction?()
                self.play()
            }
            return .success
        }
        let pauseToken = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, Self.owner === self else { return }
                self.onRemoteAction?()
                self.pause()
            }
            return .success
        }
        let toggleToken = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, Self.owner === self else { return }
                self.onRemoteAction?()
                self.togglePlayPause()
            }
            return .success
        }
        let seekToken = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let pos = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor [weak self] in
                guard let self, Self.owner === self else { return }
                self.onRemoteAction?()
                self.seek(to: pos.positionTime)
            }
            return .success
        }
        let skipBackToken = center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor [weak self] in
                guard let self, Self.owner === self else { return }
                self.onRemoteAction?()
                self.seek(to: max(0, self.position - interval))
            }
            return .success
        }
        let skipForwardToken = center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor [weak self] in
                guard let self, Self.owner === self else { return }
                self.onRemoteAction?()
                self.seek(to: self.position + interval)
            }
            return .success
        }

        remoteTargets = [
            (center.playCommand, playToken),
            (center.pauseCommand, pauseToken),
            (center.togglePlayPauseCommand, toggleToken),
            (center.changePlaybackPositionCommand, seekToken),
            (center.skipBackwardCommand, skipBackToken),
            (center.skipForwardCommand, skipForwardToken),
        ]
    }
}
