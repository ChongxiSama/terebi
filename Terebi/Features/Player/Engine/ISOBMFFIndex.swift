import Foundation

struct MediaSegment: Sendable {
    let offset: UInt64
    let length: UInt64
    let duration: Double
}

struct ISOBMFFIndex: Sendable {
    let initOffset: UInt64
    let initLength: UInt64
    let segments: [MediaSegment]
    let totalDuration: Double

    var peakBitRate: Double {
        segments.reduce(0) { max($0, Double($1.length) * 8 / $1.duration) }
    }

    private(set) var videoRange: String?
    private(set) var videoCodec: String?
    private(set) var dolbyProfile: UInt8?
    private(set) var supplementalCodec: String?
    private(set) var audioSampleEntry: String?
    private(set) var jocComplexity: Int?

    static func parse(from data: Data) -> ISOBMFFIndex? {
        var cursor = 0
        var movie: Range<Int>?
        guard data.startIndex == 0 else { return nil }
        while let box = data.nextBox(at: &cursor, end: data.endIndex) {
            if box.type == "moov" {
                movie = box.payload
            } else if box.type == "sidx" {
                guard var index = parseSidx(
                    data: data, payloadStart: box.payload.lowerBound, boxEnd: cursor, initEnd: movie?.upperBound ?? cursor
                ) else {
                    return nil
                }
                if let movie {
                    index.readSampleDescriptions(data, in: movie, path: ["trak", "mdia", "minf", "stbl", "stsd"][...])
                }
                return index
            }
        }
        return nil
    }

    private mutating func readSampleDescriptions(_ data: Data, in bounds: Range<Int>, path: ArraySlice<String>) {
        var cursor = bounds.lowerBound
        if let expected = path.first {
            while let box = data.nextBox(at: &cursor, end: bounds.upperBound) {
                if box.type == expected {
                    readSampleDescriptions(data, in: box.payload, path: path.dropFirst())
                }
            }
            return
        }
        guard bounds.count >= 8, data.readUInt32BE(at: cursor + 4) == 1 else { return }
        cursor += 8
        guard let entry = data.nextBox(at: &cursor, end: bounds.upperBound) else { return }
        cursor = entry.payload.lowerBound
        switch entry.type {
        case "ec-3", "ac-3", "fLaC", "mp4a", "Opus", "alac", "enca":
            guard entry.payload.count >= 28 else { return }
            audioSampleEntry = entry.type
            guard entry.type == "ec-3", data.readUInt16BE(at: cursor + 8) == 0 else { return }
            cursor += 28
            while let box = data.nextBox(at: &cursor, end: entry.payload.upperBound) {
                if box.type == "dec3" {
                    jocComplexity = data.readJOCComplexity(in: box.payload)
                    return
                }
            }
        case "hvc1", "hev1", "dvh1", "dvhe", "av01", "dav1", "avc1", "avc3", "vp09", "encv":
            guard entry.payload.count >= 78 else { return }
            var hevc: String?
            var dolby: Range<Int>?
            cursor += 78
            while let box = data.nextBox(at: &cursor, end: entry.payload.upperBound) {
                let start = box.payload.lowerBound
                switch box.type {
                case "colr":
                    guard box.payload.count >= 10 else { continue }
                    let kind = data.readASCII(at: start, length: 4)
                    guard kind == "nclc" || (kind == "nclx" && box.payload.count >= 11) else { continue }
                    switch data.readUInt16BE(at: start + 6) {
                    case 16: videoRange = "PQ"
                    case 18: videoRange = "HLG"
                    default: break
                    }
                case "hvcC":
                    hevc = data.readHEVCCodec(in: box.payload, sampleEntry: entry.type)
                case "dvcC", "dvvC", "dvwC":
                    if box.payload.count >= 4 { dolby = box.payload }
                default: break
                }
            }
            videoCodec = hevc
            guard let dolby else { return }
            let start = dolby.lowerBound
            let profile = data[start + 2] >> 1
            let level = (data[start + 2] & 1) << 5 | (data[start + 3] >> 3)
            let levelText = String(format: "%02d", Int(level))
            let dolbyHEVC = entry.type == "dvhe" || entry.type == "hev1" ? "dvhe" : "dvh1"
            dolbyProfile = profile
            if profile == 5 {
                videoRange = "PQ"
                videoCodec = level > 0 ? "\(dolbyHEVC).05.\(levelText)" : nil
                return
            }
            guard dolby.count >= 5, profile == 8 || profile == 10 else { return }
            let compatibility = data[start + 4] >> 4
            if profile == 8, compatibility == 2 {
                videoRange = "SDR"
                return
            }
            guard compatibility == 1 || compatibility == 4 else { return }
            videoRange = compatibility == 1 ? "PQ" : "HLG"
            let codec = profile == 8 ? "\(dolbyHEVC).08." : "dav1.10."
            let brand = compatibility == 1 ? "/db1p" : "/db4h"
            if level > 0 {
                supplementalCodec = codec + levelText + brand
            }
        default: break
        }
    }

    private static func parseSidx(data: Data, payloadStart: Int, boxEnd: Int, initEnd: Int) -> ISOBMFFIndex? {
        var offset = payloadStart
        guard offset + 12 <= boxEnd else { return nil }

        let version = data[offset]
        guard version <= 1 else { return nil }
        offset += 4 // version + flags
        offset += 4 // reference_ID

        let timescale = data.readUInt32BE(at: offset)
        offset += 4
        guard timescale > 0 else { return nil }

        let firstOffset: UInt64
        if version == 0 {
            guard offset + 8 <= boxEnd else { return nil }
            // skip earliest_presentation_time (4 bytes)
            firstOffset = UInt64(data.readUInt32BE(at: offset + 4))
            offset += 8
        } else {
            guard offset + 16 <= boxEnd else { return nil }
            // skip earliest_presentation_time (8 bytes)
            firstOffset = data.readUInt64BE(at: offset + 8)
            offset += 16
        }

        guard offset + 4 <= boxEnd else { return nil }
        offset += 2 // reserved
        let refCount = Int(data.readUInt16BE(at: offset))
        offset += 2

        guard refCount > 0, refCount <= (boxEnd - offset) / 12,
              firstOffset <= UInt64.max - UInt64(boxEnd) else { return nil }
        var currentByteOffset = UInt64(boxEnd) + firstOffset
        var segments: [MediaSegment] = []
        segments.reserveCapacity(refCount)
        var totalDuration: Double = 0

        for _ in 0..<refCount {
            guard offset + 12 <= boxEnd else { break }
            let word0 = data.readUInt32BE(at: offset)
            let refSize = UInt64(word0 & 0x7FFF_FFFF)
            let subsegDuration = data.readUInt32BE(at: offset + 4)
            offset += 12 // word0 (4) + subsegment_duration (4) + sap_flags (4)

            guard word0 >> 31 == 0, refSize > 0, subsegDuration > 0,
                  currentByteOffset <= UInt64.max - refSize else { return nil }
            let duration = Double(subsegDuration) / Double(timescale)
            segments.append(MediaSegment(offset: currentByteOffset, length: refSize, duration: duration))
            currentByteOffset += refSize
            totalDuration += duration
        }

        guard !segments.isEmpty else { return nil }
        return ISOBMFFIndex(
            initOffset: 0,
            initLength: UInt64(initEnd),
            segments: segments,
            totalDuration: totalDuration
        )
    }
}

private extension Data {
    func nextBox(at cursor: inout Int, end: Int) -> (type: String, payload: Range<Int>)? {
        guard end - cursor >= 8, let type = readASCII(at: cursor + 4, length: 4) else { return nil }
        var size = UInt64(readUInt32BE(at: cursor))
        let header = size == 1 ? 16 : 8
        if size == 1 {
            guard end - cursor >= 16 else { return nil }
            size = readUInt64BE(at: cursor + 8)
        } else if size == 0 {
            size = UInt64(end - cursor)
        }
        guard size >= UInt64(header), size <= UInt64(end - cursor) else { return nil }
        let start = cursor + header
        cursor += Int(size)
        return (type, start..<cursor)
    }

    func readHEVCCodec(in bounds: Range<Int>, sampleEntry: String) -> String? {
        let start = bounds.lowerBound
        guard bounds.count >= 23, self[start] == 1 else { return nil }
        let codec: String
        switch sampleEntry {
        case "hvc1", "dvh1": codec = "hvc1"
        case "hev1", "dvhe": codec = "hev1"
        default: return nil
        }
        let profile = self[start + 1]
        let space = ["", "A", "B", "C"][Int(profile >> 6)]
        let id = profile & 31
        let tier = profile & 32 == 0 ? "L" : "H"
        let level = self[start + 12]
        guard id > 0, level > 0 else { return nil }
        var flags = readUInt32BE(at: start + 2)
        var compatibility: UInt32 = 0
        for _ in 0..<32 {
            compatibility = (compatibility << 1) | (flags & 1)
            flags >>= 1
        }
        let hex = String(compatibility, radix: 16, uppercase: true)
        var value = "\(codec).\(space)\(id).\(hex).\(tier)\(level)"
        var constraints = self[(start + 6)..<(start + 12)]
        while constraints.last == 0 { constraints.removeLast() }
        for byte in constraints {
            value += String(format: ".%02X", Int(byte))
        }
        return value
    }

    func readJOCComplexity(in bounds: Range<Int>) -> Int? {
        guard bounds.count >= 2 else { return nil }
        let substreams = Int(self[bounds.lowerBound + 1] & 7) + 1
        var cursor = bounds.lowerBound + 2
        for _ in 0..<substreams {
            guard bounds.upperBound - cursor >= 3 else { return nil }
            let hasDependents = self[cursor + 2] & 0x1E != 0
            cursor += hasDependents ? 4 : 3
        }
        guard bounds.upperBound - cursor >= 2, self[cursor] & 1 == 1, self[cursor + 1] > 0 else { return nil }
        return Int(self[cursor + 1])
    }

    func readUInt16BE(at offset: Int) -> UInt16 {
        UInt16(self[offset]) << 8 | UInt16(self[offset + 1])
    }

    func readUInt32BE(at offset: Int) -> UInt32 {
        (UInt32(self[offset]) << 24)
            | (UInt32(self[offset + 1]) << 16)
            | (UInt32(self[offset + 2]) << 8)
            | UInt32(self[offset + 3])
    }

    func readUInt64BE(at offset: Int) -> UInt64 {
        (UInt64(readUInt32BE(at: offset)) << 32) | UInt64(readUInt32BE(at: offset + 4))
    }

    func readASCII(at offset: Int, length: Int) -> String? {
        guard offset + length <= endIndex else { return nil }
        return String(data: self[offset..<(offset + length)], encoding: .ascii)
    }
}
