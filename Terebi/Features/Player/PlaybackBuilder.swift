import AVFoundation
import Foundation

enum PlaybackError: LocalizedError {
    case noStream
    case videoIndexUnavailable
    case audioIndexUnavailable
    case noVideoTrack
    case invalidURL
    case playerUnavailable

    var errorDescription: String? {
        switch self {
        case .noStream: return "没有可用的视频流"
        case .videoIndexUnavailable: return "无法获取或解析 DASH 视频索引"
        case .audioIndexUnavailable: return "DASH 音轨索引不可用或编码不匹配"
        case .noVideoTrack: return "视频轨加载失败"
        case .invalidURL: return "视频地址无效"
        case .playerUnavailable: return "播放器初始化失败"
        }
    }
}

struct PreparedPlayback {
    let item: AVPlayerItem
    let qn: Int
}

enum PlaybackBuilder {
    static func mediaURL(_ raw: String) -> URL? {
        let value = raw.hasPrefix("//") ? "https:" + raw : raw
        guard var components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else { return nil }
        if scheme == "http", host != "127.0.0.1" { components.scheme = "https" }
        return components.url
    }

    static func candidates(
        base: String,
        backup: [String]?,
        service: VideoCDNService = PlayerSettings.cdnService,
        customHost: String = PlayerSettings.customCDNHost
    ) -> [URL] {
        let primary = mediaURL(base).map { [$0] } ?? []
        let backups = (backup ?? []).compactMap(mediaURL)
        let original = service == .backupUrl ? (backups + primary) : (primary + backups)
        var ordered: [URL] = []
        var seen = Set<URL>()

        func appendUnique(_ url: URL) {
            if seen.insert(url).inserted {
                ordered.append(url)
            }
        }

        if service.targetHost(customHost: customHost) != nil {
            for url in original where VideoCDNService.canRewriteToMirror(url) {
                appendUnique(service.rewrite(url, customHost: customHost))
            }
        }
        for url in original {
            appendUnique(url)
        }
        return ordered
    }

    static let headersOptionKey = "AVURLAssetHTTPHeaderFieldsKey"

    static let headers: [String: String] = [
        "Referer": "https://www.bilibili.com/",
        "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
    ]

    @MainActor
    static func directItem(master: URL, hasAudio: Bool) async throws -> AVPlayerItem {
        let root = master.deletingLastPathComponent()
        let video = AVURLAsset(url: root.appendingPathComponent("direct.mp4"))
        guard hasAudio else { return AVPlayerItem(asset: video) }
        let audio = AVURLAsset(url: root.appendingPathComponent("direct.m4a"))
        let composition = AVMutableComposition()
        for (asset, type) in [(video, AVMediaType.video), (audio, AVMediaType.audio)] {
            try Task.checkCancellation()
            guard let source = try await asset.loadTracks(withMediaType: type).first,
                  let target = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw PlaybackError.noStream }
            let range = try await source.load(.timeRange)
            guard range.start.isNumeric, range.duration.isNumeric, range.duration.seconds > 0 else {
                throw PlaybackError.noStream
            }
            try target.insertTimeRange(range, of: source, at: .zero)
            if type == .video {
                target.preferredTransform = try await source.load(.preferredTransform)
            }
        }
        return AVPlayerItem(asset: composition)
    }

    @MainActor
    static func makeItem(from play: PlayURL) async throws -> PreparedPlayback {
        let candidateLists = (play.durl ?? []).compactMap { segment -> [URL]? in
            guard let raw = segment.url else { return nil }
            let list = candidates(base: raw, backup: segment.backupURL)
            return list.isEmpty ? nil : list
        }

        guard !candidateLists.isEmpty, candidateLists.count == play.durl?.count else {
            throw PlaybackError.noStream
        }

        if candidateLists.count == 1 {
            for url in candidateLists[0] {
                try Task.checkCancellation()
                let asset = AVURLAsset(url: url, options: [headersOptionKey: headers])
                if (try? await asset.loadTracks(withMediaType: .video).first) != nil {
                    return PreparedPlayback(item: AVPlayerItem(asset: asset), qn: play.quality ?? 0)
                }
            }
            throw PlaybackError.noVideoTrack
        }

        let composition = AVMutableComposition()
        let videoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        let audioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )

        var cursor = CMTime.zero
        var inserted = false

        for urls in candidateLists {
            var loaded: (asset: AVURLAsset, duration: CMTime, video: AVAssetTrack)?
            for url in urls {
                try Task.checkCancellation()
                let asset = AVURLAsset(url: url, options: [headersOptionKey: headers])
                if let duration = try? await asset.load(.duration),
                   let sourceVideo = try? await asset.loadTracks(withMediaType: .video).first {
                    loaded = (asset, duration, sourceVideo)
                    break
                }
            }
            guard let loaded else { throw PlaybackError.noVideoTrack }

            try videoTrack?.insertTimeRange(
                CMTimeRange(start: .zero, duration: loaded.duration),
                of: loaded.video,
                at: cursor
            )
            if let sourceAudio = try? await loaded.asset.loadTracks(withMediaType: .audio).first {
                try audioTrack?.insertTimeRange(
                    CMTimeRange(start: .zero, duration: loaded.duration),
                    of: sourceAudio,
                    at: cursor
                )
            }
            if let transform = try? await loaded.video.load(.preferredTransform) {
                videoTrack?.preferredTransform = transform
            }
            cursor = CMTimeAdd(cursor, loaded.duration)
            inserted = true
        }

        guard inserted else {
            throw PlaybackError.noVideoTrack
        }

        return PreparedPlayback(item: AVPlayerItem(asset: composition), qn: play.quality ?? 0)
    }
}

enum PlaybackAudioQuality: String, Identifiable, Codable, Sendable {
    case dolby = "杜比音频"
    case lossless = "Hi-Res"
    case standard = "标准"

    var id: Self { self }
}

struct PlaybackAudioTrack: Sendable {
    let quality: PlaybackAudioQuality
    let candidates: [URL]
    let codec: String
    let bandwidth: Int

    func matches(_ sampleEntry: String?) -> Bool {
        guard let sampleEntry else { return true }
        return sampleEntry == codec || (sampleEntry == "mp4a" && codec.hasPrefix("mp4a."))
    }
}

extension DASHEntity {
    func audioTracks(preferred: PlaybackAudioQuality? = nil) throws -> [PlaybackAudioTrack] {
        var streams = (dolby?.audio ?? []).map { ($0, PlaybackAudioQuality.dolby) }
        if let lossless = flac?.audio { streams.append((lossless, .lossless)) }
        streams += (audio ?? []).map { ($0, PlaybackAudioQuality.standard) }
        var best: [PlaybackAudioQuality: PlaybackAudioTrack] = [:]
        for (stream, source) in streams {
            let quality: PlaybackAudioQuality
            let codec: String
            switch stream.codecs?.lowercased() ?? "" {
            case "ec-3", "ec+3", "eac3", "e-ac-3":
                quality = .dolby
                codec = "ec-3"
            case "ac-3", "ac3":
                quality = .dolby
                codec = "ac-3"
            case "flac":
                quality = .lossless
                codec = "fLaC"
            case "mp4a.40.2", "mp4a.40.5", "mp4a.40.29", "mp4a.40.42":
                quality = .standard
                codec = stream.codecs?.lowercased() ?? "mp4a.40.2"
            case "":
                quality = source
                switch source {
                case .dolby: codec = "ec-3"
                case .lossless: codec = "fLaC"
                case .standard: codec = "mp4a.40.2"
                }
            default: continue
            }
            let urls = PlaybackBuilder.candidates(base: stream.baseURL, backup: stream.backupURL)
            let bandwidth = max(0, stream.bandwidth ?? 0)
            guard !urls.isEmpty, bandwidth > (best[quality]?.bandwidth ?? -1) else { continue }
            best[quality] = PlaybackAudioTrack(quality: quality, candidates: urls, codec: codec, bandwidth: bandwidth)
        }
        guard streams.isEmpty || !best.isEmpty else { throw PlaybackError.noStream }
        let order: [PlaybackAudioQuality] = [.dolby, .lossless, .standard]
        if let preferred, let track = best[preferred] {
            if preferred == .standard { return [track] }
            return [track] + order.filter { $0 != preferred }.compactMap { best[$0] }
        }
        return order.compactMap { best[$0] }
    }
}
