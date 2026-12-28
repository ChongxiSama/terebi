import Foundation

extension BiliAPI {
    static func sendDanmaku(
        cid: Int64,
        bvid: String,
        message: String,
        progressMs: Int,
        mode: Int = 1,
        color: UInt32 = 0xFFFFFF,
        fontSize: Int = 25
    ) async throws {
        try await HTTPClient.shared.postVoid(
            "/x/v2/dm/post",
            form: [
                "type": "1",
                "oid": "\(cid)",
                "bvid": bvid,
                "msg": message,
                "progress": "\(max(0, progressMs))",
                "mode": "\(mode)",
                "color": "\(color)",
                "fontsize": "\(fontSize)",
                "pool": "0",
                "rnd": "\(Int(Date().timeIntervalSince1970 * 1_000_000))",
            ]
        )
    }

    static let danmakuSegmentLength: Double = 360

    static func danmakuSegmentCount(for duration: Double) -> Int {
        guard duration.isFinite, duration > 0 else { return 1 }
        return Int(min(60, max(1, ceil(duration / danmakuSegmentLength))))
    }

    static func danmakuSegment(cid: Int64, aid: Int64, index: Int) async throws -> [Danmaku] {
        let query = QueryEncoder.encode([
            "type": "1",
            "oid": "\(cid)",
            "pid": "\(aid)",
            "segment_index": "\(max(1, index))",
        ])
        let data = try await HTTPClient.shared.rawData(
            "/x/v2/dm/web/seg.so",
            query: query
        )
        return try DanmakuParser.parse(data)
    }

    static func danmaku(cid: Int64, aid: Int64, duration: Double) async throws -> [Danmaku] {
        let count = danmakuSegmentCount(for: duration)
        var results: [Int: [Danmaku]] = [:]
        var firstError: Error?
        let maxConcurrent = 4

        await withTaskGroup(of: (Int, Result<[Danmaku], Error>).self) { group in
            var next = 1

            func addTask(_ index: Int) {
                group.addTask {
                    do {
                        let parsed = try await danmakuSegment(cid: cid, aid: aid, index: index)
                        return (index, .success(parsed))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }

            while next <= count, next <= maxConcurrent {
                addTask(next)
                next += 1
            }

            while let (index, outcome) = await group.next() {
                switch outcome {
                case .success(let items):
                    results[index] = items
                case .failure(let error):
                    if firstError == nil { firstError = error }
                }
                if next <= count {
                    addTask(next)
                    next += 1
                }
            }
        }

        if results.isEmpty, let firstError {
            throw firstError
        }

        return (1...count)
            .compactMap { results[$0] }
            .flatMap { $0 }
    }
}
