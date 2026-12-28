import Foundation

@main
struct PlaybackTests {
    static func main() async throws {
        let bytes = Data([0,0,0,44,115,105,100,120,0,0,0,0,0,0,0,1,0,0,0,10,0,0,0,0,0,0,0,2,0,0,0,1,0,0,0,12,0,0,0,30,0,0,0,0])
        let index = ISOBMFFIndex.parse(from: bytes)!
        precondition(index.initLength == 44)
        precondition(index.totalDuration == 3 && index.segments.first?.offset == 46)
        let header = Data([0,0,0,16]) + Data("ftypiso6".utf8) + Data([0,0,0,0])
        let movie = Data([0,0,0,8]) + Data("moov".utf8)
        let padding = Data([0,0,0,8]) + Data("free".utf8)
        let video = ISOBMFFIndex.parse(from: header + movie + padding + bytes)!
        precondition(video.initOffset == 0 && video.initLength == 24)
        precondition(video.segments.first?.offset == 78)
        for i in bytes.indices { precondition(ISOBMFFIndex.parse(from: bytes.prefix(i)) == nil) }
        var bad = bytes
        bad[31] = 2
        precondition(ISOBMFFIndex.parse(from: bad) == nil)
        bad[31] = 1
        bad[32] = 128
        precondition(ISOBMFFIndex.parse(from: bad) == nil)
        let proxy = DASHProxyServer()
        defer { proxy.stop() }
        let url = URL(string: "http://127.0.0.1:1/video")!
        for (v,a) in [(video,index),(index,nil),(nil,index),(nil,nil)] as [(ISOBMFFIndex?,ISOBMFFIndex?)] {
            let local = try? await proxy.register(descriptor: .init(videoCandidates: [url], audioCandidates: [url], videoBandwidth: 800000, videoCodecs: "avc1.640028", width: nil, height: nil, videoIndex: v, audioIndex: a))
            precondition((local != nil) == (v != nil && a != nil))
            if let local {
                let (data,_) = try await URLSession.shared.data(from: local)
                precondition(String(decoding: data, as: UTF8.self).contains("audio.m3u8"))
                let (playlist,_) = try await URLSession.shared.data(from: local.deletingLastPathComponent().appendingPathComponent("video.m3u8"))
                let media = String(decoding: playlist, as: UTF8.self)
                precondition(media.contains("BYTERANGE=\"24@0\""))
                precondition(media.contains("#EXT-X-BYTERANGE:12@78"))
            }
        }
        if let origin = ProcessInfo.processInfo.environment["TEST_MEDIA_URL"], let remote = URL(string: origin) {
            let local = try await proxy.register(descriptor: .init(videoCandidates: [url, remote], audioCandidates: [], videoBandwidth: 500000, videoCodecs: nil, width: nil, height: nil, videoIndex: nil, audioIndex: nil))
            var request = URLRequest(url: local)
            request.setValue("bytes=2-65537", forHTTPHeaderField: "Range")
            let (data,response) = try await URLSession.shared.data(for: request)
            precondition((response as? HTTPURLResponse)?.statusCode == 206 && data == Data(repeating: 97, count: 65536))
        }
        print("Playback tests passed")
    }
}
