import Foundation
import XCTest
@testable import Terebi

final class SocialFeatureTests: XCTestCase {
    func testPrivateConversationUsesOfficialProfileAndMicrosecondCursor() throws {
        let raw = #"{"talker_id":123,"session_type":1,"session_ts":1712305278098351,"account_info":{"name":" 服务通知 ","pic_url":"//i0.hdslb.com/bfs/face/a.jpg"}}"#
        let json = try JSONDecoder().decode(SpaceJSON.self, from: Data(raw.utf8))
        let item = try XCTUnwrap(PrivateConversation.parse(json))
        XCTAssertEqual(item.name, "服务通知")
        XCTAssertEqual(item.faceURL?.absoluteString, "https://i0.hdslb.com/bfs/face/a.jpg")
        XCTAssertEqual(item.timestamp, 1_712_305_278_098_351)
        XCTAssertEqual(try XCTUnwrap(item.date).timeIntervalSince1970, 1_712_305_278.098351, accuracy: 0.000001)
    }

    func testPrivateConversationFallsBackUntilUserCardArrives() throws {
        let raw = #"{"talker_id":456,"session_type":1,"account_info":{"name":" ","pic_url":"https://example.com/face.jpg"}}"#
        let json = try JSONDecoder().decode(SpaceJSON.self, from: Data(raw.utf8))
        let item = try XCTUnwrap(PrivateConversation.parse(json))
        XCTAssertEqual(item.name, "UID 456")
        XCTAssertNil(item.faceURL)
        XCTAssertNil(item.date)
        let profile = PrivateProfile(.object(["name": .string("用户"), "face": .string("http://i0.hdslb.com/a.jpg")]))
        XCTAssertEqual(profile.name, "用户")
        XCTAssertEqual(profile.faceURL?.scheme, "https")
    }

    func testPrivateTextValidatesEncodedByteLimit() throws {
        XCTAssertEqual(try BiliAPI.privateTextPayload(String(repeating: "a", count: 1986)).count, 2000)
        XCTAssertThrowsError(try BiliAPI.privateTextPayload(String(repeating: "a", count: 1987)))
        XCTAssertThrowsError(try BiliAPI.privateTextPayload(String(repeating: "中", count: 700)))
        XCTAssertThrowsError(try BiliAPI.privateTextPayload(String(repeating: "\"", count: 1000)))
        XCTAssertThrowsError(try BiliAPI.privateTextPayload(" \n "))
    }

    func testPrivateTextPreservesUnicodeAndNewlines() throws {
        let text = "你好 👨‍👩‍👧\n第二行"
        let body = try BiliAPI.privateTextPayload(text)
        let object = try JSONSerialization.jsonObject(with: body) as? [String: String]
        XCTAssertEqual(object?["content"], text)
    }

    func testWithdrawnMessageNeverDisplaysOriginalContent() throws {
        let raw = #"{"msg_key":123,"sender_uid":456,"msg_seqno":7,"msg_type":1,"msg_status":1,"content":"{\"content\":\"hidden text\"}","timestamp":100}"#
        let json = try JSONDecoder().decode(SpaceJSON.self, from: Data(raw.utf8))
        let message = try XCTUnwrap(PrivateMessage.parse(json))
        XCTAssertEqual(message.text, "消息已撤回")
        XCTAssertEqual(message.id, "123")
        XCTAssertEqual(message.sequence, 7)
    }

    func testMalformedPrivateContentHasReadableFallback() throws {
        let raw = #"{"msg_key":"9223372036854775807","sender_uid":456,"msg_type":1,"content":"not json"}"#
        let json = try JSONDecoder().decode(SpaceJSON.self, from: Data(raw.utf8))
        XCTAssertEqual(PrivateMessage.parse(json)?.text, "[无法读取的文本消息]")
        XCTAssertEqual(PrivateMessage.parse(json)?.id, "9223372036854775807")
    }

    func testDynamicPayloadSupportsTextAndPictures() throws {
        let picture = DynamicUpload(url: "https://i0.hdslb.com/bfs/new_dyn/image.jpg", width: 1200, height: 800)
        let data = try BiliAPI.dynamicPublishPayload(text: "", pictures: [picture])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let request = try XCTUnwrap(object["dyn_req"] as? [String: Any])
        XCTAssertEqual(request["scene"] as? Int, 2)
        let pictures = try XCTUnwrap(request["pics"] as? [[String: Any]])
        XCTAssertEqual(pictures.first?["img_width"] as? Int, 1200)
        XCTAssertEqual(pictures.first?["img_src"] as? String, picture.url)
        XCTAssertNoThrow(try BiliAPI.dynamicPublishPayload(text: "文字动态", pictures: []))
    }

    func testDynamicPayloadRejectsInvalidLimits() {
        let picture = DynamicUpload(url: "https://i0.hdslb.com/image.jpg", width: 1, height: 1)
        XCTAssertThrowsError(try BiliAPI.dynamicPublishPayload(text: " ", pictures: []))
        XCTAssertThrowsError(try BiliAPI.dynamicPublishPayload(text: String(repeating: "字", count: 2001), pictures: []))
        XCTAssertThrowsError(try BiliAPI.dynamicPublishPayload(text: "", pictures: Array(repeating: picture, count: 10)))
        XCTAssertThrowsError(try BiliAPI.dynamicPublishPayload(text: "", pictures: [DynamicUpload(url: picture.url, width: 0, height: 1)]))
    }

    func testPrivateImageURLOnlyAllowsBilibiliImageHosts() {
        XCTAssertEqual(PrivateMessage.safeImageURL("http://i0.hdslb.com/bfs/im/picture.jpg")?.scheme, "https")
        XCTAssertNotNil(PrivateMessage.safeImageURL("https://message.biliimg.com/bfs/im/picture.png"))
        for value in ["file:///tmp/image.jpg", "https://localhost/image.jpg", "https://hdslb.com.evil.test/image.jpg", "https://user@i0.hdslb.com/image.jpg", "https://i0.hdslb.com:444/image.jpg"] {
            XCTAssertNil(PrivateMessage.safeImageURL(value))
        }
    }

    func testPhotoProcessorRejectsNonImageData() {
        XCTAssertThrowsError(try DynamicPhotoProcessor.prepare(Data("not an image".utf8)))
    }
}

final class LiveChatTests: XCTestCase {
    private func message(
        _ id: String?, uid: Int64 = 1, at timestamp: TimeInterval = 100,
        source: LiveChatMessage.Source = .realtime
    ) -> LiveChatMessage {
        LiveChatMessage(id: id, uid: uid, nickname: "观众", text: "666", timestamp: timestamp, source: source)
    }

    func testBatchCountIgnoresHistoryAndDuplicatesEvenWhenFull() {
        var chat = LiveChatLog()
        chat.mergeHistory((0..<300).map { message("h\($0)", at: Double($0), source: .history) })
        XCTAssertEqual(chat.receivedCount, 0)
        for i in 0..<5 {
            let item = message("m\(i)", at: Double(i + 300))
            XCTAssertTrue(chat.append(item))
            XCTAssertFalse(chat.append(item))
        }
        XCTAssertEqual(chat.receivedCount, 5)
        XCTAssertEqual(chat.messages.count, 300)
        XCTAssertEqual(chat.messages.first?.id, "h5")
        chat.mergeHistory([
            message("m4", at: 304, source: .history),
            message("new", at: 305, source: .history),
            message("old", at: 3, source: .history)
        ])
        XCTAssertEqual(chat.messages.first?.id, "h6")
        XCTAssertEqual(chat.messages.last?.id, "new")
        XCTAssertEqual(chat.receivedCount, 5)
    }

    func testHistoryUsesServerIDAndStableFallbackAcrossRefreshes() throws {
        let raw = #"[{"uid":1,"text":"666","id_str":"m","timeline":"2024-01-01 08:00:02"},{"uid":2,"text":"666","rnd":"1704067201"}]"#
        let items = try JSONDecoder().decode([SpaceJSON].self, from: Data(raw.utf8))
        let history = BiliAPI.liveHistoryMessages(items)
        XCTAssertEqual(history.first?.id, "m")
        XCTAssertEqual(history.first?.timestamp, 1_704_067_202)
        var chat = LiveChatLog()
        XCTAssertTrue(chat.append(message("m", at: 1_704_067_202.25)))
        chat.mergeHistory(history)
        chat.mergeHistory(BiliAPI.liveHistoryMessages(Array(items.reversed())))
        XCTAssertEqual(chat.messages.map(\.uid), [2, 1])
        XCTAssertFalse(chat.append(message("missing", uid: 2, at: 1_704_067_201.5)))
        XCTAssertEqual(chat.messages.map(\.id), ["missing", "m"])
    }

    func testEchoIsCountedOnceInEitherOrderWithoutHidingOtherSenders() {
        for ownID in ["own", nil] as [String?] {
            var chat = LiveChatLog()
            chat.uid = 1
            XCTAssertTrue(chat.append(message(ownID, source: .local)))
            XCTAssertTrue(chat.append(message("other", uid: 2)))
            XCTAssertFalse(chat.append(message("own")))
            XCTAssertEqual(chat.messages.map(\.id), ["own", "other"])
            XCTAssertEqual(chat.messages.map(\.isSelf), [true, false])
            XCTAssertEqual(chat.receivedCount, 2)
            chat.uid = 2
            XCTAssertEqual(chat.messages.map(\.isSelf), [false, true])

            var echoFirst = LiveChatLog()
            echoFirst.uid = 1
            XCTAssertTrue(echoFirst.append(message("own")))
            XCTAssertFalse(echoFirst.append(message(ownID, source: .local)))
            XCTAssertEqual(echoFirst.receivedCount, 1)
            XCTAssertTrue(echoFirst.append(message(nil, source: .local), presentAtSend: ["own"]))
        }
    }

    func testSendResponseUsesMessageIDAndRejectsFailure() throws {
        let extra = SpaceJSON.string(#"{"id_str":"own"}"#)
        let data = SpaceJSON.object(["mode_info": .object(["extra": extra])])
        let success = BiliResponse(code: 0, message: "", data: data, result: nil)
        XCTAssertEqual(try BiliAPI.sentLiveDanmakuID(success), "own")
        let noID = BiliResponse<SpaceJSON>(code: 0, message: "", data: nil, result: nil)
        XCTAssertNil(try BiliAPI.sentLiveDanmakuID(noID))
        let failure = BiliResponse(code: -101, message: "请先登录", data: data, result: nil)
        XCTAssertThrowsError(try BiliAPI.sentLiveDanmakuID(failure))
    }

    func testInlineEmoticonsKeepEntireMessage() throws {
        var meta: [Any] = Array(repeating: 0, count: 16)
        meta[4] = 1_704_067_202_500
        meta[15] = ["extra": #"{"id_str":"m","emots":{"[笑]":{"url":"https://i0.hdslb.com/emoji.png"}}}"#]
        func parse(_ text: String) throws -> LiveChatMessage {
            let info: [Any] = [meta, text, [1, "观众"] as [Any]]
            return try XCTUnwrap(BiliLivePacketCodec.parseDanmuMessage(["info": info]))
        }
        let mixed = try parse("[笑]正文[笑]")
        XCTAssertEqual(mixed.id, "m")
        XCTAssertEqual(mixed.timestamp, 1_704_067_202.5)
        XCTAssertEqual(mixed.text, "[笑]正文[笑]")
        XCTAssertNil(mixed.emoticonURL)
        XCTAssertNil(try parse("[笑][笑]").emoticonURL)
        XCTAssertNotNil(try parse("[笑]").emoticonURL)
    }

    @MainActor
    func testConnectingRoomUpdatesIdentityOnLoginSwitchAndLogout() {
        let client = LiveDanmakuClient()
        defer { client.disconnect() }
        for uid in [0, 1, 2, 0] as [Int64] {
            client.connect(roomId: 42, uid: uid)
            XCTAssertEqual(client.activeUID, uid)
            XCTAssertEqual(client.connectionState, .connecting)
        }
    }
}

@MainActor
final class PrivateChatStateTests: XCTestCase {
    func testTimeGroupsRespectMidnightAndFiveMinuteGap() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func message(_ seconds: Int64) -> PrivateMessage {
            PrivateMessage(id: String(seconds), sequence: seconds, senderID: 2, text: "hi", timestamp: seconds)
        }
        XCTAssertTrue(message(1).startsTimeGroup(after: nil, calendar: calendar))
        XCTAssertFalse(message(0).startsTimeGroup(after: nil, calendar: calendar))
        XCTAssertFalse(message(300).startsTimeGroup(after: message(1), calendar: calendar))
        XCTAssertTrue(message(301).startsTimeGroup(after: message(1), calendar: calendar))
        XCTAssertTrue(message(86400).startsTimeGroup(after: message(86399), calendar: calendar))
    }

    func testLatestRefreshPreservesHistoryDraftAndReplacesDuplicates() async {
        let account = SocialAccountContext(sessionID: AuthStore.shared.sessionID, mid: 1, cookie: "", csrf: "")
        let oldest = PrivateMessage(id: "a", sequence: 1, senderID: 2, text: "old", timestamp: 1)
        let middle = PrivateMessage(id: "b", sequence: 2, senderID: 2, text: "original", timestamp: 2)
        let updated = PrivateMessage(id: "b", sequence: 2, senderID: 2, text: "消息已撤回", timestamp: 2)
        let latest = PrivateMessage(id: "c", sequence: 3, senderID: 2, text: "new", timestamp: 3)
        var calls: [Int64?] = []
        let model = PrivateChatModel(
            captureAccount: { account }, validateAccount: { _ in },
            fetchMessages: { _, _, cursor in
                calls.append(cursor)
                switch calls.count {
                case 1: return PrivateMessagesPage(items: [middle], cursor: 2, hasMore: true)
                case 2: return PrivateMessagesPage(items: [oldest], cursor: 1, hasMore: false)
                default: return PrivateMessagesPage(items: [updated, latest, latest], cursor: 2, hasMore: true)
                }
            }
        )
        await model.load(peerID: 2, reset: true)
        await model.load(peerID: 2, reset: false)
        model.draft = "尚未发送"
        await model.refreshLatest(peerID: 2)
        XCTAssertEqual(model.items.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(model.items[1].text, "消息已撤回")
        XCTAssertEqual(model.draft, "尚未发送")
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(calls, [nil, 2, nil])
    }

    func testLatestRefreshFailurePreservesMessagesAndDraft() async {
        let account = SocialAccountContext(sessionID: AuthStore.shared.sessionID, mid: 1, cookie: "", csrf: "")
        let message = PrivateMessage(id: "a", sequence: 1, senderID: 2, text: "old", timestamp: 1)
        var calls = 0
        let model = PrivateChatModel(
            captureAccount: { account }, validateAccount: { _ in },
            fetchMessages: { _, _, _ in
                calls += 1
                if calls > 1 { throw APIError.server(code: -1, message: "网络失败") }
                return PrivateMessagesPage(items: [message], cursor: 1, hasMore: false)
            }
        )
        await model.load(peerID: 2, reset: true)
        model.draft = "draft"
        await model.refreshLatest(peerID: 2)
        XCTAssertEqual(model.items, [message])
        XCTAssertEqual(model.draft, "draft")
        XCTAssertEqual(model.error, "网络失败")
    }

    func testCancelledSendCannotClearNewSendOrAppendItsMessage() async {
        let account = SocialAccountContext(sessionID: AuthStore.shared.sessionID, mid: 1, cookie: "", csrf: "")
        let gate = PrivateSendGate()
        let model = PrivateChatModel(
            captureAccount: { account },
            validateAccount: { _ in },
            fetchMessages: { _, _, _ in PrivateMessagesPage(items: [], cursor: nil, hasMore: false) },
            sendText: { text, _, _ in try await gate.send(text) }
        )
        await model.load(peerID: 2, reset: true)
        model.draft = "A"
        model.send(peerID: 2)
        for _ in 0..<50 where gate.pending.count < 1 { await Task.yield() }
        guard gate.pending.count == 1 else { XCTFail("First send did not start"); return }
        model.cancel()
        model.draft = "B"
        model.send(peerID: 2)
        for _ in 0..<50 where gate.pending.count < 2 { await Task.yield() }
        guard gate.pending.count == 2 else {
            gate.finish(0)
            XCTFail("Second send did not start")
            return
        }
        gate.finish(0)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertTrue(model.isSending)
        XCTAssertTrue(model.items.isEmpty)
        gate.finish(1)
        for _ in 0..<50 where model.isSending { await Task.yield() }
        XCTAssertFalse(model.isSending)
        XCTAssertEqual(model.items.map(\.text), ["B"])
    }
}

@MainActor
private final class PrivateSendGate {
    var pending: [(String, CheckedContinuation<PrivateMessage, Error>)] = []

    func send(_ text: String) async throws -> PrivateMessage {
        try await withCheckedThrowingContinuation { pending.append((text, $0)) }
    }

    func finish(_ index: Int) {
        let (text, continuation) = pending[index]
        continuation.resume(returning: PrivateMessage(id: text, sequence: 0, senderID: 1, text: text, timestamp: 1))
    }
}
