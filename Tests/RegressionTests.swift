import AVFoundation
import CoreGraphics
import Foundation
import UIKit

import XCTest
@testable import Terebi

final class RegressionTests: XCTestCase {
    @MainActor
    func testPlaybackRetryKeepsLatestSeekUntilStopped() {
        let engine = AVPlaybackEngine()
        engine.prepareForRetry()
        XCTAssertNil(engine.player.currentItem)
        engine.seek(to: 18)
        engine.seek(to: 47)
        engine.seek(to: .nan)
        XCTAssertEqual(engine.position, 47)
        XCTAssertEqual(engine.pendingSeekTime, 47)
        engine.prepareForRetry()
        XCTAssertEqual(engine.pendingSeekTime, 47)
        engine.seek(to: 0)
        XCTAssertEqual(engine.pendingSeekTime, 0)
        engine.stop()
        engine.seek(to: 20)
        XCTAssertNil(engine.pendingSeekTime)
        XCTAssertEqual(engine.position, 0)
    }

    private func mediaBox(_ type: String, _ payload: Data) -> Data {
        let size = UInt32(payload.count + 8).bigEndian
        return withUnsafeBytes(of: size) { Data($0) } + Data(type.utf8) + payload
    }

    private func sampleIndex(_ type: String, header: Int, children: Data) throws -> ISOBMFFIndex {
        let entry = mediaBox(type, Data(repeating: 0, count: header) + children)
        var movie = mediaBox("stsd", Data([0, 0, 0, 0, 0, 0, 0, 1]) + entry)
        for name in ["stbl", "minf", "mdia", "trak", "moov"] {
            movie = mediaBox(name, movie)
        }
        let index = mediaBox("sidx", Data([
            0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 10,
            0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 1,
            0, 0, 0, 12, 0, 0, 0, 30, 0, 0, 0, 0
        ]))
        return try XCTUnwrap(ISOBMFFIndex.parse(from: movie + index))
    }

    func testVideoRangeUsesSampleDescription() throws {
        func color(_ transfer: UInt8) -> Data {
            mediaBox("colr", Data("nclx".utf8) + Data([0, 9, 0, transfer, 0, 9, 0]))
        }
        XCTAssertEqual(try sampleIndex("hvc1", header: 78, children: color(16)).videoRange, "PQ")
        XCTAssertEqual(try sampleIndex("av01", header: 78, children: color(18)).videoRange, "HLG")
        XCTAssertNil(try sampleIndex("hvc1", header: 78, children: color(1)).videoRange)
        XCTAssertNil(try sampleIndex("hvc1", header: 78, children: mediaBox("free", color(16))).videoRange)
        XCTAssertNil(try sampleIndex("hvc1", header: 78, children: color(16).dropLast()).videoRange)
        let profile5 = mediaBox("dvcC", Data([1, 0, 10, 53, 0]))
        XCTAssertEqual(try sampleIndex("dvh1", header: 78, children: profile5).videoRange, "PQ")
        let profile81 = mediaBox("dvvC", Data([1, 0, 16, 53, 16]))
        let pq = try sampleIndex("hvc1", header: 78, children: profile81)
        XCTAssertEqual(pq.videoRange, "PQ")
        XCTAssertEqual(pq.supplementalCodec, "dvh1.08.06/db1p")
        let profile84 = mediaBox("dvvC", Data([1, 0, 16, 61, 64]))
        let hlg = try sampleIndex("hvc1", header: 78, children: color(18) + profile84)
        XCTAssertEqual(hlg.videoRange, "HLG")
        XCTAssertEqual(hlg.supplementalCodec, "dvh1.08.07/db4h")
    }

    private func dolbyMaster(_ children: Data, entry: String, supplied: String?) throws -> String {
        let video = try sampleIndex(entry, header: 78, children: children)
        let descriptor = DASHProxyServer.StreamDescriptor(
            videoCandidates: [URL(fileURLWithPath: "/test.m4s")], audioCandidates: [],
            videoBandwidth: 5_000_000, videoCodecs: supplied,
            width: 1920, height: 1080, videoIndex: video, audioIndex: nil
        )
        return DASHProxyServer().buildMasterPlaylist(descriptor)
    }

    func testDolbyProfile5UsesRealLevelAndSignalsPQ() throws {
        let profile5 = mediaBox("dvcC", Data([1, 0, 10, 29, 0]))
        let master = try dolbyMaster(profile5, entry: "dvh1", supplied: "hvc1.2.4.L153.B0")
        XCTAssertTrue(master.contains("CODECS=\"dvh1.05.03\""))
        XCTAssertTrue(master.contains("VIDEO-RANGE=PQ"))
        XCTAssertFalse(master.contains("SUPPLEMENTAL-CODECS"))
        for codec in ["dvh1.05", "dvh1.05.06", "dvhe.05.07"] {
            let fallback = try dolbyMaster(Data(), entry: "dvh1", supplied: codec)
            XCTAssertTrue(fallback.contains("VIDEO-RANGE=PQ"))
            XCTAssertTrue(fallback.contains("CODECS=\"\(codec)\""))
        }
        let conflicting = try dolbyMaster(profile5, entry: "dvh1", supplied: "dvh1.08.07")
        XCTAssertTrue(conflicting.contains("CODECS=\"dvh1.05.03\""))
        XCTAssertTrue(conflicting.contains("VIDEO-RANGE=PQ"))
        XCTAssertFalse(conflicting.contains("SUPPLEMENTAL-CODECS"))
    }

    func testProfile8FallbackOnlyForKnownBilibiliLevels() throws {
        for level in ["03", "07"] {
            let master = try dolbyMaster(Data(), entry: "dvh1", supplied: "dvh1.08.\(level)")
            XCTAssertTrue(master.contains("CODECS=\"hvc1.2.4.L153.b0\""))
            XCTAssertTrue(master.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.\(level)/db4h\""))
            XCTAssertTrue(master.contains("VIDEO-RANGE=HLG"))
        }
        let pq = try dolbyMaster(Data(), entry: "dvh1", supplied: "dvh1.08.06")
        XCTAssertTrue(pq.contains("CODECS=\"hvc1.2.4.L150\""))
        XCTAssertTrue(pq.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.06/db1p\""))
        XCTAssertTrue(pq.contains("VIDEO-RANGE=PQ"))
        for codec in ["dvh1.08.09", "dvhe.08.06", "hvc1.2.4.L150"] {
            let unknown = try dolbyMaster(Data(), entry: "dvh1", supplied: codec)
            XCTAssertTrue(unknown.contains("CODECS=\"\(codec)\""))
            XCTAssertFalse(unknown.contains("VIDEO-RANGE"))
            XCTAssertFalse(unknown.contains("SUPPLEMENTAL-CODECS"))
        }
        let color = mediaBox("colr", Data("nclx".utf8) + Data([0, 9, 0, 18, 0, 9, 0]))
        let hlg = try dolbyMaster(color, entry: "dvh1", supplied: "dvh1.08.06")
        XCTAssertTrue(hlg.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.06/db4h\""))
        XCTAssertTrue(hlg.contains("VIDEO-RANGE=HLG"))
    }

    func testDolbyProfile8UsesHEVCBaseLayerAndDeclaredCompatibility() throws {
        let hevc = mediaBox("hvcC", Data([
            1, 2, 0x20, 0, 0, 0, 0xB0, 0, 0, 0, 0, 0, 153,
            0xF0, 0, 0xFC, 0xFD, 0xFA, 0xFA, 0, 0, 15, 0
        ]))
        let pq = mediaBox("dvvC", Data([1, 0, 16, 53, 16]))
        let hlg = mediaBox("dvvC", Data([1, 0, 16, 61, 64]))
        let partial = try dolbyMaster(hevc, entry: "dvh1", supplied: "dvh1.08.06")
        XCTAssertTrue(partial.contains("CODECS=\"hvc1.2.4.L153.B0\""))
        XCTAssertTrue(partial.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.06/db1p\""))
        let first = try dolbyMaster(pq + hevc, entry: "hvc1", supplied: "dvh1.08.03")
        XCTAssertTrue(first.contains("CODECS=\"hvc1.2.4.L153.B0\""))
        XCTAssertTrue(first.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.06/db1p\""))
        XCTAssertTrue(first.contains("VIDEO-RANGE=PQ"))
        let last = try dolbyMaster(hevc + hlg, entry: "dvh1", supplied: "dvh1.08.07")
        XCTAssertTrue(last.contains("CODECS=\"hvc1.2.4.L153.B0\""))
        XCTAssertTrue(last.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.07/db4h\""))
        XCTAssertTrue(last.contains("VIDEO-RANGE=HLG"))
        let truncated = try dolbyMaster(pq + hevc.dropLast(), entry: "hvc1", supplied: nil)
        XCTAssertFalse(truncated.contains("CODECS="))
        XCTAssertTrue(truncated.contains("VIDEO-RANGE=PQ"))
    }

    func testDolbyMasterPlaylist() throws {
        let profile84 = mediaBox("dvvC", Data([1, 0, 16, 61, 64]))
        let video = try sampleIndex("hvc1", header: 78, children: profile84)
        let dec3 = mediaBox("dec3", Data([0, 0, 32, 15, 0, 1, 16]))
        let audio = try sampleIndex("ec-3", header: 28, children: dec3)
        let url = URL(fileURLWithPath: "/test.m4s")
        let descriptor = DASHProxyServer.StreamDescriptor(
            videoCandidates: [url], audioCandidates: [url],
            videoBandwidth: 8_000_000, videoCodecs: "hvc1.2.4.L153.b0",
            width: 3840, height: 2160, videoIndex: video, audioIndex: audio,
            audioCodec: "ec-3", audioBandwidth: 768_000, frameRate: 24_000.0 / 1_001
        )
        let master = DASHProxyServer().buildMasterPlaylist(descriptor)
        XCTAssertTrue(master.contains("VIDEO-RANGE=HLG"))
        XCTAssertTrue(master.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.07/db4h\""))
        XCTAssertTrue(master.contains("CODECS=\"hvc1.2.4.L153.b0,ec-3\""))
        XCTAssertTrue(master.contains("CHANNELS=\"16/JOC\""))
        XCTAssertTrue(master.contains("FRAME-RATE=23.976"))
        XCTAssertTrue(master.contains("AVERAGE-BANDWIDTH=8768000"))
    }

    func testDASHFrameRateAliasesAndInvalidValues() throws {
        let streams = try JSONDecoder().decode([DASHStream].self, from: Data("""
        [{"id":126,"baseUrl":"https://example.org/a","frameRate":"60000/1001"},
         {"id":126,"baseUrl":"https://example.org/b","frame_rate":25},
         {"id":126,"baseUrl":"https://example.org/c","frameRate":"0/0","frame_rate":"29.97"},
         {"id":126,"baseUrl":"https://example.org/d","frameRate":"NaN"},
         {"id":126,"baseUrl":"https://example.org/e","frameRate":"25/0"},
         {"id":126,"baseUrl":"https://example.org/f","frameRate":""},
         {"id":126,"baseUrl":"https://example.org/g","frameRate":"30/1/2"}]
        """.utf8))
        XCTAssertEqual(try XCTUnwrap(streams[0].frameRate), 59.94006, accuracy: 0.00001)
        XCTAssertEqual(streams[1].frameRate, 25)
        XCTAssertEqual(streams[2].frameRate, 29.97)
        XCTAssertTrue(streams.dropFirst(3).allSatisfy { $0.frameRate == nil })
    }

    func testProfile8SDRMetadataOverridesBilibiliLevelHint() throws {
        let sdr = mediaBox("dvvC", Data([1, 0, 16, 53, 32]))
        let master = try dolbyMaster(sdr, entry: "hvc1", supplied: "dvh1.08.06")
        XCTAssertTrue(master.contains("VIDEO-RANGE=SDR"))
        XCTAssertFalse(master.contains("/db1p"))
    }

    func testLosslessMasterPlaylistUsesFLACAndCombinedBandwidth() throws {
        let audio = try sampleIndex("fLaC", header: 28, children: Data())
        let video = try sampleIndex("avc1", header: 78, children: Data())
        let url = URL(fileURLWithPath: "/test.m4s")
        let descriptor = DASHProxyServer.StreamDescriptor(
            videoCandidates: [url], audioCandidates: [url],
            videoBandwidth: 4_000_000, videoCodecs: "avc1.64002A",
            width: 1920, height: 1080, videoIndex: video, audioIndex: audio,
            audioCodec: "fLaC", audioBandwidth: 1_200_000
        )
        let master = DASHProxyServer().buildMasterPlaylist(descriptor)
        XCTAssertTrue(master.contains("avc1.64002A,fLaC"))
        XCTAssertTrue(master.contains("BANDWIDTH=5200000"))
        XCTAssertFalse(master.contains("mp4a"))
        XCTAssertFalse(master.contains("/JOC"))
    }

    func testAtmosRequiresJOCInEC3SampleEntry() throws {
        func audio(_ payload: [UInt8], type: String = "ec-3") throws -> ISOBMFFIndex {
            try sampleIndex(type, header: 28, children: mediaBox("dec3", Data(payload)))
        }
        let joc: [UInt8] = [0, 0, 32, 15, 0, 1, 16]
        let atmos = try audio(joc)
        XCTAssertEqual(atmos.audioSampleEntry, "ec-3")
        XCTAssertEqual(atmos.jocComplexity, 16)
        XCTAssertEqual(try audio([0, 1, 32, 15, 2, 0, 32, 15, 0, 1, 12]).jocComplexity, 12)
        XCTAssertNil(try audio([0, 0, 32, 15, 0, 0, 16]).jocComplexity)
        XCTAssertNil(try audio([0, 0, 32, 15, 0, 1, 0]).jocComplexity)
        for length in joc.indices {
            XCTAssertNil(try audio(Array(joc.prefix(length))).jocComplexity)
        }
        for type in ["mp4a", "fLaC"] {
            let plain = try audio(joc, type: type)
            XCTAssertEqual(plain.audioSampleEntry, type)
            XCTAssertNil(plain.jocComplexity)
        }
    }

    func testSpaceArchiveDecoding() throws {
        let json = """
        {
          "list": {
            "vlist": [
              {
                "aid": 112233,
                "bvid": "BV1xx411c7mD",
                "title": "[明日方舟] BGM",
                "pic": "//i0.hdslb.com/bfs/archive/a.jpg",
                "author": "CEPATO",
                "play": 137,
                "video_review": 12,
                "length": "04:29"
              },
              {
                "aid": 445566,
                "bvid": "BV1yy411c7mE",
                "title": "长视频",
                "pic": "https://i0.hdslb.com/bfs/archive/b.jpg",
                "author": "CEPATO",
                "play": "--",
                "video_review": "8",
                "length": "1:02:05"
              }
            ]
          },
          "page": { "count": 2 }
        }
        """
        let decoded = try JSONDecoder().decode(SpaceVideoListDTO.self, from: Data(json.utf8))
        let cards = (decoded.list?.vlist ?? []).compactMap(\.card)
        XCTAssertEqual(cards.count, 2)
        guard cards.count == 2 else { return }
        XCTAssert(cards[0].views == 137)
        XCTAssert(cards[0].duration == 269)
        XCTAssert(cards[0].ownerName == "CEPATO")
        XCTAssert(cards[0].danmakus == 12)
        XCTAssert(cards[0].aid == 112233)
        XCTAssert(cards[1].views == 0)
        XCTAssert(cards[1].duration == 3725)
        XCTAssert(cards[1].danmakus == 8)
    }

    func testCommentDecoding() throws {
        let json = """
        [
          {
            "rpid": 1001,
            "like": 42,
            "action": 1,
            "root": 0,
            "parent": 0,
            "rcount": 5,
            "content": { "message": "一级评论" }
          },
          {
            "rpid": 2002,
            "like": 3,
            "action": 0,
            "root": 1001,
            "parent": 1001,
            "rcount": 0,
            "content": { "message": "楼中楼回复" }
          }
        ]
        """
        let list = try JSONDecoder().decode([CommentDTO].self, from: Data(json.utf8))
        XCTAssertEqual(list.count, 2)
        guard list.count == 2 else { return }
        XCTAssert(list[0].action?.value == 1)
        XCTAssert(list[1].action?.value == 0)

        let topRawRoot = list[0].root?.value ?? 0
        let topRpid = list[0].rpid?.value ?? 0
        let topRootID = topRawRoot > 0 ? topRawRoot : topRpid
        XCTAssert(topRootID == 1001)

        let subRawRoot = list[1].root?.value ?? 0
        let subRpid = list[1].rpid?.value ?? 0
        let subRootID = subRawRoot > 0 ? subRawRoot : subRpid
        XCTAssert(subRootID == 1001)
    }

    func testDanmakuWireFieldsAndOmittedZeroValues() throws {
        let data = Data([
            0x0A, 0x10, 0x08, 0x7B, 0x18, 0x05, 0x20, 0x19, 0x3A, 0x01, 0x41,
            0x48, 0x09, 0x52, 0x01, 0x78, 0x58, 0x01,
            0x0A, 0x0D, 0x10, 0xE8, 0x07, 0x18, 0x01, 0x28, 0xFF, 0xFF, 0xFF, 0x07, 0x3A, 0x01, 0x42,
            0x0A, 0x05, 0x18, 0x07, 0x3A, 0x01, 0x43
        ])
        let items = try DanmakuParser.parse(data)
        XCTAssertEqual(items, [
            Danmaku(id: 123, progress: 0, mode: 5, fontSize: 25, color: 0, content: "A", pool: 1, weight: 9),
            Danmaku(progress: 1000, mode: 1, fontSize: 25, color: 0xFFFFFF, content: "B", weight: 0)
        ])
    }

    func testInvalidDanmakuResponsesAreNotCachedAsEmptySegments() throws {
        XCTAssertTrue(try DanmakuParser.parse(Data()).isEmpty)
        XCTAssertThrowsError(try DanmakuParser.parse(Data(#"{"code":-400,"message":"bad request"}"#.utf8)))
        XCTAssertThrowsError(try DanmakuParser.parse(Data([0x0A, 0x03, 0x3A, 0x01, 0x41, 0x0A, 0x02, 0x18])))
        XCTAssertThrowsError(try DanmakuParser.parse(Data([0x0A, 0x02, 0x48, 0x80])))
        XCTAssertThrowsError(try DanmakuParser.parse(Data([0x0A, 0x03, 0x3A, 0x02, 0x41])))
    }

    func testFixedAndScrollingDanmakuSharePhysicalLanes() {
        typealias Slot = DanmakuLanePlanner.ActiveSlot
        let scrolling = (0..<3).map { Slot(mode: 1, lane: $0, width: 100, startTime: 0, duration: 5) }
        let bottom = Slot(mode: 4, lane: 0, width: 150, startTime: 0, duration: 4, span: 2)
        let top = Slot(mode: 5, lane: 0, width: 150, startTime: 0, duration: 4, span: 2)
        func lane(_ mode: Int, _ active: [Slot], span: Int = 1, preferred: Int? = nil) -> Int? {
            DanmakuLanePlanner.pickLane(
                mode: mode, width: 100, startTime: 0.1, duration: 5, viewWidth: 390,
                maxLanes: 6, active: active, totalLanes: 6, span: span, preferredLane: preferred
            )
        }
        XCTAssertNil(lane(5, scrolling))
        XCTAssertEqual(lane(4, scrolling), 0)
        XCTAssertEqual(lane(1, [bottom], preferred: 5), 0)
        XCTAssertEqual(lane(5, [top]), 2)
        XCTAssertEqual(lane(4, [bottom]), 2)
        XCTAssertEqual(lane(1, [top, bottom]), 2)
        XCTAssertEqual(lane(6, [top, bottom], preferred: 3), 3)
        XCTAssertNil(lane(1, [top, bottom], span: 3))
        XCTAssertNil(lane(4, [Slot(mode: 1, lane: 3, width: 100, startTime: 0, duration: 4, span: 3)]))
        XCTAssertEqual(DanmakuLanePlanner.laneSpan(imageHeight: 44, laneHeight: 25, isSelf: false), 2)
    }

    @MainActor
    func testPausedDanmakuRespondToFilteringAndSubtitleInsets() {
        let canvas = DanmakuCanvasView(frame: CGRect(x: 0, y: 0, width: 390, height: 220))
        var style = DanmakuStyle()
        let items = (1...8).map { index in
            Danmaku(progress: 0, mode: 1, fontSize: 25, color: 0xFFFFFF, content: "弹幕\(index)", weight: 9)
        }
        func refresh() {
            canvas.configure(
                items: items, revision: 1, lastSent: nil, enabled: true, style: style,
                isPlaying: false, playbackRate: 1, bottomAvoidanceInset: 0
            )
        }
        refresh()
        let count = canvas.layer.sublayers?.count ?? 0
        XCTAssertGreaterThan(count, 1)
        style.minWeight = 10
        refresh()
        XCTAssertEqual(canvas.layer.sublayers?.count ?? 0, 0)
        style.minWeight = 6
        refresh()
        XCTAssertEqual(canvas.layer.sublayers?.count, count)
        canvas.updateBottomAvoidanceInset(120)
        let remaining = canvas.layer.sublayers ?? []
        XCTAssertFalse(remaining.isEmpty)
        XCTAssertLessThan(remaining.count, count)
        XCTAssertTrue(remaining.allSatisfy { $0.frame.maxY <= 100 })
        canvas.updateBottomAvoidanceInset(0)
        XCTAssertEqual(canvas.layer.sublayers?.count, count)
    }

    func testDanmakuLanePlanning() {
        let laneH = DanmakuLanePlanner.laneHeight(fontLineHeight: 20.3)
        XCTAssert(laneH >= 27)

        let topSlots: [DanmakuLanePlanner.ActiveSlot] = [
            .init(mode: 5, lane: 0, width: 120, startTime: 0, duration: 4),
            .init(mode: 5, lane: 1, width: 150, startTime: 0, duration: 4),
            .init(mode: 5, lane: 2, width: 180, startTime: 0, duration: 4),
        ]
        let rollingLane = DanmakuLanePlanner.pickLane(
            mode: 1,
            width: 100,
            startTime: 0.5,
            duration: 6.5,
            viewWidth: 400,
            maxLanes: 6,
            active: topSlots
        )
        XCTAssert(rollingLane == 3)

        let shortSlow = DanmakuLanePlanner.ActiveSlot(
            mode: 1,
            lane: 0,
            width: 40,
            startTime: 0,
            duration: 6.5
        )
        let catchUpLane = DanmakuLanePlanner.pickLane(
            mode: 1,
            width: 320,
            startTime: 1.5,
            duration: 6.5,
            viewWidth: 400,
            maxLanes: 4,
            active: [shortSlow]
        )
        XCTAssert(catchUpLane == 1)

        let rollingOnZero = DanmakuLanePlanner.ActiveSlot(
            mode: 1,
            lane: 0,
            width: 100,
            startTime: 0,
            duration: 6.5
        )
        let topLane = DanmakuLanePlanner.pickLane(
            mode: 5,
            width: 120,
            startTime: 0.2,
            duration: 4,
            viewWidth: 400,
            maxLanes: 4,
            active: [rollingOnZero]
        )
        XCTAssert(topLane == 1)

        let compactHeight = DanmakuLanePlanner.laneHeight(fontLineHeight: 20.3, extraSpacing: 4)
        let relaxedHeight = DanmakuLanePlanner.laneHeight(fontLineHeight: 20.3, extraSpacing: 14)
        XCTAssert(relaxedHeight - compactHeight == 10)

        let threeTopSlots: [DanmakuLanePlanner.ActiveSlot] = [
            .init(mode: 5, lane: 0, width: 100, startTime: 0, duration: 4),
            .init(mode: 5, lane: 1, width: 100, startTime: 0, duration: 4),
            .init(mode: 5, lane: 2, width: 100, startTime: 0, duration: 4),
        ]
        let cappedTop = DanmakuLanePlanner.pickLane(
            mode: 5,
            width: 100,
            startTime: 0.5,
            duration: 4,
            viewWidth: 400,
            maxLanes: 6,
            active: threeTopSlots,
            totalLanes: 6,
            preventOverlap: true
        )
        XCTAssert(cappedTop == nil)

        let allowedOverlapTop = DanmakuLanePlanner.pickLane(
            mode: 5,
            width: 100,
            startTime: 0.5,
            duration: 4,
            viewWidth: 400,
            maxLanes: 6,
            active: threeTopSlots,
            totalLanes: 6,
            preventOverlap: false
        )
        XCTAssert(allowedOverlapTop != nil)
    }

    func testBiliLinkParser() {
        XCTAssert(BiliLinkParser.avToBV(170001) == "BV17x411w7KC")
        XCTAssert(BiliLinkParser.avToBV(0) == nil)
        XCTAssert(BiliLinkParser.parse("BV17x411w7KC") == .video(bvid: "BV17x411w7KC"))
        XCTAssert(BiliLinkParser.parse("https://www.bilibili.com/video/BV17x411w7KC/?p=2") == .videoPage(bvid: "BV17x411w7KC", page: 2))
        XCTAssert(BiliLinkParser.parse("av170001") == .video(bvid: "BV17x411w7KC"))
        XCTAssert(BiliLinkParser.parse("https://www.bilibili.com/bangumi/play/ss28228") == .bangumi(seasonId: 28228))
        XCTAssert(BiliLinkParser.parse("ss28228") == .bangumi(seasonId: 28228))
        XCTAssert(BiliLinkParser.parse("https://live.bilibili.com/21452505") == .live(roomId: 21452505))
        XCTAssert(BiliLinkParser.parse("https://space.bilibili.com/123456") == .user(mid: 123456))
        XCTAssert(BiliLinkParser.parse("uid:98765") == .user(mid: 98765))
        XCTAssert(BiliLinkParser.parse("普通搜索词") == nil)
        XCTAssert(BiliLinkParser.parse("   ") == nil)
    }

    func testNumericBoundaries() throws {
        let decoder = JSONDecoder()
        for raw in ["1e100", "-1e100", "9223372036854775808.0"] {
            XCTAssertEqual(try decoder.decode(FlexibleInt.self, from: Data(raw.utf8)).value, 0)
        }
        XCTAssertEqual(try decoder.decode(FlexibleInt.self, from: Data("12.9".utf8)).value, 12)
        let value = try decoder.decode(SpaceJSON.self, from: Data("9007199254740993".utf8))
        XCTAssertEqual(value.int64Value, 9_007_199_254_740_993)
        XCTAssertEqual(MediaDurationParser.seconds(from: "1:02:05"), 3725)
        XCTAssertEqual(MediaDurationParser.seconds(from: "59", allowsPlainSeconds: true), 59)
        for invalid in ["1::2", "1:60", "-1:20", "999999999999999999:59", "1:2:3:4"] {
            XCTAssertEqual(MediaDurationParser.seconds(from: invalid), 0, invalid)
        }
    }

    func testFavoriteFolderPrivacy() throws {
        let json = """
        [
          { "id": 1, "title": "默认收藏夹", "media_count": 10, "attr": 0 },
          { "id": 2, "title": "私密收藏夹", "media_count": 3, "attr": 23 }
        ]
        """
        let folders = try JSONDecoder().decode([FavoriteFolder].self, from: Data(json.utf8))
        XCTAssertEqual(folders.count, 2)
        guard folders.count == 2 else { return }
        XCTAssert(!folders[0].isPrivate)
        XCTAssert(folders[1].isPrivate)
    }
}
