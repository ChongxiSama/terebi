import Foundation
import XCTest
@testable import Terebi

@MainActor
final class LibraryStateTests: XCTestCase {
    func testPlayAllLoadsEveryPageAndDeduplicatesInOrder() async throws {
        var requests: [Int] = []
        let model = FavoriteDetailViewModel(folder: folder) { _, page, _ in
            requests.append(page)
            switch page {
            case 1: return ([self.card("a"), self.card("a")], true)
            case 2: return ([self.card("a"), self.card("b")], true)
            default: return ([self.card("c")], false)
            }
        }
        let videos = try await model.allVideosForPlayback()
        XCTAssertEqual(requests, [1, 2, 3])
        XCTAssertEqual(videos.map(\.bvid), ["a", "b", "c"])
    }

    func testPlayAllThrowsInsteadOfReturningPartialQueue() async {
        let model = FavoriteDetailViewModel(folder: folder) { _, page, _ in
            if page == 1 { return ([self.card("a")], true) }
            throw URLError(.timedOut)
        }
        do {
            _ = try await model.allVideosForPlayback()
            XCTFail("An incomplete queue must not be reported as all videos")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
    }

    func testPlayAllRejectsNonAdvancingPages() async {
        var requests = 0
        let model = FavoriteDetailViewModel(folder: folder) { _, _, _ in
            requests += 1
            return ([self.card("a")], true)
        }
        do {
            _ = try await model.allVideosForPlayback()
            XCTFail("Repeated pages must terminate with an error")
        } catch {
            XCTAssertEqual(requests, 2)
        }
    }

    func testPaginationFailureRetriesSamePage() async {
        var pageTwoAttempts = 0
        let model = FavoriteDetailViewModel(folder: folder) { _, page, _ in
            if page == 1 { return ([self.card("a")], true) }
            XCTAssertEqual(page, 2)
            pageTwoAttempts += 1
            if pageTwoAttempts == 1 { throw URLError(.timedOut) }
            return ([self.card("b")], false)
        }
        await model.loadInitial()
        await model.loadMore()
        XCTAssertTrue(model.hasMore)
        XCTAssertNotNil(model.loadMoreError)
        XCTAssertEqual(model.items.map(\.bvid), ["a"])
        await model.loadMore()
        XCTAssertNil(model.loadMoreError)
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(model.items.map(\.bvid), ["a", "b"])
    }

    func testRecentHistoryUsesNewestCopyFromEitherSource() {
        let local = [entry("a", time: 10, progress: 10), entry("b", time: 30, progress: 30)]
        let cloud = [
            AccountHistoryItem(id: "a", deleteKid: nil, card: card("a"), progress: 20, viewAt: Date(timeIntervalSince1970: 20)),
            AccountHistoryItem(id: "b", deleteKid: nil, card: card("b"), progress: 5, viewAt: Date(timeIntervalSince1970: 5))
        ]
        let result = ProfileRecentVideo.merge(local: local, cloud: cloud)
        XCTAssertEqual(result.map(\.bvid), ["b", "a"])
        XCTAssertEqual(result.map(\.progress), [30, 20])
    }

    func testRecentHistoryKeepsNewestTenAfterMerging() {
        let local = (0..<15).map { entry("v\($0)", time: Double($0), progress: 0) }
        let result = ProfileRecentVideo.merge(local: local, cloud: [])
        XCTAssertEqual(result.count, 10)
        XCTAssertEqual(result.first?.bvid, "v14")
        XCTAssertEqual(result.last?.bvid, "v5")
    }

    func testWatchLaterContinuesPastEntirelyUnavailablePage() async throws {
        var requests: [Int] = []
        let model = WatchLaterViewModel { page, _, _ in
            requests.append(page)
            switch page {
            case 1: return WatchLaterPage(items: [], rawIDs: ["unavailable"])
            case 2: return WatchLaterPage(
                items: [WatchLaterItem(card: self.card("valid"), progress: 0, addedAt: nil)],
                rawIDs: ["valid"]
            )
            default: return WatchLaterPage(items: [], rawIDs: [])
            }
        }
        let videos = try await model.allVideosForPlayback()
        XCTAssertEqual(videos.map(\.bvid), ["valid"])
        XCTAssertEqual(requests, [1, 2, 3])
        requests = []
        await model.load()
        XCTAssertTrue(model.hasMore)
        XCTAssertTrue(model.allItems.isEmpty)
        await model.loadMore()
        XCTAssertEqual(model.allItems.map(\.card.bvid), ["valid"])
        XCTAssertEqual(requests, [1, 2])
    }

    private var folder: FavoriteFolder {
        FavoriteFolder(id: 1, title: "Test", mediaCount: 3)
    }

    private func card(_ id: String) -> VideoCard {
        VideoCard(bvid: id, title: id, coverURL: nil, duration: 100, ownerName: "", ownerFaceURL: nil, views: 0, danmakus: 0)
    }

    private func entry(_ id: String, time: Double, progress: Double) -> HistoryEntry {
        HistoryEntry(bvid: id, title: id, coverString: nil, ownerName: "", duration: 100, progress: progress, updatedAt: Date(timeIntervalSince1970: time), cid: nil)
    }
}
