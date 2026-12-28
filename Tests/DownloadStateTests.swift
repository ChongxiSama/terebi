import Foundation
import XCTest
@testable import Terebi

@MainActor
final class DownloadStateTests: XCTestCase {
    func testRestartPausesUnfinishedDownloadsAndPreservesCompleted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let items = [item(status: .downloading), item(status: .completed)]
        try JSONEncoder().encode(items).write(to: folder.appendingPathComponent("index.json"))
        let store = DownloadStore(directory: folder)
        XCTAssertEqual(store.items.map(\.status), [.paused, .completed])
        XCTAssertNotNil(store.items.first?.error)
    }

    func testInvalidIdentifierDoesNotQueueOrStartNetworkRequest() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(directory: folder)
        XCTAssertThrowsError(try store.enqueue(bvid: "../../bad", title: "Invalid"))
        XCTAssertThrowsError(try store.enqueue(bvid: "BV1234567890", cid: -1, title: "Invalid"))
        XCTAssertTrue(store.items.isEmpty)
    }

    func testStreamSelectionUsesSupportedCodecAndRequestedQuality() throws {
        let result = try decode("""
        {"dash":{"video":[
          {"id":120,"baseUrl":"https://example.invalid/high.m4s","codecid":7},
          {"id":80,"baseUrl":"https://example.invalid/av1.m4s","codecid":13},
          {"id":64,"baseUrl":"https://example.invalid/video.m4s","codecid":7}
        ],"audio":[{"id":30280,"baseUrl":"https://example.invalid/audio.m4s","bandwidth":128000}]}}
        """)
        let sources = try DownloadStore.sources(from: result, quality: 80)
        XCTAssertEqual(sources.map(\.name), ["video.mp4", "audio.mp4"])
        XCTAssertEqual(sources.first?.url.lastPathComponent, "video.m4s")
    }

    func testUnsupportedPlaylistAndUnsafeURLsAreRejected() throws {
        let playlist = try decode("""
        {"durl":[{"url":"https://example.invalid/video.m3u8"}]}
        """)
        XCTAssertThrowsError(try DownloadStore.sources(from: playlist, quality: 80))
        let local = try decode("""
        {"durl":[{"url":"file:///private/video.mp4"}]}
        """)
        XCTAssertThrowsError(try DownloadStore.sources(from: local, quality: 80))
    }

    func testMissingCompletedFileHasActionableFailure() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(directory: folder)
        var downloaded = item(status: .completed)
        downloaded.videoFile = "video.mp4"
        XCTAssertThrowsError(try store.localURLs(for: downloaded))
    }

    func testCorruptManifestIsNotOverwrittenByEnqueue() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bad = Data("invalid".utf8)
        let manifest = folder.appendingPathComponent("index.json")
        try bad.write(to: manifest)
        let store = DownloadStore(directory: folder)
        XCTAssertNotNil(store.storageError)
        XCTAssertThrowsError(try store.enqueue(bvid: "BV1234567890", title: "test"))
        XCTAssertEqual(try Data(contentsOf: manifest), bad)
    }

    func testEpisodeWithoutBVIDRequiresPositiveEpisodeAndCID() throws {
        XCTAssertNoThrow(try DownloadStore.validateIdentity(bvid: "", cid: 42, episodeID: 10))
        XCTAssertThrowsError(try DownloadStore.validateIdentity(bvid: "", cid: nil, episodeID: 10))
        XCTAssertThrowsError(try DownloadStore.validateIdentity(bvid: "", cid: 42, episodeID: nil))
        XCTAssertThrowsError(try DownloadStore.validateIdentity(bvid: "", cid: 0, episodeID: 10))
        XCTAssertThrowsError(try DownloadStore.validateIdentity(bvid: "", cid: 42, episodeID: -1))
        XCTAssertThrowsError(try DownloadStore.validateIdentity(bvid: "invalid", cid: 42, episodeID: 10))
        XCTAssertNoThrow(try DownloadStore.validateIdentity(bvid: "BV1234567890", cid: nil, episodeID: nil))
    }

    private func decode(_ json: String) throws -> PlayURL {
        try JSONDecoder().decode(PlayURL.self, from: Data(json.utf8))
    }

    private func item(status: OfflineDownload.Status) -> OfflineDownload {
        OfflineDownload(id: UUID(), bvid: "BV1234567890", cid: 1, episodeID: nil,
                        title: "Test", quality: 80, createdAt: Date(), status: status,
                        progress: 0, bytes: 0)
    }
}

extension DownloadStateTests {
    func testPremiumAudioSelectionAndOfflinePreference() throws {
        let play = try decode("""
        {"dash":{
          "video":[{"id":116,"baseUrl":"https://example.invalid/video.m4s","codecid":12}],
          "dolby":{"type":1,"audio":[{"id":30250,"base_url":"https://example.invalid/dolby.m4s","codecs":"ec-3"}]},
          "flac":{"display":true,"audio":{"id":30251,"baseUrl":"https://example.invalid/lossless.m4s","codecs":"fLaC"}},
          "audio":[{"id":30216,"baseUrl":"https://example.invalid/low.m4s","bandwidth":64000},
                   {"id":30280,"baseUrl":"https://example.invalid/aac.m4s","bandwidth":192000}]
        }}
        """)
        let dash = try XCTUnwrap(play.dash)
        let tracks = try dash.audioTracks()
        XCTAssertEqual(tracks.map(\.codec), ["ec-3", "fLaC", "mp4a.40.2"])
        XCTAssertFalse(tracks[0].matches("mp4a"))
        XCTAssertTrue(tracks[1].matches("fLaC"))
        XCTAssertEqual(try dash.audioTracks(preferred: .standard).map(\.quality), [.standard])
        XCTAssertEqual(try dash.audioTracks(preferred: .lossless).first?.quality, .lossless)
        for (quality, name) in [(PlaybackAudioQuality.dolby, "dolby.m4s"), (.lossless, "lossless.m4s"), (.standard, "aac.m4s")] {
            let sources = try DownloadStore.sources(from: play, quality: 116, audioQuality: quality)
            XCTAssertEqual(sources.last?.url.lastPathComponent, name)
        }
    }

    func testStandaloneLosslessUsesBackupAndInvalidTracksDoNotBecomeSilentVideo() throws {
        let play = try decode("""
        {"dash":{"video":[],"flac":{"audio":{"id":30251,"base_url":"file:///bad",
        "backup_url":["https://example.invalid/flac.m4s"]}}}}
        """)
        let tracks = try XCTUnwrap(play.dash).audioTracks()
        XCTAssertEqual(tracks.first?.codec, "fLaC")
        XCTAssertEqual(tracks.first?.candidates.first?.lastPathComponent, "flac.m4s")
        let invalid = try decode("""
        {"dash":{"video":[],"dolby":{"audio":[{"id":30250,"baseUrl":"file:///bad"}]}}}
        """)
        XCTAssertThrowsError(try invalid.dash?.audioTracks())
    }
}
