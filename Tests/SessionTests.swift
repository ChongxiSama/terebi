import XCTest
@testable import Terebi

@MainActor
final class SessionTests: XCTestCase {
    func testDirectRetryRequiresUnsupportedURLInPlayerOrLog() {
        let cause = NSError(domain: NSURLErrorDomain, code: -1002)
        let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [NSUnderlyingErrorKey: cause])
        XCTAssertTrue(AVPlaybackEngine.shouldRetryDirect(wrapped, logDomain: nil, logCode: nil))
        XCTAssertTrue(AVPlaybackEngine.shouldRetryDirect(nil, logDomain: NSURLErrorDomain, logCode: -1002))
        XCTAssertFalse(AVPlaybackEngine.shouldRetryDirect(nil, logDomain: "CoreMediaErrorDomain", logCode: -1002))
        XCTAssertFalse(AVPlaybackEngine.shouldRetryDirect(URLError(.timedOut), logDomain: nil, logCode: nil))
    }

    func testPlayerErrorCodesKeepUnderlyingAndLogCodesWithoutMediaURLs() {
        let cause = NSError(domain: "CoreMediaErrorDomain", code: -12927)
        let error = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
            NSUnderlyingErrorKey: cause,
            NSURLErrorFailingURLStringErrorKey: "https://example.invalid/signed.m4s?token=private"
        ])
        let codes = AVPlaybackEngine.errorCodes(error, logDomain: "HTTP", logCode: 403)
        XCTAssertEqual(codes, ["AVFoundationErrorDomain -11800", "CoreMediaErrorDomain -12927", "HTTP 403"])
        XCTAssertEqual(AVPlaybackEngine.errorCodes(cause, logDomain: cause.domain, logCode: cause.code), [codes[1]])
        XCTAssertEqual(AVPlaybackEngine.errorCodes(nil, logDomain: "HTTP", logCode: 416), ["HTTP 416"])
        XCTAssertTrue(AVPlaybackEngine.errorCodes(nil).isEmpty)
    }

    func testPlayerExposesOriginalErrorAfterRecoveryAndClearsOnNewAttempt() {
        let session = makeSession()
        session.activate()
        defer { session.close() }
        let original = "AVFoundationErrorDomain -11800"
        session.engine.onItemFailure?([original, "CoreMediaErrorDomain -12927"])
        session.engine.onItemFailure?([original])
        session.engine.onReady?()
        XCTAssertEqual(session.playbackDiagnostics, original + "\nCoreMediaErrorDomain -12927")
        XCTAssertTrue(session.interactionMessage?.contains(original) == true)
        session.engine.onError?("无法播放")
        XCTAssertEqual(session.playbackError, "无法播放\n" + original)
        session.retry()
        XCTAssertNil(session.playbackDiagnostics)
    }

    func testSessionChangeRestartsLoadingAndPreservesPause() {
        let coordinator = PlaybackCoordinator()
        let session = makeSession()
        coordinator.enter(session)
        defer { coordinator.onLeavePage(session) }
        session.pause()
        var restarted = false
        let sync = session.engine.onStateChange
        session.engine.onStateChange = {
            restarted = true
            sync?()
        }
        coordinator.reloadStreamsForSessionChange()
        XCTAssertTrue(restarted)
        XCTAssertEqual(session.state, .loading)
        XCTAssertFalse(session.wantsPlayback)
    }

    func testSessionChangeRetriesFailedMiniPlayerAndLeavesClosedPlayerIdle() {
        let coordinator = PlaybackCoordinator()
        let session = makeSession()
        coordinator.enter(session)
        coordinator.minimize(session)
        coordinator.onLeavePage(session)
        session.engine.onError?("试看结束")
        XCTAssertEqual(session.state, .failed("试看结束"))
        coordinator.reloadStreamsForSessionChange()
        XCTAssertEqual(session.state, .loading)
        XCTAssertNil(session.playbackError)
        XCTAssertTrue(session.wantsPlayback)
        coordinator.clearMiniPlayer()
        coordinator.reloadStreamsForSessionChange()
        XCTAssertEqual(session.state, .idle)
    }

    func testPGCPlaybackPreservesBusinessErrorAndAllowsLegacySuccess() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PGCPlaybackProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = HTTPClient(session: session)
        do {
            _ = try await BiliAPI.pgcPlayURL(epId: 1, cid: 1, client: client)
            XCTFail("Expected the original playback error")
        } catch APIError.server(let code, let message) {
            XCTAssertEqual(code, -10403)
            XCTAssertEqual(message, "需要会员")
        }
        let result = try await BiliAPI.pgcPlayURL(epId: 2, cid: 2, client: client)
        XCTAssertEqual(result.quality, 80)
    }

    func testPGCPlaybackPrioritizesBusinessCodesOverHTTPStatus() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PGCPlaybackProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = HTTPClient(session: session)
        let cases: [(Int64, Int, String)] = [
            (3, -10403, "需要登录"),
            (4, 503, "地区限制"),
            (5, -10403, "需要会员"),
        ]
        for (episode, expectedCode, expectedMessage) in cases {
            do {
                _ = try await BiliAPI.pgcPlayURL(epId: episode, cid: episode, client: client)
                XCTFail("Expected a playback error for episode \(episode)")
            } catch APIError.server(let code, let message) {
                XCTAssertEqual(code, expectedCode)
                XCTAssertEqual(message, expectedMessage)
            }
        }
    }

    func testSessionTransitions() {
        let coordinator = PlaybackCoordinator.shared
        let first = makeSession()
        let second = makeSession()
        let third = makeSession()
        defer {
            coordinator.clearMiniPlayer()
            for session in [first, second, third] {
                coordinator.onLeavePage(session)
                session.close()
            }
        }

        coordinator.enter(first)
        coordinator.enter(second)
        coordinator.onLeavePage(first)
        XCTAssertEqual(first.state, .idle)
        XCTAssertEqual(second.state, .loading)
        coordinator.onLeavePage(second)
        coordinator.enter(third)
        XCTAssertEqual(second.state, .idle)
        XCTAssertEqual(third.state, .loading)
        coordinator.enter(second)
        coordinator.onLeavePage(third)
        XCTAssertEqual(second.state, .loading)
        XCTAssertEqual(third.state, .idle)
        coordinator.minimize(second)
        coordinator.onLeavePage(second)
        XCTAssertEqual(second.state, .loading)
        XCTAssertTrue(coordinator.showsMiniBar)
        XCTAssertTrue(coordinator.miniSession === second)
        coordinator.enter(second)
        XCTAssertFalse(coordinator.showsMiniBar)
        coordinator.enter(first)
        XCTAssertEqual(second.state, .idle)
        XCTAssertEqual(first.state, .loading)
        coordinator.setPlayMode(.listen, for: first)
        coordinator.onLeavePage(first)
        XCTAssertTrue(coordinator.miniSession === first)
        XCTAssertTrue(coordinator.showsMiniBar)
        XCTAssertEqual(coordinator.playMode, .listen)
        coordinator.clearMiniPlayer()
        XCTAssertEqual(first.state, .idle)
        XCTAssertNil(coordinator.miniSession)
        XCTAssertFalse(coordinator.showsMiniBar)
        XCTAssertEqual(coordinator.playMode, .watch)
    }

    private func makeSession() -> PlayerViewModel {
        PlayerViewModel(card: VideoCard(
            bvid: "", title: "Test", coverURL: nil, duration: 0,
            ownerName: "", ownerFaceURL: nil, views: 0, danmakus: 0
        ))
    }
}

private final class PGCPlaybackProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let episode = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ep_id" }?.value
        var statusCode = 200
        let body: String
        switch (url.path, episode) {
        case ("/pgc/player/web/v2/playurl", "3"), ("/pgc/player/web/playurl", "5"):
            statusCode = 503
            body = ""
        case ("/pgc/player/web/v2/playurl", "4"):
            body = #"{"code":503,"message":"地区限制"}"#
        case ("/pgc/player/web/v2/playurl", _):
            body = #"{"code":-10403,"message":"需要会员"}"#
        case ("/pgc/player/web/playurl", "2"):
            body = #"{"code":0,"result":{"quality":80}}"#
        case ("/pgc/player/web/playurl", "3"):
            body = #"{"code":-10403,"message":"需要登录"}"#
        default:
            body = #"{"code":-404,"message":"请求失败"}"#
        }
        guard let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
