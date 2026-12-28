import Foundation
import UIKit
import XCTest
@testable import Terebi

@MainActor
final class PlaybackStateTests: XCTestCase {
    func testPlayerMenuPreservesSelectionAndDisabledActionsInSubmenus() throws {
        let item = PlayerMenuItem.submenu("音质", icon: "waveform", children: [
            .action("标准", selected: true) {},
            .action("无损", enabled: false) {}
        ])
        let menu = try XCTUnwrap(item.element as? UIMenu)
        let actions = try XCTUnwrap(menu.children as? [UIAction])
        XCTAssertEqual(actions.map(\.title), ["标准", "无损"])
        XCTAssertEqual(actions.map(\.state), [.on, .off])
        XCTAssertEqual(actions.map { $0.attributes.contains(.disabled) }, [false, true])
    }

    func testPlayerDoubleTapsRestoreVisibilityAndConsumeEachPair() {
        var taps = PlayerTapPair()
        let point = CGPoint(x: 50, y: 100)
        XCTAssertNil(taps.register(at: point, time: 0, width: 300, visible: false))
        XCTAssertEqual(taps.register(at: point, time: 0.1, width: 300, visible: true), false)
        XCTAssertNil(taps.register(at: point, time: 0.2, width: 300, visible: true))
        XCTAssertEqual(taps.register(at: point, time: 0.3, width: 300, visible: false), true)
    }

    func testPlayerTapPairUsesRadialDistance() {
        var taps = PlayerTapPair()
        XCTAssertNil(taps.register(at: CGPoint(x: 50, y: 100), time: 0, width: 300, visible: false))
        XCTAssertNil(taps.register(at: CGPoint(x: 80, y: 130), time: 0.1, width: 300, visible: true))
        XCTAssertEqual(taps.register(at: CGPoint(x: 56, y: 98), time: 0.2, width: 300, visible: false), true)
    }

    func testPlayerTapAfterTimeoutOrAcrossDistanceOrZoneStartsANewPair() {
        var taps = PlayerTapPair()
        let point = CGPoint(x: 40, y: 50)
        XCTAssertNil(taps.register(at: point, time: 0, width: 300, visible: false))
        XCTAssertNil(taps.register(at: point, time: 0.3, width: 300, visible: true))
        XCTAssertNil(taps.register(at: CGPoint(x: 95, y: 50), time: 0.4, width: 300, visible: false))
        XCTAssertNil(taps.register(at: CGPoint(x: 105, y: 50), time: 0.5, width: 300, visible: true))
        XCTAssertEqual(taps.register(at: CGPoint(x: 108, y: 55), time: 0.6, width: 300, visible: false), true)
    }

    func testDolbyVisionPrefersAppleSampleEntriesAndRetriesWithinHEVC() throws {
        let streams = try JSONDecoder().decode([DASHStream].self, from: Data("""
        [{"id":126,"codecid":13,"codecs":"av01.0.12M.10","bandwidth":9000,"baseUrl":"https://example.org/av1"},
         {"id":126,"codecid":12,"codecs":"dvhe.05.06","bandwidth":8000,"baseUrl":"https://example.org/dvhe"},
         {"id":126,"codecid":12,"codecs":"hvc1.2.4.L153.B0","bandwidth":7000,"baseUrl":"https://example.org/hevc"},
         {"id":126,"codecid":12,"codecs":"dvh1.05.06","bandwidth":6000,"baseUrl":"https://example.org/dvh1"},
         {"id":80,"codecid":7,"baseUrl":"https://example.org/hd"}]
        """.utf8))
        XCTAssertEqual(PlayerViewModel.preferredVideo(in: streams, qn: 126, supportsAV1: true)?.codecs, "dvh1.05.06")
        let second = try XCTUnwrap(PlayerViewModel.alternateVideos(in: streams, qn: 126, supportsAV1: true))
        XCTAssertEqual(PlayerViewModel.preferredVideo(in: second, qn: 126, supportsAV1: true)?.codecs, "hvc1.2.4.L153.B0")
        let third = try XCTUnwrap(PlayerViewModel.alternateVideos(in: second, qn: 126, supportsAV1: true))
        XCTAssertEqual(PlayerViewModel.preferredVideo(in: third, qn: 126, supportsAV1: true)?.codecs, "dvhe.05.06")
        XCTAssertNil(PlayerViewModel.alternateVideos(in: third, qn: 126, supportsAV1: false))
        let fourth = try XCTUnwrap(PlayerViewModel.alternateVideos(in: third, qn: 126, supportsAV1: true))
        XCTAssertEqual(PlayerViewModel.preferredVideo(in: fourth, qn: 126, supportsAV1: true)?.codecid, 13)
        XCTAssertNil(PlayerViewModel.alternateVideos(in: fourth, qn: 126, supportsAV1: true))
    }

    func testDolbyVisionAV1WithoutCodecIDRequiresHardwareSupport() throws {
        let streams = try JSONDecoder().decode([DASHStream].self, from: Data("""
        [{"id":126,"codecs":"dav1.10.06","baseUrl":"https://example.org/dav1"},
         {"id":126,"codecs":"av01.0.12M.10","baseUrl":"https://example.org/av1"}]
        """.utf8))
        XCTAssertNil(PlayerViewModel.preferredVideo(in: streams, qn: 126, supportsAV1: false))
        XCTAssertEqual(PlayerViewModel.preferredVideo(in: streams, qn: 126, supportsAV1: true)?.id, 126)
    }

    func testAutoChooses1080P60AndRetriesAnotherCodecBeforeDowngrading() throws {
        let streams = try JSONDecoder().decode([DASHStream].self, from: Data("""
        [{"id":80,"height":1080,"codecid":7,"baseUrl":"https://example.org/hd"},
         {"id":116,"height":1080,"codecid":7,"baseUrl":"https://example.org/60-avc"},
         {"id":116,"height":1080,"codecid":12,"baseUrl":"https://example.org/60-hevc"}]
        """.utf8))
        let remaining = try XCTUnwrap(PlayerViewModel.alternateVideos(in: streams, qn: 116))
        XCTAssertEqual(PlayerViewModel.preferredVideo(in: remaining, qn: nil)?.id, 116)
        XCTAssertEqual(PlayerViewModel.preferredVideo(in: remaining, qn: 116)?.codecid, 12)
        XCTAssertNil(PlayerViewModel.alternateVideos(in: remaining, qn: 116))
    }

    func testQualityPreferenceSurvivesAnEpisodeWithout4K() throws {
        let streams = try JSONDecoder().decode([DASHStream].self, from: Data("""
        [{"id":80,"height":1080,"codecid":7,"baseUrl":"https://example.org/hd"},
         {"id":120,"height":2160,"codecid":12,"baseUrl":"https://example.org/4k"}]
        """.utf8))
        for preference in [0, 120] {
            XCTAssertEqual(PlayerViewModel.preferredVideo(in: [streams[0]], qn: preference)?.id, 80)
            XCTAssertEqual(PlayerViewModel.preferredVideo(in: streams, qn: preference)?.id, 120)
        }
        XCTAssertEqual(PlayerViewModel.preferredVideo(in: streams, qn: 80)?.id, 80)
    }

    func testQualityMenuRetainsRequestableFormatsButExcludesUnsupportedStreams() throws {
        let play = try JSONDecoder().decode(PlayURL.self, from: Data("""
        {"accept_quality":[126,120,64,64],"accept_description":["杜比视界","4K","高清","重复"],
         "support_formats":[{"quality":112,"new_description":"1080P+"},{"quality":116,"display_desc":"1080P60"},{"quality":120}],
         "dash":{"video":[
           {"id":120,"height":2160,"codecid":13,"baseUrl":"https://example.org/av1"},
           {"id":74,"height":720,"codecid":7,"baseUrl":"file:///invalid"},
           {"id":80,"height":1080,"codecid":12,"baseUrl":"","backup_url":["https://example.org/hd"]},
           {"id":64,"height":720,"codecid":7,"baseUrl":"https://example.org/sd"}
         ]}}
        """.utf8))
        let streams = try XCTUnwrap(play.dash?.video)
        let selected = try XCTUnwrap(PlayerViewModel.preferredVideo(in: streams, qn: 120, supportsAV1: false))
        XCTAssertEqual(selected.id, 80)
        let options = PlayerViewModel.availableQualities(play, selected: selected.id, supportsAV1: false)
        XCTAssertEqual(options.map(\.qn), [126, 116, 112, 80, 64])
        XCTAssertEqual(options.first { $0.qn == 116 }?.label, "1080P60")
        XCTAssertEqual(options.first { $0.qn == 80 }?.label, QualityOption.label(for: 80))
        XCTAssertEqual(options.first { $0.qn == 64 }?.label, "高清")
        XCTAssertEqual(PlayerViewModel.preferredVideo(in: streams, qn: 120, supportsAV1: true)?.id, 120)
    }

    func testProgressiveFallbackPreservesDASHOptionsAndActualQuality() throws {
        let play = try JSONDecoder().decode(PlayURL.self, from: Data("""
        {"quality":80,"accept_quality":[120,80],"accept_description":["4K","1080P"],"durl":[{"url":"https://example.org/hd"}]}
        """.utf8))
        let retry = [QualityOption(qn: 116, label: "1080P60")]
        let actual = QualityOption(qn: 80, label: "1080P")
        XCTAssertEqual(PlayerViewModel.availableQualities(play, selected: 80, retryOptions: retry), retry + [actual])
        XCTAssertEqual(PlayerViewModel.availableQualities(play, selected: 80).map(\.qn), [120, 80])
    }

    func testRemovingCurrentItemKeepsItsSuccessorNext() {
        let queue = PlaybackQueue()
        _ = queue.start(videos: [card("A"), card("B")])
        queue.remove(at: IndexSet(integer: 0))
        XCTAssertEqual(queue.currentIndex, -1)
        XCTAssertNil(queue.currentVideo)
        XCTAssertTrue(queue.hasNext)
        XCTAssertEqual(queue.nextVideo()?.bvid, "B")
        XCTAssertFalse(queue.hasNext)
    }

    func testRemovingSeveralItemsPreservesThePlaybackBoundary() {
        let queue = PlaybackQueue()
        _ = queue.start(videos: ["A", "B", "C", "D", "E"].map(card), startIndex: 2)
        queue.remove(at: IndexSet([0, 2, 3]))
        XCTAssertEqual(queue.items.map(\.bvid), ["B", "E"])
        XCTAssertTrue(queue.hasPrevious)
        XCTAssertEqual(queue.nextVideo()?.bvid, "E")
        XCTAssertEqual(queue.previousVideo()?.bvid, "B")
    }

    func testReversingAfterRemovalUsesTheNewSuccessor() {
        let queue = PlaybackQueue()
        _ = queue.start(videos: ["A", "B", "C"].map(card), startIndex: 1)
        queue.remove(at: IndexSet(integer: 1))
        queue.reverseOrder()
        XCTAssertEqual(queue.nextVideo()?.bvid, "A")
    }

    func testFurtherRemovalAdjustsThePendingSuccessor() {
        let queue = PlaybackQueue()
        _ = queue.start(videos: ["A", "B", "C", "D"].map(card), startIndex: 1)
        queue.remove(at: IndexSet(integer: 1))
        queue.remove(at: IndexSet([0, 1]))
        XCTAssertEqual(queue.items.map(\.bvid), ["D"])
        XCTAssertEqual(queue.nextVideo()?.bvid, "D")
    }

    func testExplicitPageOverridesHistoryAndInvalidPageFallsBack() throws {
        let pages = try JSONDecoder().decode([VideoPageDTO].self, from: Data("""
        [{"cid":101,"page":1},{"cid":202,"page":2},{"cid":303,"page":3}]
        """.utf8))
        XCTAssertEqual(PlayerViewModel.initialPlaybackPage(pages: pages, requestedPage: 2, savedCID: 303)?.cid, 202)
        XCTAssertEqual(PlayerViewModel.initialPlaybackPage(pages: pages, requestedPage: 99, savedCID: 303)?.cid, 101)
        XCTAssertEqual(PlayerViewModel.initialPlaybackPage(pages: pages, requestedPage: nil, savedCID: 303)?.cid, 303)
        XCTAssertNil(PlayerViewModel.initialPlaybackPage(pages: [], requestedPage: 2, savedCID: nil))
    }

    func testSponsorBlockRequiresOptInAndKeepsLocalClipsInIncognitoMode() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "player.sponsorBlock")
        let clip = ClipInfoDTO(start: 0, end: 15, clipType: "OP", toastText: nil)
        var lookups: [String] = []
        let session = PlayerViewModel.SponsorBlockSession(bvid: "A", pgcClips: [clip], defaults: defaults) { bvid in
            lookups.append(bvid)
            return [SponsorSegment(id: "third-party", start: 20, end: 30, category: "sponsor")]
        }
        XCTAssertNil(session.request)
        XCTAssertEqual(session.segments.map(\.category), ["intro"])
        defaults.set(true, forKey: PlayerSettings.incognitoModeKey)
        defaults.set(true, forKey: PlayerSettings.sponsorBlockKey)
        XCTAssertNil(session.request)
        defaults.set(false, forKey: PlayerSettings.incognitoModeKey)
        let request = try XCTUnwrap(session.request)
        await request.value
        XCTAssertEqual(lookups, ["A"])
        XCTAssertEqual(session.segments.map(\.category), ["intro", "sponsor"])
        defaults.set(true, forKey: PlayerSettings.incognitoModeKey)
        XCTAssertNil(session.request)
        XCTAssertEqual(session.segments.map(\.category), ["intro"])
    }

    func testSponsorBlockDiscardsCancelledResponseAfterReenabling() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PlayerSettings.sponsorBlockKey)
        var calls = 0
        let session = PlayerViewModel.SponsorBlockSession(bvid: "A", pgcClips: [], defaults: defaults) { _ in
            calls += 1
            if calls == 1 {
                defaults.set(false, forKey: PlayerSettings.sponsorBlockKey)
                defaults.set(true, forKey: PlayerSettings.sponsorBlockKey)
                return [SponsorSegment(id: "old", start: 1, end: 4, category: "sponsor")]
            }
            return [SponsorSegment(id: "new", start: 5, end: 8, category: "sponsor")]
        }
        let first = try XCTUnwrap(session.request)
        await first.value
        XCTAssertTrue(first.isCancelled)
        let second = try XCTUnwrap(session.request)
        await second.value
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(session.segments.map(\.id), ["new"])
        defaults.set(false, forKey: PlayerSettings.sponsorBlockKey)
        XCTAssertNil(session.request)
        XCTAssertTrue(session.segments.isEmpty)
    }

    func testDanmakuTargetExpiresOnPageChangeEvenAfterReturning() throws {
        let pages = try JSONDecoder().decode([VideoPageDTO].self, from: Data("""
        [{"cid":101,"page":1},{"cid":202,"page":2}]
        """.utf8))
        let player = PlayerViewModel(card: card("A"))
        player.activate()
        defer { player.close() }
        player.selectPage(pages[0])
        let target = player.interactionContext
        let snapshot = player.currentVisibleDanmakuSnapshot()
        player.selectPage(pages[1])
        XCTAssertEqual(player.activeCid, 202)
        XCTAssertEqual(snapshot.context.cid, 101)
        XCTAssertFalse(player.canInteractWithDanmaku(in: snapshot.context))
        player.selectPage(pages[0])
        XCTAssertEqual(player.activeCid, target.cid)
        XCTAssertNotEqual(player.interactionContext, target)
        XCTAssertFalse(player.canInteractWithDanmaku(in: target))
    }

    func testDanmakuSnapshotCountsEntireWindowAndShowsClosestEighty() {
        let target = PlayerViewModel.InteractionContext(sessionID: UUID(), contentID: UUID(), bvid: "A", cid: 101)
        let times = [4_999, 5_000] + Array(9_960..<10_040) + [15_000, 15_001]
        let items = times.map { time in
            Danmaku(id: Int64(time), progress: time, mode: 1, fontSize: 25, color: 0xFFFFFF, content: "测试")
        }
        let snapshot = PlayerViewModel.DanmakuSnapshot(items: items, at: 10, context: target)
        XCTAssertEqual(snapshot.context, target)
        XCTAssertEqual(snapshot.timestamp, 10)
        XCTAssertEqual(snapshot.totalCount, 82)
        XCTAssertEqual(snapshot.entries.map(\.danmaku.progress), Array(9_960..<10_040))
    }

    func testDanmakuLikesIgnoreRepeatedTapsAndKeepConfirmedStateOnFailure() {
        let target = PlayerViewModel.InteractionContext(sessionID: UUID(), contentID: UUID(), bvid: "A", cid: 101)
        var likes = PlayerViewModel.DanmakuLikes()
        XCTAssertNil(likes.begin(-1, in: target))
        XCTAssertEqual(likes.begin(7, in: target), true)
        XCTAssertTrue(likes.isPending(7, in: target))
        XCTAssertNil(likes.begin(7, in: target))
        likes.finish(7, in: target, liked: true)
        XCTAssertTrue(likes.isLiked(7, in: target))
        XCTAssertEqual(likes.begin(7, in: target), false)
        likes.finish(7, in: target, liked: nil)
        XCTAssertFalse(likes.isPending(7, in: target))
        XCTAssertTrue(likes.isLiked(7, in: target))
        XCTAssertEqual(likes.begin(7, in: target), false)
        likes.finish(7, in: target, liked: false)
        XCTAssertFalse(likes.isLiked(7, in: target))
    }

    func testDanmakuLikesIsolatePagesAndIgnoreOldSessionCompletion() {
        let first = PlayerViewModel.InteractionContext(sessionID: UUID(), contentID: UUID(), bvid: "A", cid: 101)
        let second = PlayerViewModel.InteractionContext(sessionID: first.sessionID, contentID: UUID(), bvid: "A", cid: 202)
        let newLogin = PlayerViewModel.InteractionContext(sessionID: UUID(), contentID: second.contentID, bvid: "A", cid: 202)
        var likes = PlayerViewModel.DanmakuLikes()
        XCTAssertEqual(likes.begin(7, in: first), true)
        likes.finish(7, in: first, liked: true)
        XCTAssertFalse(likes.isLiked(7, in: second))
        XCTAssertEqual(likes.begin(7, in: second), true)
        XCTAssertFalse(likes.isPending(7, in: newLogin))
        XCTAssertEqual(likes.begin(7, in: newLogin), true)
        likes.finish(7, in: second, liked: true)
        XCTAssertTrue(likes.isPending(7, in: newLogin))
        XCTAssertFalse(likes.isLiked(7, in: newLogin))
    }

    func testBackgroundAdvanceIsOwnedByCoordinator() {
        let coordinator = PlaybackCoordinator()
        let first = PlayerViewModel(card: card("A"))
        var presented: PlayerViewModel?
        coordinator.enter(first, onAdvance: { presented = $0 })
        coordinator.enterBackgroundListen(first)
        coordinator.onLeavePage(first)
        first.onAutoPlayVideo?(card("B"))
        defer { coordinator.clearMiniPlayer() }
        XCTAssertNil(presented)
        XCTAssertEqual(first.state, .idle)
        XCTAssertEqual(coordinator.miniSession?.card.bvid, "B")
        XCTAssertEqual(coordinator.miniSession?.state, .loading)
        XCTAssertEqual(coordinator.playMode, .listen)
        XCTAssertTrue(coordinator.showsMiniBar)
    }

    func testVisibleAdvancePublishesTheNewSession() {
        let coordinator = PlaybackCoordinator()
        let first = PlayerViewModel(card: card("A"))
        var presented: PlayerViewModel?
        coordinator.enter(first, onAdvance: { presented = $0 })
        first.onAutoPlayVideo?(card("B"))
        defer {
            if let presented { coordinator.onLeavePage(presented) }
            first.close()
        }
        XCTAssertEqual(presented?.card.bvid, "B")
        XCTAssertEqual(first.state, .idle)
        coordinator.onLeavePage(first)
        XCTAssertEqual(presented?.state, .loading)
        XCTAssertFalse(coordinator.showsMiniBar)
    }

    func testProxyRestartDoesNotLoseTheCurrentListener() async throws {
        let proxy = DASHProxyServer()
        defer { proxy.stop() }
        for _ in 0..<10 {
            let pending = Task { try await proxy.start() }
            proxy.stop()
            let port = try await proxy.start()
            _ = try? await pending.value
            let current = try await proxy.start()
            XCTAssertEqual(port, current)
        }
    }

    func testLinkParserPreservesPageAndEpisodeTargets() {
        XCTAssertEqual(BiliLinkParser.parse("https://www.bilibili.com/video/BV17x411w7KC?p=2"), .videoPage(bvid: "BV17x411w7KC", page: 2))
        XCTAssertEqual(BiliLinkParser.parse("分享 https://www.bilibili.com/bangumi/play/ep123。"), .bangumiEpisode(episodeId: 123))
        XCTAssertEqual(BiliLinkParser.parse("ep1"), .bangumiEpisode(episodeId: 1))
        XCTAssertEqual(BiliLinkParser.parse("www.bilibili.com/video/av170001?p=3"), .videoPage(bvid: "BV17x411w7KC", page: 3))
    }

    func testLinkParserRejectsSpoofedHostsAndInvalidIDs() {
        for value in [
            "https://www.bilibili.com.evil.test/video/BV17x411w7KC",
            "https://www.bilibili.com@evil.test/video/BV17x411w7KC",
            "https://evil.test/?url=https://www.bilibili.com/video/BV17x411w7KC",
            "https://user@www.bilibili.com/video/BV17x411w7KC",
            "https://www.bilibili.com:444/video/BV17x411w7KC",
            "https://www.bilibili.com/video/BV17x411w7KC?p=0",
            "https://www.bilibili.com/video/BV17x411w7KC?p=-1",
            "https://www.bilibili.com/video/BV17x411w7KC?p=1&p=2",
            "https://www.bilibili.com/video/BV17x411w7KC?p=999999999999999999999999",
            "ep0", "ss-1", "uid:0", "live999999999999999999999999"
        ] {
            XCTAssertNil(BiliLinkParser.parse(value), value)
        }
    }

    func testShortLinkDomainValidation() {
        XCTAssertTrue(BiliLinkParser.isShortURL(URL(string: "https://b23.tv/abc")!))
        XCTAssertFalse(BiliLinkParser.isShortURL(URL(string: "https://b23.tv.evil.test/abc")!))
        XCTAssertFalse(BiliLinkParser.isShortURL(URL(string: "https://user@b23.tv/abc")!))
        XCTAssertFalse(BiliLinkParser.isAllowedURL(URL(string: "file:///video/BV17x411w7KC")!))
        XCTAssertNil(BiliLinkParser.parse("https://b23.tv/abc"))
    }

    func testLinkResolverLeavesKeywordsAsSearches() async throws {
        let target = try await BiliLinkResolver.resolve("普通搜索词")
        XCTAssertNil(target)
        let direct = try await BiliLinkResolver.resolve("ep123")
        XCTAssertEqual(direct, .bangumiEpisode(episodeId: 123))
    }

    private func card(_ id: String) -> VideoCard {
        VideoCard(
            bvid: id, title: id, coverURL: nil, duration: 0,
            ownerName: "", ownerFaceURL: nil, views: 0, danmakus: 0
        )
    }
}
