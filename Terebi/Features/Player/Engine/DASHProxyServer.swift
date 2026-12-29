import Foundation
import Network

final class DASHProxyServer: @unchecked Sendable {
    struct StreamDescriptor: Sendable {
        let videoCandidates: [URL]
        let audioCandidates: [URL]
        let videoBandwidth: Int
        let videoCodecs: String?
        let width: Int?
        let height: Int?
        let videoIndex: ISOBMFFIndex?
        let audioIndex: ISOBMFFIndex?
        var audioCodec = "mp4a.40.2"
        var audioBandwidth = 0
        var frameRate: Double? = nil
        var initialVideoIndex = 0
        var initialAudioIndex = 0
    }

    private final class DASHSession {
        let descriptor: StreamDescriptor
        var activeVideoIndex: Int
        var activeAudioIndex: Int

        init(descriptor: StreamDescriptor) {
            self.descriptor = descriptor
            self.activeVideoIndex = descriptor.videoCandidates.indices.contains(descriptor.initialVideoIndex)
                ? descriptor.initialVideoIndex : 0
            self.activeAudioIndex = descriptor.audioCandidates.indices.contains(descriptor.initialAudioIndex)
                ? descriptor.initialAudioIndex : 0
        }
    }

    private final class LiveHLSSession {
        let candidates: [URL]
        let referer: String
        let origin: String
        var activeCandidateIndex = 0
        var nextKeyID: UInt64 = 1
        var urlToProxyPath: [String: String] = [:]
        var keyToURL: [String: URL] = [:]
        var keyOrder: [String] = []
        var playlistKeys: Set<String> = []

        init(candidates: [URL], referer: String) {
            self.candidates = candidates
            self.referer = referer
            if let url = URL(string: referer), let scheme = url.scheme, let host = url.host {
                self.origin = "\(scheme)://\(host)"
            } else {
                self.origin = "https://live.bilibili.com"
            }
        }
    }

    private enum SessionEntry {
        case dash(DASHSession)
        case liveHLS(LiveHLSSession)
    }

    private let queue = DispatchQueue(
        label: "\(Bundle.main.bundleIdentifier ?? "com.example.terebi").dashproxy",
        qos: .userInitiated
    )
    private let lock = NSLock()
    private var listener: NWListener?
    private var startTask: Task<UInt16, Error>?
    private var lifecycleID = UUID()
    private var port: UInt16 = 0
    private var sessions: [String: SessionEntry] = [:]

    private let urlSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    func start() async throws -> UInt16 {
        let started = try await startState()
        return started.port
    }

    private func startState() async throws -> (port: UInt16, generation: UUID) {
        try Task.checkCancellation()
        let state: Either<(UInt16, UUID), (Task<UInt16, Error>, UUID)> = lock.withLock {
            if listener != nil, port > 0 {
                return .left((port, lifecycleID))
            }
            if let existingTask = startTask {
                return .right((existingTask, lifecycleID))
            }
            let generation = UUID()
            lifecycleID = generation
            let task = Task { [weak self] () throws -> UInt16 in
                guard let self else { throw CancellationError() }
                defer {
                    self.lock.withLock {
                        if self.lifecycleID == generation { self.startTask = nil }
                    }
                }
                return try await self.startListener(generation: generation)
            }
            startTask = task
            return .right((task, generation))
        }
        let started: (port: UInt16, generation: UUID)
        switch state {
        case .left(let value):
            started = value
        case .right(let (task, generation)):
            started = (try await task.value, generation)
        }
        try Task.checkCancellation()
        guard lock.withLock({
            lifecycleID == started.generation && listener != nil && port == started.port
        }) else { throw CancellationError() }
        return started
    }

    private enum Either<Left, Right> {
        case left(Left)
        case right(Right)
    }

    private func startListener(generation: UUID) async throws -> UInt16 {
        try Task.checkCancellation()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let newListener = try NWListener(using: params, on: .any)

        return try await withCheckedThrowingContinuation { continuation in
            let box = StartResumeBox(continuation: continuation)
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                switch state {
                case .ready:
                    guard let newListener, let assigned = newListener.port?.rawValue,
                          self?.setListener(newListener, port: assigned, generation: generation) == true else {
                        box.resume(with: .failure(CancellationError()))
                        return
                    }
                    box.resume(with: .success(assigned))
                case .failed(let error):
                    box.resume(with: .failure(error))
                case .cancelled:
                    box.resume(with: .failure(CancellationError()))
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            guard setListener(newListener, port: 0, generation: generation) else {
                box.resume(with: .failure(CancellationError()))
                return
            }
            newListener.start(queue: queue)
        }
    }

    func stop() {
        lock.lock()
        let activeListener = listener
        let pendingStart = startTask
        lifecycleID = UUID()
        listener = nil
        startTask = nil
        port = 0
        sessions.removeAll()
        lock.unlock()
        pendingStart?.cancel()
        activeListener?.cancel()
    }

    func register(descriptor: StreamDescriptor) async throws -> URL {
        guard !descriptor.videoCandidates.isEmpty else { throw URLError(.badURL) }
        if !descriptor.audioCandidates.isEmpty,
           descriptor.videoIndex == nil || descriptor.audioIndex == nil {
            throw URLError(.cannotDecodeContentData)
        }
        let started = try await startState()
        try Task.checkCancellation()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        guard insertSession(.dash(DASHSession(descriptor: descriptor)), for: token, generation: started.generation) else {
            throw CancellationError()
        }

        let file = descriptor.videoIndex != nil ? "master.m3u8" : "direct.mp4"
        return URL(string: "http://127.0.0.1:\(started.port)/\(token)/\(file)")!
    }

    func registerLiveHLS(
        candidates: [URL],
        referer: String = "https://live.bilibili.com/"
    ) async throws -> URL {
        guard !candidates.isEmpty else { throw URLError(.badURL) }
        let started = try await startState()
        try Task.checkCancellation()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        guard insertSession(.liveHLS(LiveHLSSession(candidates: candidates, referer: referer)), for: token, generation: started.generation) else {
            throw CancellationError()
        }
        return URL(string: "http://127.0.0.1:\(started.port)/\(token)/live.m3u8")!
    }

    private func setListener(_ newListener: NWListener, port assigned: UInt16, generation: UUID) -> Bool {
        lock.lock()
        guard lifecycleID == generation, assigned == 0 || listener === newListener else {
            lock.unlock()
            newListener.cancel()
            return false
        }
        let previous = listener
        listener = newListener
        port = assigned
        lock.unlock()
        if previous !== newListener { previous?.cancel() }
        return true
    }

    private func insertSession(_ entry: SessionEntry, for token: String, generation: UUID) -> Bool {
        lock.withLock {
            guard lifecycleID == generation, listener != nil, port > 0 else { return false }
            sessions[token] = entry
            return true
        }
    }

    private func activeIndex(for entry: DASHSession, isVideo: Bool) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return isVideo ? entry.activeVideoIndex : entry.activeAudioIndex
    }

    private func setActiveIndex(_ index: Int, for entry: DASHSession, isVideo: Bool) {
        lock.lock()
        if isVideo {
            entry.activeVideoIndex = index
        } else {
            entry.activeAudioIndex = index
        }
        lock.unlock()
    }

    private func activeLiveCandidateIndex(for session: LiveHLSSession) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return session.activeCandidateIndex
    }

    private func setActiveLiveCandidateIndex(_ index: Int, for session: LiveHLSSession) {
        lock.lock()
        session.activeCandidateIndex = index
        lock.unlock()
    }

    private func registerLiveProxyURL(
        _ remoteURL: URL,
        isPlaylist: Bool,
        isPinned: Bool = false,
        defaultExtension: String = "ts",
        in session: LiveHLSSession
    ) -> String {
        let absolute = remoteURL.absoluteString
        let ext = Self.proxyExtension(for: remoteURL, isPlaylist: isPlaylist, defaultExtension: defaultExtension)
        lock.lock()
        defer { lock.unlock() }
        if let existing = session.urlToProxyPath[absolute] {
            if let key = Self.extractLiveProxyKey(from: existing) {
                if isPlaylist || isPinned {
                    session.playlistKeys.insert(key)
                    session.keyOrder.removeAll { $0 == key }
                } else if !session.playlistKeys.contains(key), let idx = session.keyOrder.firstIndex(of: key) {
                    session.keyOrder.remove(at: idx)
                    session.keyOrder.append(key)
                }
            }
            return existing
        }
        let key = "k\(session.nextKeyID)"
        session.nextKeyID += 1
        let path = "s_\(key).\(ext)"
        session.urlToProxyPath[absolute] = path
        session.keyToURL[key] = remoteURL
        if isPlaylist || isPinned {
            session.playlistKeys.insert(key)
        } else {
            session.keyOrder.append(key)
            if session.keyOrder.count > 512 {
                let evictedCount = session.keyOrder.count - 512
                let evicted = session.keyOrder.prefix(evictedCount)
                session.keyOrder.removeFirst(evictedCount)
                for oldKey in evicted where !session.playlistKeys.contains(oldKey) {
                    if let removedURL = session.keyToURL.removeValue(forKey: oldKey) {
                        session.urlToProxyPath.removeValue(forKey: removedURL.absoluteString)
                    }
                }
            }
        }
        return path
    }

    private func resolveLiveProxyURL(key: String, in session: LiveHLSSession) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return session.keyToURL[key]
    }

    private static func extractLiveProxyKey(from filename: String) -> String? {
        guard filename.hasPrefix("s_") else { return nil }
        let rest = filename.dropFirst(2)
        guard let dot = rest.firstIndex(of: ".") else { return String(rest) }
        return String(rest[..<dot])
    }

    private static func proxyExtension(for url: URL, isPlaylist: Bool, defaultExtension: String) -> String {
        if isPlaylist { return "m3u8" }
        let rawExt = url.pathExtension.lowercased()
        switch rawExt {
        case "m3u8", "m4s", "ts", "mp4", "m4a", "aac", "key":
            return rawExt
        default:
            return defaultExtension
        }
    }

    private static func fallbackContentType(for filename: String) -> String {
        let lower = filename.lowercased()
        if lower.hasSuffix(".m3u8") { return "application/vnd.apple.mpegurl" }
        if lower.hasSuffix(".m4s") { return "video/iso.segment" }
        if lower.hasSuffix(".mp4") { return "video/mp4" }
        if lower.hasSuffix(".m4a") { return "audio/mp4" }
        if lower.hasSuffix(".aac") { return "audio/aac" }
        if lower.hasSuffix(".ts") { return "video/mp2t" }
        return "application/octet-stream"
    }

    func retainSession(for url: URL) {
        let token = url.deletingLastPathComponent().lastPathComponent
        lock.lock()
        sessions = sessions.filter { $0.key == token }
        lock.unlock()
    }

    func unregisterSession(for url: URL) {
        let token = url.deletingLastPathComponent().lastPathComponent
        lock.lock()
        sessions.removeValue(forKey: token)
        lock.unlock()
    }

    func unregisterAll() {
        lock.lock()
        sessions.removeAll()
        lock.unlock()
    }

    func fetchSegmentIndex(for candidates: [URL]) async -> (index: ISOBMFFIndex, candidateIndex: Int)? {
        for (idx, url) in candidates.enumerated() {
            guard !Task.isCancelled else { return nil }
            var request = URLRequest(url: url)
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            request.timeoutInterval = 6
            for limit in [131072, 1048576] {
                request.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range")
                do {
                    let (bytes, response) = try await urlSession.bytes(for: request)
                    defer { bytes.task.cancel() }
                    guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode) else { break }
                    var data = Data()
                    for try await byte in bytes {
                        data.append(byte)
                        if data.count == limit { break }
                    }
                    if let parsed = ISOBMFFIndex.parse(from: data) { return (parsed, idx) }
                    if data.count < limit { break }
                } catch { break }
            }
        }
        return nil
    }

    private func currentPort() -> UInt16? {
        lock.lock()
        defer { lock.unlock() }
        return listener != nil ? port : nil
    }

    private func session(for token: String) -> SessionEntry? {
        lock.lock()
        defer { lock.unlock() }
        return sessions[token]
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        readHTTPRequest(on: connection, buffer: Data())
    }

    private func readHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }

            if let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = accumulated[..<headerEnd.lowerBound]
                if let headerText = String(data: headerData, encoding: .utf8) {
                    Task {
                        await self.routeRequest(headerText, on: connection)
                    }
                    return
                }
            }

            if isComplete || accumulated.count > 65536 {
                connection.cancel()
            } else {
                self.readHTTPRequest(on: connection, buffer: accumulated)
            }
        }
    }

    private func routeRequest(_ rawHeader: String, on connection: NWConnection) async {
        let lines = rawHeader.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendStatus(400, on: connection)
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendStatus(400, on: connection)
            return
        }

        let method = String(parts[0]).uppercased()
        let path = String(parts[1]).split(separator: "?").first.map(String.init) ?? ""
        let components = path.split(separator: "/").map(String.init)
        guard components.count == 2, let entry = session(for: components[0]) else {
            sendStatus(404, on: connection)
            return
        }

        var rangeHeader: String?
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("range:") {
                rangeHeader = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                break
            }
        }

        switch entry {
        case .dash(let dashEntry):
            await routeDASHRequest(
                file: components[1],
                entry: dashEntry,
                rangeHeader: rangeHeader,
                headOnly: method == "HEAD",
                on: connection
            )
        case .liveHLS(let liveSession):
            await routeLiveHLSRequest(
                file: components[1],
                session: liveSession,
                rangeHeader: rangeHeader,
                headOnly: method == "HEAD",
                on: connection
            )
        }
    }

    private func routeDASHRequest(
        file: String,
        entry: DASHSession,
        rangeHeader: String?,
        headOnly: Bool,
        on connection: NWConnection
    ) async {
        let descriptor = entry.descriptor
        switch file {
        case "master.m3u8":
            let body = buildMasterPlaylist(descriptor)
            sendText(body, contentType: "application/vnd.apple.mpegurl", headOnly: headOnly, on: connection)

        case "video.m3u8":
            guard let index = descriptor.videoIndex else {
                sendStatus(404, on: connection)
                return
            }
            let body = buildMediaPlaylist(index: index, uri: "video.m4s")
            sendText(body, contentType: "application/vnd.apple.mpegurl", headOnly: headOnly, on: connection)

        case "audio.m3u8":
            guard let index = descriptor.audioIndex else {
                sendStatus(404, on: connection)
                return
            }
            let body = buildMediaPlaylist(index: index, uri: "audio.m4s")
            sendText(body, contentType: "application/vnd.apple.mpegurl", headOnly: headOnly, on: connection)

        case "video.m4s", "direct.mp4":
            await proxyMedia(
                candidates: descriptor.videoCandidates,
                entry: entry,
                isVideo: true,
                contentType: "video/mp4",
                range: rangeHeader,
                headOnly: headOnly,
                on: connection
            )

        case "audio.m4s", "direct.m4a":
            guard !descriptor.audioCandidates.isEmpty else {
                sendStatus(404, on: connection)
                return
            }
            await proxyMedia(
                candidates: descriptor.audioCandidates,
                entry: entry,
                isVideo: false,
                contentType: "audio/mp4",
                range: rangeHeader,
                headOnly: headOnly,
                on: connection
            )

        default:
            sendStatus(404, on: connection)
        }
    }

    private func routeLiveHLSRequest(
        file: String,
        session: LiveHLSSession,
        rangeHeader: String?,
        headOnly: Bool,
        on connection: NWConnection
    ) async {
        if file == "live.m3u8" {
            let startIndex = activeLiveCandidateIndex(for: session)
            let count = session.candidates.count
            for offset in 0..<count {
                let idx = (startIndex + offset) % count
                let candidate = session.candidates[idx]
                if let rewritten = await fetchAndRewritePlaylist(from: candidate, session: session) {
                    if idx != startIndex {
                        setActiveLiveCandidateIndex(idx, for: session)
                    }
                    sendText(
                        rewritten,
                        contentType: "application/vnd.apple.mpegurl",
                        cacheControl: "no-cache, no-store",
                        headOnly: headOnly,
                        on: connection
                    )
                    return
                }
            }
            sendStatus(502, on: connection)
            return
        }

        guard let key = Self.extractLiveProxyKey(from: file),
              let remoteURL = resolveLiveProxyURL(key: key, in: session)
        else {
            sendStatus(404, on: connection)
            return
        }

        if file.lowercased().hasSuffix(".m3u8") || remoteURL.pathExtension.lowercased() == "m3u8" {
            if let rewritten = await fetchAndRewritePlaylist(from: remoteURL, session: session) {
                sendText(
                    rewritten,
                    contentType: "application/vnd.apple.mpegurl",
                    cacheControl: "no-cache, no-store",
                    headOnly: headOnly,
                    on: connection
                )
            } else {
                sendStatus(502, on: connection)
            }
            return
        }

        var request = URLRequest(url: remoteURL)
        request.httpMethod = headOnly ? "HEAD" : "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(session.referer, forHTTPHeaderField: "Referer")
        request.setValue(session.origin, forHTTPHeaderField: "Origin")
        if let rangeHeader {
            request.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }

        let transfer = MediaTransfer(
            connection: connection,
            type: Self.fallbackContentType(for: file),
            range: rangeHeader,
            preferUpstreamContentType: true
        )
        let ok = await transfer.run(request, session: urlSession)
        if !ok {
            sendStatus(502, on: connection)
        }
    }

    private func fetchAndRewritePlaylist(from url: URL, session: LiveHLSSession) async -> String? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(session.referer, forHTTPHeaderField: "Referer")
        request.setValue(session.origin, forHTTPHeaderField: "Origin")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 10

        guard let (data, response) = try? await urlSession.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let rawText = String(data: data, encoding: .utf8),
              rawText.contains("#EXTM3U")
        else {
            return nil
        }

        let resolvedBase = http.url ?? url
        return rewriteHLSPlaylist(rawText, baseURL: resolvedBase, session: session)
    }

    private func rewriteHLSPlaylist(_ text: String, baseURL: URL, session: LiveHLSSession) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var output: [String] = []
        output.reserveCapacity(lines.count)
        var nextLineIsVariantPlaylist = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                output.append("")
                continue
            }
            if trimmed.hasPrefix("#") {
                if trimmed.hasPrefix("#EXT-X-STREAM-INF") {
                    nextLineIsVariantPlaylist = true
                    output.append(trimmed)
                } else if trimmed.hasPrefix("#EXT-X-MAP:")
                    || trimmed.hasPrefix("#EXT-X-KEY:")
                    || trimmed.hasPrefix("#EXT-X-MEDIA:")
                    || trimmed.hasPrefix("#EXT-X-PART:")
                    || trimmed.hasPrefix("#EXT-X-PRELOAD-HINT:")
                    || trimmed.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:")
                {
                    let isSubPlaylist = trimmed.hasPrefix("#EXT-X-MEDIA:") || trimmed.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:")
                    output.append(rewriteURIAttribute(in: trimmed, baseURL: baseURL, isPlaylist: isSubPlaylist, session: session))
                } else {
                    output.append(trimmed)
                }
                continue
            }

            if let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL {
                let isPlaylist = nextLineIsVariantPlaylist || resolved.pathExtension.lowercased() == "m3u8"
                output.append(registerLiveProxyURL(resolved, isPlaylist: isPlaylist, in: session))
            } else {
                output.append(trimmed)
            }
            nextLineIsVariantPlaylist = false
        }

        return output.joined(separator: "\n")
    }

    private func rewriteURIAttribute(
        in line: String,
        baseURL: URL,
        isPlaylist: Bool,
        session: LiveHLSSession
    ) -> String {
        guard let uriKeyRange = line.range(of: "URI=\"") else { return line }
        let valueStart = uriKeyRange.upperBound
        guard let closingQuote = line[valueStart...].firstIndex(of: "\"") else { return line }
        let rawURI = String(line[valueStart..<closingQuote])
        guard !rawURI.isEmpty, let resolved = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL else {
            return line
        }
        let targetIsPlaylist = isPlaylist || resolved.pathExtension.lowercased() == "m3u8"
        let isPinned = line.hasPrefix("#EXT-X-MAP:") || line.hasPrefix("#EXT-X-KEY:")
        let defaultExt = line.hasPrefix("#EXT-X-MAP:") ? "mp4" : (line.hasPrefix("#EXT-X-KEY:") ? "key" : "ts")
        let rewritten = registerLiveProxyURL(
            resolved,
            isPlaylist: targetIsPlaylist,
            isPinned: isPinned,
            defaultExtension: defaultExt,
            in: session
        )
        return String(line[..<valueStart]) + rewritten + String(line[closingQuote...])
    }

    func buildMasterPlaylist(_ d: StreamDescriptor) -> String {
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-INDEPENDENT-SEGMENTS",
        ]

        let hasAudio = !d.audioCandidates.isEmpty && d.audioIndex != nil
        if hasAudio {
            let channels = d.audioCodec == "ec-3" ? d.audioIndex?.jocComplexity.map { ",CHANNELS=\"\($0)/JOC\"" } ?? "" : ""
            lines.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Default\",DEFAULT=YES,AUTOSELECT=YES,URI=\"audio.m3u8\"\(channels)")
        }

        let bandwidth = max(d.videoBandwidth, 500_000)
        let audioRate = hasAudio ? min(max(d.audioBandwidth, 0), Int.max - bandwidth) : 0
        let average = min(bandwidth + audioRate, Int.max / 2)
        let peak = max(Double(average), (d.videoIndex?.peakBitRate ?? 0) + (d.audioIndex?.peakBitRate ?? 0))
        var streamAttrs = ["BANDWIDTH=\(Int(min(peak.rounded(.up), Double(Int.max / 2))))", "AVERAGE-BANDWIDTH=\(average)"]
        if let rate = d.frameRate, rate.isFinite, (0.001...1000).contains(rate) {
            let formatted = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), rate)
            streamAttrs.append("FRAME-RATE=\(formatted)")
        }
        let supplied = d.videoCodecs.flatMap { value -> String? in
            guard !value.isEmpty, value.utf8.count <= 128,
                  value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 46 || $0 == 45 }) else {
                return nil
            }
            return value
        }
        let parts = supplied?.lowercased().split(separator: ".", omittingEmptySubsequences: false) ?? []
        let profile5 = (parts.count == 2 || parts.count == 3) &&
            (parts[0] == "dvh1" || parts[0] == "dvhe") && parts[1] == "05" &&
            (parts.count == 2 || (parts[2].count == 2 && (UInt8(parts[2]) ?? 0) > 0))
        let index = d.videoIndex
        let useProfile5 = profile5 && index?.dolbyProfile == nil
        var codecs = useProfile5 ? supplied : index?.videoCodec ?? supplied
        var videoRange = index?.videoRange ?? (useProfile5 ? "PQ" : nil)
        var supplemental = index?.supplementalCodec
        if let codec = supplied?.lowercased(), videoRange != "SDR",
           index?.dolbyProfile == nil || index?.dolbyProfile == 8,
           ["dvh1.08.03", "dvh1.08.06", "dvh1.08.07"].contains(codec) {
            // 部分 B 站 Profile 8 初始化段缺少基础层或兼容标记，仅为已知档位补全。
            let range = videoRange ?? (codec == "dvh1.08.06" ? "PQ" : "HLG")
            videoRange = range
            if index?.videoCodec == nil {
                codecs = range == "PQ" ? "hvc1.2.4.L150" : "hvc1.2.4.L153.b0"
            }
            if supplemental == nil {
                supplemental = codec + (range == "PQ" ? "/db1p" : "/db4h")
            }
        }
        if let codecs {
            let audioCodec = hasAudio ? ",\(d.audioCodec)" : ""
            streamAttrs.append("CODECS=\"\(codecs)\(audioCodec)\"")
        }
        if let range = videoRange {
            streamAttrs.append("VIDEO-RANGE=\(range)")
        }
        if let supplemental, let base = codecs?.lowercased(),
           (supplemental.hasPrefix("dvh1.") && base.hasPrefix("hvc1.")) ||
           (supplemental.hasPrefix("dvhe.") && base.hasPrefix("hev1.")) ||
           (supplemental.hasPrefix("dav1.") && base.hasPrefix("av01.")) {
            streamAttrs.append("SUPPLEMENTAL-CODECS=\"\(supplemental)\"")
        }
        if let w = d.width, let h = d.height, w > 0, h > 0 {
            streamAttrs.append("RESOLUTION=\(w)x\(h)")
        }
        if hasAudio {
            streamAttrs.append("AUDIO=\"audio\"")
        }

        lines.append("#EXT-X-STREAM-INF:\(streamAttrs.joined(separator: ","))")
        lines.append("video.m3u8")
        return lines.joined(separator: "\n") + "\n"
    }

    private func buildMediaPlaylist(index: ISOBMFFIndex, uri: String) -> String {
        let maxDuration = max(1, Int(ceil(index.segments.map(\.duration).max() ?? 5)))
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(maxDuration)",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MAP:URI=\"\(uri)\",BYTERANGE=\"\(index.initLength)@\(index.initOffset)\"",
        ]

        for segment in index.segments {
            lines.append(String(format: "#EXTINF:%.6f,", locale: Locale(identifier: "en_US_POSIX"), segment.duration))
            lines.append("#EXT-X-BYTERANGE:\(segment.length)@\(segment.offset)")
            lines.append(uri)
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    private func proxyMedia(
        candidates: [URL],
        entry: DASHSession,
        isVideo: Bool,
        contentType: String,
        range: String?,
        headOnly: Bool,
        on connection: NWConnection
    ) async {
        guard !candidates.isEmpty else {
            sendStatus(404, on: connection)
            return
        }

        let startIndex = activeIndex(for: entry, isVideo: isVideo)

        for offset in 0..<candidates.count {
            let idx = (startIndex + offset) % candidates.count
            let remoteURL = candidates[idx]

            var request = URLRequest(url: remoteURL)
            request.httpMethod = headOnly ? "HEAD" : "GET"
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            if let range {
                request.setValue(range, forHTTPHeaderField: "Range")
            }

            let transfer = MediaTransfer(connection: connection, type: contentType, range: range)
            if await transfer.run(request, session: urlSession) {
                if idx != startIndex { setActiveIndex(idx, for: entry, isVideo: isVideo) }
                return
            }
        }

        sendStatus(502, on: connection)
    }

    private func sendText(
        _ text: String,
        contentType: String,
        cacheControl: String = "no-cache",
        headOnly: Bool,
        on connection: NWConnection
    ) {
        let body = Data(text.utf8)
        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Cache-Control: \(cacheControl)",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")

        var payload = Data(header.utf8)
        if !headOnly {
            payload.append(body)
        }
        sendRaw(payload, on: connection)
    }

    private func sendStatus(_ code: Int, on connection: NWConnection) {
        let header = [
            "HTTP/1.1 \(code) \(HTTPURLResponse.localizedString(forStatusCode: code))",
            "Content-Length: 0",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")
        sendRaw(Data(header.utf8), on: connection)
    }

    private func sendRaw(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

private final class StartResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16, Error>?

    init(continuation: CheckedContinuation<UInt16, Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<UInt16, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }
}

private final class MediaTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let connection: NWConnection
    private let type: String
    private let range: String?
    private let preferUpstreamContentType: Bool
    private let lock = NSLock()
    private var completion: CheckedContinuation<Bool, Never>?
    private var started = false
    private var dataTask: URLSessionDataTask?

    init(
        connection: NWConnection,
        type: String,
        range: String?,
        preferUpstreamContentType: Bool = false
    ) {
        self.connection = connection
        self.type = type
        self.range = range
        self.preferUpstreamContentType = preferUpstreamContentType
    }

    func run(_ request: URLRequest, session: URLSession) async -> Bool {
        await withCheckedContinuation { continuation in
            let task = session.dataTask(with: request)
            lock.lock()
            completion = continuation
            dataTask = task
            lock.unlock()
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .cancelled, .failed:
                    self?.cancelTask()
                default:
                    break
                }
            }
            task.delegate = self
            task.resume()
        }
    }

    private func cancelTask() {
        lock.lock()
        let task = dataTask
        dataTask = nil
        lock.unlock()
        task?.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode),
              range == nil || (http.statusCode == 206 && http.value(forHTTPHeaderField: "Content-Range") != nil)
        else {
            completionHandler(.cancel)
            return
        }
        let resolvedType: String = {
            if preferUpstreamContentType,
               let upstream = http.value(forHTTPHeaderField: "Content-Type")?.trimmingCharacters(in: .whitespacesAndNewlines),
               !upstream.isEmpty {
                return upstream
            }
            return type
        }()
        var headers = ["HTTP/1.1 \(http.statusCode) \(http.statusCode == 206 ? "Partial Content" : "OK")",
                       "Content-Type: \(resolvedType)", "Accept-Ranges: bytes", "Connection: close"]
        for key in ["Content-Range", "Content-Length"] {
            if let value = http.value(forHTTPHeaderField: key) { headers.append("\(key): \(value)") }
        }
        let data = Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if error == nil, let self {
                self.lock.lock()
                self.started = true
                self.lock.unlock()
            }
            completionHandler(error == nil ? .allow : .cancel)
        })
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        dataTask.suspend()
        connection.send(content: data, completion: .contentProcessed { error in
            if error == nil { dataTask.resume() } else { dataTask.cancel() }
        })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let didStart = started
        let cont = completion
        completion = nil
        dataTask = nil
        lock.unlock()
        connection.stateUpdateHandler = nil
        if didStart {
            if error == nil {
                connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { [connection] _ in connection.cancel() })
            } else {
                connection.cancel()
            }
        }
        cont?.resume(returning: didStart)
    }
}
