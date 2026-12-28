import Foundation
import XCTest
@testable import Terebi

final class LiveListTests: XCTestCase {
    func testWebIDExtraction() {
        XCTAssertEqual(LiveWebID.extract(from: #"window._render_data_ = {"access_id":"abc.de-f_1"}"#), "abc.de-f_1")
        XCTAssertEqual(LiveWebID.extract(from: #"<script id="__RENDER_DATA__">%7B%22access_id%22%3A%22abc%22%7D</script>"#), "abc")
        XCTAssertNil(LiveWebID.extract(from: #"window._render_data_ = {"access_id":"bad&value"}"#))
        XCTAssertNil(LiveWebID.extract(from: #"{"access_id":"unrelated"}"#))
    }

    func testWebIDCoalescesAndIgnoresLateInvalidation() async throws {
        let counter = WebIDCounter()
        let webID = LiveWebID { await counter.next() }
        async let first = webID.value()
        async let second = webID.value()
        let ids = try await [first, second]
        XCTAssertEqual(ids, ["id1", "id1"])
        await webID.invalidate("id1")
        let refreshed = try await webID.value()
        XCTAssertEqual(refreshed, "id2")
        await webID.invalidate("id1")
        let cached = try await webID.value()
        XCTAssertEqual(cached, refreshed)
    }

    func testRecommendationUsesIndexWithoutSigning() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let result = try await BiliAPI.liveRoomsPage(
            page: 2, client: HTTPClient(session: session),
            webID: LiveWebID { XCTFail("Unexpected Web ID request"); return "unused" }
        ) { _ in
            XCTFail("Unexpected signing")
            return ""
        }
        XCTAssertEqual(result.items.map(\.roomId), [42])
        XCTAssertEqual(result.items.first?.areaName, "手游")
        XCTAssertTrue(result.hasMore)
    }

    func testAreaRefreshesAndSignsAgainOnce() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let client = HTTPClient(session: session)
        for parent in [1, 2] {
            let counter = WebIDCounter()
            let webID = LiveWebID { await counter.next() }
            do {
                let result = try await BiliAPI.liveRoomsPage(
                    page: 3, parentAreaId: parent, client: client, webID: webID
                ) { params in
                    XCTAssertEqual(params["parent_area_id"], String(parent))
                    XCTAssertEqual(params["area_id"], "0")
                    XCTAssertNotNil(params["w_webid"])
                    return QueryEncoder.encode(params) + "&w_rid=test"
                }
                XCTAssertEqual(parent, 1)
                XCTAssertEqual(result.items.first?.roomId, 43)
                XCTAssertFalse(result.hasMore)
            } catch APIError.server(code: -352, message: let message) {
                XCTAssertEqual(parent, 2)
                XCTAssertTrue(message.contains("风控"))
            }
            let count = await counter.count
            XCTAssertEqual(count, 2)
        }
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LiveListProtocol.self]
        return URLSession(configuration: config)
    }
}

private actor WebIDCounter {
    private(set) var count = 0

    func next() -> String {
        count += 1
        return "id\(count)"
    }
}

private final class LiveListProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "api.live.bilibili.com",
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://live.bilibili.com")
        let body: String
        switch url.path {
        case "/xlive/web-interface/v1/index/getListV2":
            XCTAssertEqual(value("page"), "2")
            XCTAssertEqual(value("web_location"), "444.7")
            body = #"{"code":0,"data":{"list":[{"roomid":42,"area_v2_name":"手游"}],"has_more":1}}"#
        case "/xlive/web-interface/v1/second/getList":
            XCTAssertEqual(value("page"), "3")
            XCTAssertEqual(value("w_rid"), "test")
            if value("w_webid") == "id1" || value("parent_area_id") == "2" {
                body = #"{"code":-352,"message":"-352","data":{"v_voucher":"test"}}"#
            } else {
                XCTAssertEqual(value("w_webid"), "id2")
                body = #"{"code":0,"data":{"list":[{"roomid":43}],"has_more":0}}"#
            }
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
