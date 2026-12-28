import AVFoundation
import Foundation
import Observation

struct OfflineDownload: Codable, Identifiable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case queued, downloading, paused, failed, completed
    }

    let id: UUID
    let bvid: String
    var cid: Int64?
    let episodeID: Int64?
    let title: String
    let quality: Int
    let createdAt: Date
    var status: Status
    var progress: Double
    var bytes: Int64
    var videoFile: String?
    var audioFile: String?
    var audioQuality: PlaybackAudioQuality?
    var error: String?
}

enum OfflineDownloadError: LocalizedError {
    case invalidVideo, noStream, unsupported, preview, storage, expired, response(Int), missingFile

    var errorDescription: String? {
        switch self {
        case .invalidVideo: return "视频信息无效，无法缓存"
        case .noStream: return "没有可缓存的视频流，请确认账号有权播放"
        case .unsupported: return "当前视频没有可离线保存的 MP4/DASH 格式"
        case .preview: return "当前账号只能试看，不能保存完整视频"
        case .storage: return "设备可用空间不足，请清理空间后重试"
        case .expired: return "视频地址已失效，请重新缓存"
        case .response(let code): return "缓存失败，服务器返回 HTTP \(code)，请稍后重试"
        case .missingFile: return "离线文件不存在，请删除任务后重新缓存"
        }
    }
}

@MainActor
@Observable
final class DownloadStore {
    static let shared = DownloadStore()
    private(set) var items: [OfflineDownload] = []
    private(set) var storageError: String?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var activeID: UUID?
    @ObservationIgnored private var activeGeneration = UUID()
    @ObservationIgnored private var failedToLoad = false
    @ObservationIgnored private let root: URL
    @ObservationIgnored private let session: URLSession

    init(directory: URL? = nil) {
        root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OfflineDownloads", isDirectory: true)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 6
        session = URLSession(configuration: configuration)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var location = root
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try location.setResourceValues(values)
            let manifest = root.appendingPathComponent("index.json")
            if FileManager.default.fileExists(atPath: manifest.path) {
                items = try JSONDecoder().decode([OfflineDownload].self, from: Data(contentsOf: manifest))
                for index in items.indices where items[index].status == .downloading || items[index].status == .queued {
                    items[index].status = .paused
                    items[index].error = "缓存已中断，请点击「重新缓存」"
                }
            }
        } catch {
            failedToLoad = true
            storageError = error.localizedDescription
        }
    }

    func enqueue(bvid: String, cid: Int64? = nil, title: String, episodeID: Int64? = nil, quality: Int = 80, audioQuality: PlaybackAudioQuality? = nil) throws {
        guard !failedToLoad else { throw CocoaError(.fileReadCorruptFile) }
        try Self.validateIdentity(bvid: bvid, cid: cid, episodeID: episodeID)
        guard !items.contains(where: { $0.bvid == bvid && (cid == nil || $0.cid == cid) && $0.episodeID == episodeID }) else { return }
        items.insert(OfflineDownload(
            id: UUID(), bvid: bvid, cid: cid, episodeID: episodeID,
            title: title.isEmpty ? (bvid.isEmpty ? "剧集 EP\(episodeID ?? 0)" : bvid) : title, quality: max(16, min(quality, 127)), createdAt: Date(),
            status: .queued, progress: 0, bytes: 0, audioQuality: audioQuality
        ), at: 0)
        guard persist() else {
            items.removeFirst()
            throw CocoaError(.fileWriteUnknown)
        }
        startNext()
    }

    static func validateIdentity(bvid: String, cid: Int64?, episodeID: Int64?) throws {
        guard cid.map({ $0 > 0 }) ?? true, episodeID.map({ $0 > 0 }) ?? true else {
            throw OfflineDownloadError.invalidVideo
        }
        let validBVID = bvid.range(of: "^BV[0-9A-Za-z]{10}$", options: .regularExpression) != nil
        let episodeOnly = bvid.isEmpty && episodeID != nil && cid != nil
        guard validBVID || episodeOnly else { throw OfflineDownloadError.invalidVideo }
    }

    func cancel(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].status != .completed else { return }
        items[index].status = .paused
        items[index].error = nil
        persist()
        if activeID == id { worker?.cancel() }
    }

    func retry(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].status == .paused || items[index].status == .failed else { return }
        items[index].status = .queued
        items[index].error = nil
        items[index].progress = 0
        items[index].bytes = 0
        guard persist() else { items[index].status = .failed; return }
        startNext()
    }

    func remove(_ id: UUID) throws {
        if activeID == id { worker?.cancel() }
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        items.removeAll { $0.id == id }
        persist()
    }

    func localURLs(for item: OfflineDownload) throws -> (video: URL, audio: URL?) {
        guard item.status == .completed, let videoName = item.videoFile else { throw OfflineDownloadError.missingFile }
        let folder = root.appendingPathComponent(item.id.uuidString, isDirectory: true)
        func file(_ name: String) throws -> URL {
            guard name == "video.mp4" || name == "audio.mp4" else { throw OfflineDownloadError.missingFile }
            let url = folder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { throw OfflineDownloadError.missingFile }
            return url
        }
        return (try file(videoName), try item.audioFile.map(file))
    }

    private func startNext() {
        guard worker == nil, let item = items.reversed().first(where: { $0.status == .queued }) else { return }
        activeID = item.id
        activeGeneration = UUID()
        worker = Task { [weak self] in
            guard let self else { return }
            await self.run(item)
            self.worker = nil
            self.activeID = nil
            self.startNext()
        }
    }

    private func run(_ item: OfflineDownload) async {
        guard !Task.isCancelled, items.contains(where: { $0.id == item.id && $0.status == .queued }) else { return }
        let generation = activeGeneration
        let folder = root.appendingPathComponent(item.id.uuidString, isDirectory: true)
        update(item.id) { $0.status = .downloading; $0.error = nil }
        do {
            try Self.validateIdentity(bvid: item.bvid, cid: item.cid, episodeID: item.episodeID)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.checkSpace(at: root)
            let cid: Int64
            if let existing = item.cid { cid = existing }
            else { cid = try await BiliAPI.detail(bvid: item.bvid).cid }
            try Task.checkCancellation()
            guard cid > 0 else { throw OfflineDownloadError.invalidVideo }
            update(item.id) { $0.cid = cid }
            let result: PlayURL
            if let episode = item.episodeID {
                result = try await BiliAPI.pgcPlayURL(epId: episode, cid: cid, qn: item.quality)
            } else {
                result = try await BiliAPI.playURL(bvid: item.bvid, cid: cid, qn: item.quality, fnval: 4048)
            }
            try Task.checkCancellation()
            guard result.isPreview != 1 else { throw OfflineDownloadError.preview }
            let sources = try Self.sources(from: result, quality: item.quality, audioQuality: item.audioQuality)
            var totalBytes: Int64 = 0
            for (offset, source) in sources.enumerated() {
                try Task.checkCancellation()
                let destination = folder.appendingPathComponent(source.name)
                let completedBytes = totalBytes
                let delegate = DownloadProgressDelegate(directory: root) { [weak self] bytes, expected in
                    Task { @MainActor in
                        guard let self, self.activeID == item.id, self.activeGeneration == generation else { return }
                        self.update(item.id, save: false) {
                            guard $0.status == .downloading else { return }
                            $0.bytes = completedBytes + bytes
                            let fraction = expected > 0 ? min(1, Double(bytes) / Double(expected)) : 0
                            $0.progress = (Double(offset) + fraction) / Double(sources.count)
                        }
                    }
                }
                var request = URLRequest(url: source.url)
                request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
                request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                let temporary: URL
                let response: URLResponse
                do {
                    (temporary, response) = try await session.download(for: request, delegate: delegate)
                } catch {
                    if delegate.didRunOutOfSpace { throw OfflineDownloadError.storage }
                    throw error
                }
                defer { try? FileManager.default.removeItem(at: temporary) }
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse else { throw OfflineDownloadError.noStream }
                if http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 410 { throw OfflineDownloadError.expired }
                guard (200...299).contains(http.statusCode) else { throw OfflineDownloadError.response(http.statusCode) }
                guard !["text/html", "application/json"].contains(response.mimeType ?? "") else { throw OfflineDownloadError.noStream }
                if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
                try FileManager.default.moveItem(at: temporary, to: destination)
                let size = (try destination.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
                guard size > 0 else { throw OfflineDownloadError.noStream }
                totalBytes += Int64(size)
            }
            try Task.checkCancellation()
            let savedVideo = AVURLAsset(url: folder.appendingPathComponent("video.mp4"))
            let videoTracks = try await savedVideo.loadTracks(withMediaType: .video)
            guard !videoTracks.isEmpty else { throw OfflineDownloadError.unsupported }
            if sources.count > 1 {
                let savedAudio = AVURLAsset(url: folder.appendingPathComponent("audio.mp4"))
                let audioTracks = try await savedAudio.loadTracks(withMediaType: .audio)
                guard !audioTracks.isEmpty else { throw OfflineDownloadError.unsupported }
            }
            try Task.checkCancellation()
            update(item.id) {
                $0.status = .completed
                $0.progress = 1
                $0.bytes = totalBytes
                $0.videoFile = "video.mp4"
                $0.audioFile = sources.count > 1 ? "audio.mp4" : nil
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            update(item.id) {
                if Task.isCancelled && $0.status == .queued { return }
                $0.status = Task.isCancelled ? .paused : .failed
                $0.error = Task.isCancelled ? nil : error.localizedDescription
                $0.progress = 0
                $0.bytes = 0
            }
        }
    }

    static func sources(from result: PlayURL, quality: Int, audioQuality: PlaybackAudioQuality? = nil) throws -> [(name: String, url: URL)] {
        func remote(_ text: String) throws -> URL {
            guard var parts = URLComponents(string: text), ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
                  parts.host != nil, parts.user == nil, parts.password == nil else { throw OfflineDownloadError.noStream }
            parts.scheme = "https"
            guard let url = parts.url else { throw OfflineDownloadError.noStream }
            return url
        }
        if let dash = result.dash, !dash.video.isEmpty {
            let compatible = dash.video.filter { $0.codecid == 7 || $0.codecid == 12 || $0.codecs?.hasPrefix("avc") == true || $0.codecs?.hasPrefix("hev") == true }
            let candidates = compatible.filter { $0.id <= quality }
            guard let video = (candidates.isEmpty ? compatible : candidates).sorted(by: { $0.id > $1.id }).first else {
                throw OfflineDownloadError.unsupported
            }
            var sources = [(name: "video.mp4", url: try remote(video.baseURL))]
            if let audio = try dash.audioTracks(preferred: audioQuality).first?.candidates.first {
                sources.append((name: "audio.mp4", url: try remote(audio.absoluteString)))
            }
            return sources
        }
        guard let segments = result.durl, segments.count == 1, let value = segments.first?.url else {
            throw OfflineDownloadError.unsupported
        }
        let url = try remote(value)
        guard url.pathExtension.lowercased() == "mp4" else { throw OfflineDownloadError.unsupported }
        return [(name: "video.mp4", url: url)]
    }

    nonisolated static func checkSpace(at directory: URL, needed: Int64 = 0) throws {
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        let available = (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        guard available > 64 * 1024 * 1024, needed < available - 32 * 1024 * 1024 else { throw OfflineDownloadError.storage }
    }

    private func update(_ id: UUID, save: Bool = true, change: (inout OfflineDownload) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
        if save { persist() }
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try JSONEncoder().encode(items).write(to: root.appendingPathComponent("index.json"), options: .atomic)
            storageError = nil
            return true
        } catch {
            storageError = "缓存记录保存失败：\(error.localizedDescription)"
            return false
        }
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let directory: URL
    private let progress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var lowSpace = false
    private var lastReport: Int64 = -1

    var didRunOutOfSpace: Bool { lock.withLock { lowSpace } }

    init(directory: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.directory = directory
        self.progress = progress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let shouldReport = lock.withLock {
            guard lastReport < 0 || totalBytesWritten - lastReport > 512 * 1024 || totalBytesWritten == totalBytesExpectedToWrite else { return false }
            lastReport = totalBytesWritten
            return true
        }
        guard shouldReport else { return }
        do {
            try DownloadStore.checkSpace(at: directory, needed: max(0, totalBytesExpectedToWrite - totalBytesWritten))
            progress(totalBytesWritten, totalBytesExpectedToWrite)
        } catch {
            lock.withLock { lowSpace = true }
            downloadTask.cancel()
        }
    }
}
