import AVFoundation
import Foundation

struct QualityOption: Identifiable, Hashable, Sendable {
    let qn: Int
    let label: String

    var id: Int { qn }

    static func label(for qn: Int) -> String {
        switch qn {
        case 129: return "HDR Vivid"
        case 127: return "8K 超高清"
        case 126: return "杜比视界"
        case 125: return "HDR 真彩"
        case 120: return "4K 超清"
        case 116: return "1080P60"
        case 112: return "1080P+"
        case 100: return "智能修复"
        case 80: return "1080P 高清"
        case 74: return "720P60"
        case 64: return "720P 高清"
        case 32: return "480P 清晰"
        case 16: return "360P 流畅"
        default: return "\(qn)"
        }
    }
}
