import Foundation
import XCTest
@testable import Terebi

@MainActor
final class RequestLifecycleTests: XCTestCase {
    func testDanmakuResumeReclaimsCancelledSegmentsAndIgnoresOldResults() {
        var queue = PlayerViewModel.DanmakuSegmentQueue()
        let old = queue.requestID
        XCTAssertEqual(queue.claim(at: 380, duration: 1_800), [2])
        XCTAssertTrue(queue.finish(2, requestID: old, success: true))
        XCTAssertEqual(queue.claim(at: 380, duration: 1_800), [3, 4, 5])
        queue.cancel()

        XCTAssertEqual(queue.claim(at: 380, duration: 1_800), [3, 4, 5])
        XCTAssertFalse(queue.finish(3, requestID: old, success: true))
        XCTAssertTrue(queue.finish(3, requestID: queue.requestID, success: true))
        XCTAssertEqual(queue.claim(at: 380, duration: 1_800), [1])
        XCTAssertTrue(queue.claim(at: 800, duration: 1_800).isEmpty)
    }

    func testDanmakuFailureBacksOffAndSuccessfulEmptySegmentStopsRetrying() {
        var queue = PlayerViewModel.DanmakuSegmentQueue()
        let token = queue.requestID
        let start = ContinuousClock.now
        XCTAssertEqual(queue.claim(at: 0, duration: 60, now: start), [1])
        XCTAssertTrue(queue.finish(1, requestID: token, success: false, now: start))
        XCTAssertTrue(queue.claim(at: 1, duration: 60, now: start + .seconds(1)).isEmpty)
        XCTAssertEqual(queue.claim(at: 2, duration: 60, now: start + .seconds(2)), [1])
        XCTAssertTrue(queue.finish(1, requestID: token, success: false, now: start + .seconds(2)))
        XCTAssertTrue(queue.claim(at: 5, duration: 60, now: start + .seconds(5)).isEmpty)
        XCTAssertEqual(queue.claim(at: 6, duration: 60, now: start + .seconds(6)), [1])
        XCTAssertTrue(queue.finish(1, requestID: token, success: true, now: start + .seconds(6)))
        XCTAssertTrue(queue.claim(at: 30, duration: 60, now: start + .seconds(30)).isEmpty)
    }

    func testDanmakuLateDurationExtendsPrefetchAndBoundsExtremeSeek() {
        var queue = PlayerViewModel.DanmakuSegmentQueue()
        let token = queue.requestID
        XCTAssertEqual(queue.claim(at: 0, duration: .nan), [1])
        XCTAssertTrue(queue.finish(1, requestID: token, success: true))
        XCTAssertEqual(queue.claim(at: 360, duration: 900), [2, 3])
        XCTAssertTrue(queue.claim(at: 360, duration: 900).isEmpty)
        XCTAssertEqual(queue.claim(at: .greatestFiniteMagnitude, duration: .greatestFiniteMagnitude), [60])
        XCTAssertTrue(queue.claim(at: .infinity, duration: .infinity).isEmpty)
    }

    func testDanmakuPausedSeekSchedulesRetryForFailedPrefetch() {
        var queue = PlayerViewModel.DanmakuSegmentQueue()
        let token = queue.requestID
        let start = ContinuousClock.now
        XCTAssertEqual(queue.claim(at: 0, duration: 720, now: start), [1])
        XCTAssertTrue(queue.finish(1, requestID: token, success: true, now: start))
        XCTAssertEqual(queue.claim(at: 0, duration: 720, now: start), [2])
        XCTAssertTrue(queue.finish(2, requestID: token, success: false, now: start))
        XCTAssertNil(queue.retryDeadline)
        XCTAssertTrue(queue.claim(at: 400, duration: 720, now: start + .seconds(1)).isEmpty)
        XCTAssertEqual(queue.retryDeadline, start + .seconds(2))
        XCTAssertEqual(queue.claim(at: 400, duration: 720, now: start + .seconds(2)), [2])
        XCTAssertNil(queue.retryDeadline)
    }

    func testDanmakuRapidSeeksPrioritizeLatestPositionWhenSlotOpens() {
        var queue = PlayerViewModel.DanmakuSegmentQueue()
        let token = queue.requestID
        XCTAssertEqual(queue.claim(at: 0, duration: 3_600), [1])
        XCTAssertTrue(queue.finish(1, requestID: token, success: true))
        XCTAssertEqual(queue.claim(at: 0, duration: 3_600), [2, 3, 4])
        XCTAssertEqual(queue.claim(at: 1_440, duration: 3_600), [5])
        XCTAssertTrue(queue.claim(at: 1_800, duration: 3_600).isEmpty)
        XCTAssertTrue(queue.claim(at: 2_160, duration: 3_600).isEmpty)
        XCTAssertTrue(queue.finish(2, requestID: token, success: true))
        XCTAssertEqual(queue.claim(at: 2_160, duration: 3_600), [7])
    }

    func testNewDanmakuSourceRejectsPreviousRequestForSameSegment() {
        var queue = PlayerViewModel.DanmakuSegmentQueue()
        let previous = queue.requestID
        XCTAssertEqual(queue.claim(at: 0, duration: 120), [1])
        queue = PlayerViewModel.DanmakuSegmentQueue()
        XCTAssertEqual(queue.claim(at: 0, duration: 120), [1])
        XCTAssertFalse(queue.finish(1, requestID: previous, success: true))
        XCTAssertTrue(queue.finish(1, requestID: queue.requestID, success: true))
    }

    func testSigningConfigRejectsIncompleteOrUnexpandedValues() {
        let config = RequestSigningConfig(info: [
            "TEREBI_RECOMMEND_KEY": "sample",
            "TEREBI_RECOMMEND_SECRET": "  ",
            "TEREBI_SHOP_SECRET": "sample",
            "TEREBI_TICKET_KEY": "$(TEREBI_TICKET_KEY)"
        ])
        XCTAssertNil(config.recommend)
        XCTAssertNil(config.shop)
        XCTAssertNil(config.ticketKey)
    }

    func testSigningGroupsAreIndependent() {
        let config = RequestSigningConfig(info: [
            "TEREBI_RECOMMEND_KEY": " sample ",
            "TEREBI_RECOMMEND_SECRET": "test-only",
            "TEREBI_TICKET_KEY": "test-only"
        ])
        XCTAssertEqual(config.recommend?.key, "sample")
        XCTAssertEqual(config.recommend?.secret, "test-only")
        XCTAssertNil(config.shop)
        XCTAssertEqual(config.ticketKey, "test-only")
        XCTAssertEqual(RecommendFeedMode.resolved("app", appAvailable: config.recommend != nil), .app)
        XCTAssertEqual(RecommendFeedMode.resolved("web", appAvailable: true), .web)
        XCTAssertEqual(RecommendFeedMode.resolved("unknown", appAvailable: true), .web)
    }

    func testMissingSigningConfigUsesWebForSavedAppModeAndPagination() async {
        let config = RequestSigningConfig(info: [:])
        let mode = RecommendFeedMode.resolved("app", appAvailable: config.recommend != nil)
        var pages: [Int] = []
        let model = HomeViewModel(feedMode: mode, fetchWeb: { page in
            pages.append(page)
            return [self.card("web-\(page)")]
        }, fetchApp: { _, _ in
            XCTFail("App feed requires credentials")
            return ([], 0)
        })
        await model.loadInitial()
        await model.loadMore()
        XCTAssertEqual(pages, [0, 1])
        XCTAssertEqual(model.items.map(\.bvid), ["web-0", "web-1"])
    }

    func testOldFeedCannotReplaceNewSource() async {
        let pending = PendingRequest<[VideoCard]>()
        let expected = card("new")
        let model = HomeViewModel(feedMode: .web, fetchWeb: { _ in
            try await pending.value()
        }, fetchApp: { _, _ in ([expected], 42) })

        let old = Task { await model.loadInitial() }
        await fulfillment(of: [pending.started], timeout: 2)
        await model.setFeedMode(.app)
        pending.complete(.success([card("old")]))
        await old.value

        XCTAssertEqual(model.feedMode, .app)
        XCTAssertEqual(model.items.map(\.bvid), ["new"])
        XCTAssertEqual(model.state, .loaded)
    }

    func testOldPageCannotClearNewLoadingStateOrError() async {
        let oldPage = PendingRequest<[VideoCard]>()
        let newPage = PendingRequest<[VideoCard]>()
        let initial = card("first")
        var pageRequests = 0
        let model = HomeViewModel(feedMode: .web, fetchWeb: { index in
            if index == 0 { return [initial] }
            pageRequests += 1
            return try await (pageRequests == 1 ? oldPage : newPage).value()
        })
        await model.loadInitial()
        let old = Task { await model.loadMore() }
        await fulfillment(of: [oldPage.started], timeout: 2)
        await model.refresh()
        let latest = Task { await model.loadMore() }
        await fulfillment(of: [newPage.started], timeout: 2)

        oldPage.complete(.failure(URLError(.timedOut)))
        await old.value
        XCTAssertTrue(model.isLoadingMore)
        XCTAssertNil(model.loadMoreError)
        XCTAssertTrue(model.hasMore)

        newPage.complete(.success([card("second")]))
        await latest.value
        XCTAssertFalse(model.isLoadingMore)
        XCTAssertEqual(model.items.map(\.bvid), ["first", "second"])
    }

    func testRefreshBlocksPaginationUntilNewCursorIsReady() async {
        let refresh = PendingRequest<(items: [VideoCard], nextIdx: Int64)>()
        let initial = card("first")
        var firstPages = 0
        var cursors: [Int64] = []
        let model = HomeViewModel(feedMode: .app, fetchApp: { index, pull in
            if pull {
                firstPages += 1
                if firstPages == 1 { return ([initial], 10) }
                return try await refresh.value()
            }
            cursors.append(index)
            return ([self.card("next")], 30)
        })
        await model.loadInitial()
        let task = Task { await model.refresh() }
        await fulfillment(of: [refresh.started], timeout: 2)
        await model.loadMore()
        XCTAssertTrue(cursors.isEmpty)
        refresh.complete(.success(([card("refreshed")], 20)))
        await task.value
        await model.loadMore()
        XCTAssertEqual(cursors, [20])
        XCTAssertEqual(model.items.map(\.bvid), ["refreshed", "next"])
    }

    func testCancelledInitialLoadCanBeRetried() async {
        let pending = PendingRequest<[VideoCard]>()
        var attempts = 0
        let expected = card("retry")
        let model = HomeViewModel(feedMode: .web, fetchWeb: { _ in
            attempts += 1
            if attempts == 1 { return try await pending.value() }
            return [expected]
        })
        let task = Task { await model.loadInitial() }
        await fulfillment(of: [pending.started], timeout: 2)
        task.cancel()
        pending.complete(.success([card("cancelled")]))
        await task.value
        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(model.items.isEmpty)
        await model.loadInitial()
        XCTAssertEqual(model.state, .loaded)
        XCTAssertEqual(model.items.map(\.bvid), ["retry"])
    }

    func testDuplicatesWithinEachPageAreRemoved() async {
        let first = card("first")
        let second = card("second")
        let model = HomeViewModel(feedMode: .web, fetchWeb: { index in
            index == 0 ? [first, first] : [first, second, second]
        })
        await model.loadInitial()
        XCTAssertEqual(model.items.map(\.bvid), ["first"])
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.bvid), ["first", "second"])
    }

    func testRevokingOldCookiePreservesNewLogin() async {
        let received = XCTestExpectation(description: "Old session revoked")
        LogoutURLProtocol.setExpectation(received)
        defer { LogoutURLProtocol.setExpectation(nil) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LogoutURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = HTTPClient(session: session)
        await client.setLoginCookie("SESSDATA=old; bili_jct=old_csrf")
        let previous = await client.takeLoginCookie()
        XCTAssertEqual(previous, "SESSDATA=old; bili_jct=old_csrf")
        await client.setLoginCookie("SESSDATA=new; bili_jct=new_csrf")
        guard let previous else { return }
        await client.revokeLoginCookie(previous)
        await fulfillment(of: [received], timeout: 2)
        let current = await client.takeLoginCookie()
        XCTAssertEqual(current, "SESSDATA=new; bili_jct=new_csrf")
    }

    private func card(_ id: String) -> VideoCard {
        VideoCard(
            bvid: id, title: id, coverURL: nil, duration: 0,
            ownerName: "", ownerFaceURL: nil, views: 0, danmakus: 0
        )
    }
}

@MainActor
private final class PendingRequest<Value: Sendable> {
    let started = XCTestExpectation(description: "Request started")
    private var continuation: CheckedContinuation<Value, Error>?

    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            started.fulfill()
        }
    }

    func complete(_ result: Result<Value, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

private final class LogoutURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var received: XCTestExpectation?

    static func setExpectation(_ expectation: XCTestExpectation?) {
        lock.withLock { received = expectation }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let received = Self.lock.withLock { Self.received }
        received?.fulfill()
        XCTAssertEqual(request.url?.path, "/login/exit/v2")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "SESSDATA=old; bili_jct=old_csrf")
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"code\":0}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension RequestLifecycleTests {
    func testPlaybackTrialFlagFollowsSessionBeforeSigning() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlaybackQueryProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = HTTPClient(session: session)

        func check(_ qn: Int, guest: Bool) async throws {
            let play = try await client.getPlayURL(params: ["qn": String(qn)]) { params in
                XCTAssertEqual(params["try_look"], guest ? "1" : nil)
                return QueryEncoder.encode(params)
            }
            XCTAssertEqual(play.quality, qn)
        }

        try await check(80, guest: true)
        await client.setLoginCookie("bili_jct=test; SESSDATA=member==")
        for qn in [80, 112, 116, 120, 126] {
            try await check(qn, guest: false)
        }
        _ = await client.takeLoginCookie()
        try await check(80, guest: true)
        await client.setLoginCookie("buvid3=device; SESSDATA=")
        try await check(80, guest: true)

        do {
            _ = try await client.getPlayURL(params: ["qn": "116"]) { params in
                await client.setLoginCookie("SESSDATA=another")
                return QueryEncoder.encode(params)
            }
            XCTFail("Session changed while signing")
        } catch is CancellationError {}
    }
}

private final class PlaybackQueryProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.path == "/x/player/wbi/playurl",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let raw = items.first(where: { $0.name == "qn" })?.value, let qn = Int(raw),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let loggedIn = request.value(forHTTPHeaderField: "Cookie")?.contains("SESSDATA=member==") == true
        let trial = items.filter { $0.name == "try_look" }
        XCTAssertEqual(trial, loggedIn ? [] : [URLQueryItem(name: "try_look", value: "1")])
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"code\":0,\"data\":{\"quality\":\(qn)}}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
