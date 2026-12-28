import CoreGraphics
import Foundation

struct Danmaku: Sendable, Equatable {
    let id: Int64
    let progress: Int
    let mode: Int
    let fontSize: Int
    let color: UInt32
    let midHash: String
    let content: String
    let pool: Int
    let weight: Int
    let isSelf: Bool

    init(
        id: Int64 = 0,
        progress: Int,
        mode: Int,
        fontSize: Int,
        color: UInt32,
        midHash: String = "",
        content: String,
        pool: Int = 0,
        weight: Int = 5,
        isSelf: Bool = false
    ) {
        self.id = id
        self.progress = progress
        self.mode = mode
        self.fontSize = fontSize
        self.color = color
        self.midHash = midHash
        self.content = content
        self.pool = pool
        self.weight = weight
        self.isSelf = isSelf
    }
}

private struct ProtoReader {
    enum DecodeError: Error { case invalidData }

    private let bytes: [UInt8]
    private var index = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func nextTag() throws -> (field: Int, wire: Int)? {
        guard index < bytes.count else { return nil }
        let key = try readVarint()
        guard key >= 8, key <= UInt32.max else { throw DecodeError.invalidData }
        return (Int(key >> 3), Int(key & 7))
    }

    mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if shift == 63, byte > 1 { throw DecodeError.invalidData }
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        throw DecodeError.invalidData
    }

    mutating func readInt32() throws -> Int {
        Int(Int32(truncatingIfNeeded: try readVarint()))
    }

    mutating func readBytes() throws -> [UInt8] {
        guard let count = Int(exactly: try readVarint()), count <= bytes.count - index else {
            throw DecodeError.invalidData
        }
        defer { index += count }
        return Array(bytes[index..<index + count])
    }

    mutating func skip(wire: Int) throws {
        switch wire {
        case 0:
            _ = try readVarint()
        case 1, 5:
            let count = wire == 1 ? 8 : 4
            guard count <= bytes.count - index else { throw DecodeError.invalidData }
            index += count
        case 2:
            _ = try readBytes()
        default:
            throw DecodeError.invalidData
        }
    }
}

enum DanmakuParser {
    static func parse(_ data: Data) throws -> [Danmaku] {
        var reader = ProtoReader([UInt8](data))
        var result: [Danmaku] = []

        while let tag = try reader.nextTag() {
            if tag.field == 1 {
                guard tag.wire == 2 else { throw ProtoReader.DecodeError.invalidData }
                if let item = try parseElement(reader.readBytes()) {
                    result.append(item)
                }
            } else {
                try reader.skip(wire: tag.wire)
            }
        }

        return result
    }

    private static func parseElement(_ bytes: [UInt8]) throws -> Danmaku? {
        var reader = ProtoReader(bytes)
        var id: Int64 = 0
        var progress = 0
        var mode = 1
        var fontSize = 25
        var color: UInt32 = 0
        var midHash = ""
        var content: String?
        var pool = 0
        var weight = 0

        while let tag = try reader.nextTag() {
            switch (tag.field, tag.wire) {
            case (1, 0):
                id = Int64(bitPattern: try reader.readVarint())
            case (2, 0):
                progress = try reader.readInt32()
            case (3, 0):
                mode = try reader.readInt32()
            case (4, 0):
                fontSize = try reader.readInt32()
            case (5, 0):
                color = UInt32(truncatingIfNeeded: try reader.readVarint())
            case (6, 2):
                midHash = String(decoding: try reader.readBytes(), as: UTF8.self)
            case (7, 2):
                content = String(decoding: try reader.readBytes(), as: UTF8.self)
            case (9, 0):
                weight = try reader.readInt32()
            case (11, 0):
                pool = try reader.readInt32()
            default:
                try reader.skip(wire: tag.wire)
            }
        }

        // Skip advanced scripted/BAS danmaku (mode >= 7) whose content is raw JSON/code.
        guard let content, progress >= 0, (1...6).contains(mode), !content.isEmpty else { return nil }
        return Danmaku(
            id: id,
            progress: progress,
            mode: mode,
            fontSize: fontSize,
            color: color,
            midHash: midHash,
            content: content,
            pool: pool,
            weight: weight
        )
    }
}

enum DanmakuLanePlanner {
    struct ActiveSlot: Sendable {
        let mode: Int
        let lane: Int
        let width: CGFloat
        let startTime: Double
        let duration: Double
        var span: Int = 1
    }

    static func laneHeight(fontLineHeight: CGFloat, extraSpacing: CGFloat = 8) -> CGFloat {
        ceil(fontLineHeight) + extraSpacing
    }

    static func laneSpan(imageHeight: CGFloat, laneHeight: CGFloat, isSelf: Bool) -> Int {
        let visibleHeight = isSelf ? imageHeight : imageHeight - 6
        return max(1, Int(ceil(visibleHeight / laneHeight)))
    }

    static func pickLane(
        mode: Int,
        width: CGFloat,
        startTime: Double,
        duration: Double,
        viewWidth: CGFloat,
        maxLanes: Int,
        active: [ActiveSlot],
        gap: CGFloat = 22,
        totalLanes: Int? = nil,
        preventOverlap: Bool = true,
        span: Int = 1,
        preferredLane: Int? = nil
    ) -> Int? {
        let total = totalLanes ?? maxLanes
        guard span > 0, span <= total, maxLanes > 0, viewWidth > 0, duration > 0 else { return nil }
        let isFixed = mode == 4 || mode == 5
        let cap = totalLanes.map { max(1, $0 / 2) } ?? maxLanes
        let limit = isFixed
            ? min(5, cap, maxLanes, total - span + 1)
            : min(total - span + 1, max(1, maxLanes - span + 1))

        let isReverse = mode == 6
        let newSpeed = (viewWidth + width) / CGFloat(duration)

        func isAvailable(_ lane: Int) -> Bool {
            let start = mode == 4 ? total - lane - span : lane
            let occupied = start..<(start + span)
            return !active.contains { slot in
                let otherStart = slot.mode == 4 ? total - slot.lane - slot.span : slot.lane
                guard occupied.overlaps(otherStart..<(otherStart + slot.span)) else { return false }
                if isFixed || slot.mode == 4 || slot.mode == 5 {
                    return preventOverlap || slot.mode == mode
                }
                guard slot.duration > 0 else { return false }
                let slotIsReverse = slot.mode == 6
                if slotIsReverse != isReverse { return true }
                let elapsed = max(0, startTime - slot.startTime)
                let activeSpeed = (viewWidth + slot.width) / CGFloat(slot.duration)
                let activeTrailingEdge = viewWidth - activeSpeed * CGFloat(elapsed) + slot.width
                if activeTrailingEdge > viewWidth - gap {
                    return true
                }
                if newSpeed > activeSpeed {
                    let remainingActiveTime = max(0, activeTrailingEdge) / activeSpeed
                    let timeToReachOppositeEdge = max(0, viewWidth - gap) / newSpeed
                    if timeToReachOppositeEdge < remainingActiveTime {
                        return true
                    }
                }
                return false
            }
        }
        if let preferredLane, (0..<limit).contains(preferredLane), isAvailable(preferredLane) {
            return preferredLane
        }
        if let lane = (0..<limit).first(where: isAvailable) { return lane }
        return preventOverlap ? nil : (active.count % limit)
    }
}
