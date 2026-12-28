import Compression
import Foundation
import Observation

@MainActor
@Observable
final class LiveDanmakuClient {
    enum ConnectionState: Equatable, Sendable {
        case disconnected
        case connecting
        case connected
        case reconnecting(Int)
    }

    private(set) var connectionState: ConnectionState = .disconnected
    private(set) var popularity: Int = 0
    private(set) var onlineCount: Int = 0
    private(set) var watchedText: String?

    @ObservationIgnored var onMessage: ((LiveChatMessage) -> Void)?
    @ObservationIgnored var onSuperChat: ((LiveSuperChat) -> Void)?
    @ObservationIgnored var onOnlineCount: ((Int) -> Void)?
    @ObservationIgnored var onWatchedChange: ((Int, String?) -> Void)?
    @ObservationIgnored var onRoomEnded: (() -> Void)?

    @ObservationIgnored private var connectionTask: Task<Void, Never>?
    @ObservationIgnored private var activeSocket: URLSessionWebSocketTask?
    @ObservationIgnored private var activeRoomId: Int64 = 0
    @ObservationIgnored private(set) var activeUID: Int64 = 0
    @ObservationIgnored private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 15
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private static let backoffSeconds: [Int] = [1, 2, 4, 8, 15, 30]

    deinit {
        connectionTask?.cancel()
        activeSocket?.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }

    func connect(roomId: Int64, uid: Int64) {
        guard roomId > 0 else { return }
        if activeRoomId == roomId, activeUID == uid, connectionTask != nil,
           connectionState == .connected || connectionState == .connecting {
            return
        }
        disconnect()
        activeRoomId = roomId
        activeUID = uid
        connectionState = .connecting
        connectionTask = Task { @MainActor [weak self] in
            await self?.runConnectionLoop(roomId: roomId, uid: uid)
        }
    }

    func disconnect() {
        connectionTask?.cancel()
        connectionTask = nil
        activeSocket?.cancel(with: .goingAway, reason: nil)
        activeSocket = nil
        activeRoomId = 0
        activeUID = 0
        connectionState = .disconnected
    }

    private func runConnectionLoop(roomId: Int64, uid: Int64) async {
        var attempt = 0
        var cachedAuth: LiveDanmakuAuth?

        while !Task.isCancelled {
            if attempt > 0 {
                let delay = Self.backoffSeconds[min(attempt - 1, Self.backoffSeconds.count - 1)]
                connectionState = .reconnecting(attempt)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { break }
            } else {
                connectionState = .connecting
            }

            let auth: LiveDanmakuAuth
            if let existing = cachedAuth, attempt % max(1, existing.hostList.count) != 0 {
                auth = existing
            } else {
                do {
                    let fetched = try await BiliAPI.liveDanmakuInfo(roomId: roomId)
                    cachedAuth = fetched
                    auth = fetched
                } catch {
                    attempt += 1
                    continue
                }
            }

            guard !Task.isCancelled, !auth.hostList.isEmpty else { break }
            let host = auth.hostList[attempt % auth.hostList.count]
            let didAuthenticate = await runSingleSession(
                roomId: roomId,
                uid: uid,
                token: auth.token,
                host: host
            )

            if Task.isCancelled { break }
            if didAuthenticate {
                attempt = 1
                cachedAuth = nil
            } else {
                attempt += 1
                if attempt % auth.hostList.count == 0 {
                    cachedAuth = nil
                }
            }
        }

        if !Task.isCancelled {
            connectionState = .disconnected
        }
    }

    private func runSingleSession(
        roomId: Int64,
        uid: Int64,
        token: String,
        host: LiveDanmakuHost
    ) async -> Bool {
        guard let url = URL(string: "wss://\(host.host):\(host.wssPort)/sub") else {
            return false
        }

        var request = URLRequest(url: url)
        request.setValue("https://live.bilibili.com", forHTTPHeaderField: "Origin")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 4 * 1024 * 1024
        activeSocket = socket
        socket.resume()

        var heartbeatTask: Task<Void, Never>?
        defer {
            heartbeatTask?.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            if activeSocket === socket {
                activeSocket = nil
            }
        }

        let buvid = Self.extractBuvid3()
        let authPacket = BiliLivePacketCodec.makeAuthPacket(
            roomId: roomId,
            uid: uid,
            token: token,
            buvid: buvid
        )

        do {
            try await socket.send(.data(authPacket))
        } catch {
            return false
        }

        heartbeatTask = Task { [weak socket] in
            let packet = BiliLivePacketCodec.makeHeartbeatPacket()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let socket else { break }
                do {
                    try await socket.send(.data(packet))
                } catch {
                    break
                }
            }
        }

        var authenticated = false

        while !Task.isCancelled {
            let received: URLSessionWebSocketTask.Message
            do {
                received = try await socket.receive()
            } catch {
                break
            }

            let rawData: Data
            switch received {
            case .data(let data):
                rawData = data
            case .string(let text):
                rawData = Data(text.utf8)
            @unknown default:
                continue
            }

            let events = await Task.detached(priority: .userInitiated) {
                BiliLivePacketCodec.decodePackets(from: rawData)
            }.value

            for event in events {
                guard !Task.isCancelled, activeSocket === socket else { return false }
                switch event {
                case .authReply(let code):
                    if code == 0 {
                        authenticated = true
                        connectionState = .connected
                        let immediateHeartbeat = BiliLivePacketCodec.makeHeartbeatPacket()
                        try? await socket.send(.data(immediateHeartbeat))
                    } else {
                        return false
                    }
                case .popularity(let value):
                    if value > 0 {
                        popularity = value
                    }
                case .message(let msg):
                    onMessage?(msg)
                case .superChat(let sc, let msg):
                    onSuperChat?(sc)
                    onMessage?(msg)
                case .onlineCount(let count):
                    if count > 0 {
                        onlineCount = count
                        onOnlineCount?(count)
                    }
                case .watchedChange(let count, let text):
                    if let text, !text.isEmpty {
                        watchedText = text
                    }
                    onWatchedChange?(count, text)
                case .roomEnded:
                    onRoomEnded?()
                }
            }
        }

        return authenticated
    }

    private static func extractBuvid3() -> String {
        let sources = [
            KeychainStore.load(.loginCookie),
            UserDefaults.standard.string(forKey: "bili.cookie"),
        ].compactMap { $0 }

        for cookie in sources {
            for pair in cookie.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespaces)
                if key == "buvid3" {
                    let value = parts[1].trimmingCharacters(in: .whitespaces)
                    if !value.isEmpty { return value }
                }
            }
        }
        return ""
    }
}

private enum LiveDanmakuEvent: Sendable {
    case authReply(code: Int)
    case popularity(Int)
    case message(LiveChatMessage)
    case superChat(LiveSuperChat, LiveChatMessage)
    case onlineCount(Int)
    case watchedChange(count: Int, text: String?)
    case roomEnded
}

enum BiliLivePacketCodec {
    private static let headerLength: UInt16 = 16
    private static let maxDecompressedBytes = 4 * 1024 * 1024

    static func makeAuthPacket(roomId: Int64, uid: Int64, token: String, buvid: String) -> Data {
        var payload: [String: Any] = [
            "uid": uid,
            "roomid": roomId,
            "protover": 3,
            "platform": "web",
            "type": 2,
            "key": token,
        ]
        if !buvid.isEmpty {
            payload["buvid"] = buvid
        }
        let body = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        return encode(op: 7, version: 1, sequence: 1, body: body)
    }

    static func makeHeartbeatPacket() -> Data {
        encode(op: 2, version: 1, sequence: 1, body: Data("[object Object]".utf8))
    }

    static func encode(op: UInt32, version: UInt16, sequence: UInt32, body: Data) -> Data {
        let totalLength = UInt32(Int(headerLength) + body.count)
        var data = Data(capacity: Int(totalLength))
        appendBigEndian(totalLength, to: &data)
        appendBigEndian(headerLength, to: &data)
        appendBigEndian(version, to: &data)
        appendBigEndian(op, to: &data)
        appendBigEndian(sequence, to: &data)
        data.append(body)
        return data
    }

    fileprivate static func decodePackets(from data: Data, depth: Int = 0) -> [LiveDanmakuEvent] {
        guard depth < 4, data.count >= 16 else { return [] }
        let start = data.startIndex
        var offset = 0
        var events: [LiveDanmakuEvent] = []

        while offset + 16 <= data.count {
            let packetLen = Int(readUInt32BigEndian(data, at: start + offset))
            let headerLen = Int(readUInt16BigEndian(data, at: start + offset + 4))
            let version = readUInt16BigEndian(data, at: start + offset + 6)
            let op = readUInt32BigEndian(data, at: start + offset + 8)

            guard headerLen >= 16, packetLen >= headerLen, offset + packetLen <= data.count else {
                break
            }

            let bodyStart = start + offset + headerLen
            let bodyEnd = start + offset + packetLen
            let body = Data(data[bodyStart..<bodyEnd])
            offset += packetLen

            switch op {
            case 3:
                if body.count >= 4 {
                    let pop = Int(readUInt32BigEndian(body, at: body.startIndex))
                    events.append(.popularity(pop))
                }
            case 8:
                let code: Int = {
                    if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                       let val = intValue(obj["code"]) {
                        return val
                    }
                    return 0
                }()
                events.append(.authReply(code: code))
            case 5:
                switch version {
                case 0:
                    if let event = parseCommand(body) {
                        events.append(event)
                    }
                case 2:
                    if let inflated = decompressZlib(body) {
                        events.append(contentsOf: decodePackets(from: inflated, depth: depth + 1))
                    }
                case 3:
                    if let inflated = decompress(body, algorithm: .brotli) {
                        events.append(contentsOf: decodePackets(from: inflated, depth: depth + 1))
                    }
                default:
                    break
                }
            default:
                break
            }
        }

        return events
    }

    // Apple's Compression.Algorithm.zlib decodes raw DEFLATE (RFC 1951), while Bilibili sends RFC 1950 zlib with a 2-byte header.
    private static func decompressZlib(_ data: Data) -> Data? {
        guard data.count > 2 else { return nil }
        let b0 = data[data.startIndex]
        let b1 = data[data.index(after: data.startIndex)]
        let isRFC1950 = (b0 & 0x0F) == 0x08 && ((UInt16(b0) << 8) | UInt16(b1)) % 31 == 0
        if isRFC1950, let inflated = decompress(Data(data.dropFirst(2)), algorithm: .zlib) {
            return inflated
        }
        return decompress(data, algorithm: .zlib)
    }

    private static func decompress(_ data: Data, algorithm: Algorithm) -> Data? {
        guard !data.isEmpty else { return nil }
        var output = Data()
        do {
            let filter = try OutputFilter(.decompress, using: algorithm, bufferCapacity: 65536) { chunk in
                guard let chunk else { return }
                guard output.count + chunk.count <= maxDecompressedBytes else {
                    throw FilterError.invalidData
                }
                output.append(chunk)
            }
            try filter.write(data)
            try filter.finalize()
            return output.isEmpty ? nil : output
        } catch {
            return nil
        }
    }

    private static func parseCommand(_ body: Data) -> LiveDanmakuEvent? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let cmd = json["cmd"] as? String
        else { return nil }

        if cmd == "DANMU_MSG" || cmd.hasPrefix("DANMU_MSG:") {
            return parseDanmuMessage(json).map(LiveDanmakuEvent.message)
        }
        if cmd == "SUPER_CHAT_MESSAGE" || cmd == "SUPER_CHAT_MESSAGE_JPN" {
            return parseSuperChat(json)
        }
        if cmd == "WATCHED_CHANGE" {
            guard let data = json["data"] as? [String: Any] else { return nil }
            let count = intValue(data["num"]) ?? 0
            let textSmall = (data["text_small"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return .watchedChange(count: count, text: textSmall)
        }
        if cmd == "ONLINE_RANK_COUNT" {
            guard let data = json["data"] as? [String: Any] else { return nil }
            let count = intValue(data["online_count"]) ?? intValue(data["count"]) ?? 0
            return count > 0 ? .onlineCount(count) : nil
        }
        if cmd == "PREPARING" {
            return .roomEnded
        }
        return nil
    }

    static func parseDanmuMessage(_ json: [String: Any]) -> LiveChatMessage? {
        guard let info = json["info"] as? [Any], info.count >= 3 else { return nil }
        let meta = info[0] as? [Any]
        let text = (info[1] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let userArr = info[2] as? [Any]

        let uid = int64Value(element(userArr, at: 0)) ?? 0
        let nickname = (element(userArr, at: 1) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "观众"
        let unameColor = (element(userArr, at: 7) as? String).flatMap { $0.isEmpty ? nil : $0 }

        let rawColor = uint32Value(element(meta, at: 3)) ?? 0xFFFFFF
        let colorHex: UInt32 = rawColor == 0 ? 0xFFFFFF : (rawColor & 0xFFFFFF)

        var emoticonURL: URL?
        if let dmType = intValue(element(meta, at: 12)), dmType == 1,
           let emoDict = element(meta, at: 13) as? [String: Any],
           let rawURL = emoDict["url"] as? String {
            emoticonURL = BiliURL.image(rawURL, thumbnailWidth: 160)
        }

        var messageID: String?
        if let extraContainer = element(meta, at: 15) as? [String: Any],
           let extraString = extraContainer["extra"] as? String,
           let extraData = extraString.data(using: .utf8),
           let extraJSON = try? JSONSerialization.jsonObject(with: extraData) as? [String: Any] {
            if let idStr = extraJSON["id_str"] as? String, !idStr.isEmpty {
                messageID = idStr
            }
            if emoticonURL == nil,
               let emots = extraJSON["emots"] as? [String: Any],
               let emot = emots[text] as? [String: Any],
               let rawURL = emot["url"] as? String {
                emoticonURL = BiliURL.image(rawURL, thumbnailWidth: 160)
            }
        }

        var medalName: String?
        var medalLevel = 0
        if let medalArr = element(info, at: 3) as? [Any], medalArr.count >= 2 {
            let level = intValue(medalArr[0]) ?? 0
            let name = (medalArr[1] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if level > 0, !name.isEmpty {
                medalLevel = level
                medalName = name
            }
        }

        guard !text.isEmpty || emoticonURL != nil else { return nil }

        let timing = element(info, at: 9) as? [String: Any]
        let timestamp: TimeInterval
        if let ms = int64Value(element(meta, at: 4)), ms >= 1_000_000_000_000 {
            timestamp = TimeInterval(ms) / 1000
        } else if let seconds = int64Value(timing?["ts"]), seconds > 0 {
            timestamp = TimeInterval(seconds)
        } else {
            timestamp = Date().timeIntervalSince1970
        }
        return LiveChatMessage(
            id: messageID,
            uid: uid,
            nickname: nickname,
            text: text,
            timeText: "",
            colorHex: colorHex,
            medalName: medalName,
            medalLevel: medalLevel,
            unameColor: unameColor,
            emoticonURL: emoticonURL,
            timestamp: timestamp
        )
    }

    private static func parseSuperChat(_ json: [String: Any]) -> LiveDanmakuEvent? {
        guard let data = json["data"] as? [String: Any] else { return nil }
        let id = stringValue(data["id"]) ?? UUID().uuidString
        let uid = int64Value(data["uid"]) ?? 0
        let price = intValue(data["price"]) ?? 0
        let text = (data["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let duration = max(30, intValue(data["time"]) ?? 60)
        let expiresAt: Date = {
            if let endTS = int64Value(data["end_time"]), endTS > 0 {
                return Date(timeIntervalSince1970: TimeInterval(endTS))
            }
            return Date().addingTimeInterval(TimeInterval(duration))
        }()

        let bgHex = (data["background_color"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "#EDF5FF"
        let bgBottomHex = (data["background_bottom_color"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "#2A60B2"

        let userInfo = data["user_info"] as? [String: Any]
        let nickname = (userInfo?["uname"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "观众"
        let faceURL = BiliURL.image(userInfo?["face"] as? String, thumbnailWidth: 96)
        let unameColor = (userInfo?["name_color"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        let medalInfo = data["medal_info"] as? [String: Any]
        let rawMedalName = (medalInfo?["medal_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let medalLevel = intValue(medalInfo?["medal_level"]) ?? 0
        let medalName = (medalLevel > 0 && rawMedalName?.isEmpty == false) ? rawMedalName : nil

        let sc = LiveSuperChat(
            id: id,
            uid: uid,
            nickname: nickname,
            faceURL: faceURL,
            text: text,
            price: price,
            backgroundColorHex: bgHex,
            backgroundBottomColorHex: bgBottomHex,
            expiresAt: expiresAt
        )
        let msg = LiveChatMessage(
            id: "sc-\(id)",
            uid: uid,
            nickname: nickname,
            text: text,
            timeText: "",
            colorHex: 0xFFE57F,
            isSuperChat: true,
            price: price,
            medalName: medalName,
            medalLevel: medalLevel,
            unameColor: unameColor,
            backgroundColorHex: bgBottomHex
        )
        return .superChat(sc, msg)
    }

    private static func element(_ array: [Any]?, at index: Int) -> Any? {
        guard let array, index >= 0, index < array.count else { return nil }
        return array[index]
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let v = raw as? Int { return v }
        if let v = raw as? Int64 { return Int(v) }
        if let v = raw as? Double { return Int(v) }
        if let v = raw as? String { return Int(v) }
        return nil
    }

    private static func int64Value(_ raw: Any?) -> Int64? {
        if let v = raw as? Int64 { return v }
        if let v = raw as? Int { return Int64(v) }
        if let v = raw as? Double { return Int64(exactly: v.rounded(.towardZero)) }
        if let v = raw as? String { return Int64(v) }
        return nil
    }

    private static func uint32Value(_ raw: Any?) -> UInt32? {
        if let v = raw as? UInt32 { return v }
        if let v = raw as? Int, v >= 0 { return UInt32(truncatingIfNeeded: v) }
        if let v = raw as? Int64, v >= 0 { return UInt32(truncatingIfNeeded: v) }
        if let v = raw as? String, let parsed = UInt32(v) { return parsed }
        return nil
    }

    private static func stringValue(_ raw: Any?) -> String? {
        if let v = raw as? String, !v.isEmpty { return v }
        if let v = raw as? Int64 { return String(v) }
        if let v = raw as? Int { return String(v) }
        return nil
    }

    private static func appendBigEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }

    private static func readUInt16BigEndian(_ data: Data, at index: Data.Index) -> UInt16 {
        let b0 = UInt16(data[index])
        let b1 = UInt16(data[data.index(after: index)])
        return (b0 << 8) | b1
    }

    private static func readUInt32BigEndian(_ data: Data, at index: Data.Index) -> UInt32 {
        let i1 = data.index(after: index)
        let i2 = data.index(after: i1)
        let i3 = data.index(after: i2)
        return (UInt32(data[index]) << 24)
            | (UInt32(data[i1]) << 16)
            | (UInt32(data[i2]) << 8)
            | UInt32(data[i3])
    }
}
