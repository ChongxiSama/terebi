import Foundation

struct PlayURL: Decodable, Sendable {
    let quality: Int?
    let acceptQuality: [Int]?
    let acceptDescription: [String]?
    let supportFormats: [SupportFormat]?
    var dash: DASHEntity?
    let durl: [DURLSegment]?
    let clipInfoList: [ClipInfoDTO]?
    let isPreview: Int?

    enum CodingKeys: String, CodingKey {
        case quality
        case acceptQuality = "accept_quality"
        case acceptDescription = "accept_description"
        case supportFormats = "support_formats"
        case dash
        case durl
        case clipInfoList = "clip_info_list"
        case isPreview = "is_preview"
    }

    struct SupportFormat: Decodable, Sendable {
        let quality: Int?
        let newDescription: String?
        let displayDesc: String?

        enum CodingKeys: String, CodingKey {
            case quality
            case newDescription = "new_description"
            case displayDesc = "display_desc"
        }
    }
}

struct ClipInfoDTO: Decodable, Sendable {
    let start: Double?
    let end: Double?
    let clipType: String?
    let toastText: String?

    enum CodingKeys: String, CodingKey {
        case start
        case end
        case clipType
        case toastText
    }
}

struct DASHEntity: Decodable, Sendable {
    let duration: Double?
    var video: [DASHStream]
    let audio: [DASHStream]?
    let dolby: DolbyAudioDTO?
    let flac: FlacAudioDTO?
}

struct DolbyAudioDTO: Decodable, Sendable {
    let type: Int?
    let audio: [DASHStream]?
}

struct FlacAudioDTO: Decodable, Sendable {
    let display: Bool?
    let audio: DASHStream?
}

struct DASHStream: Decodable, Sendable {
    let id: Int
    let baseURL: String
    let backupURL: [String]?
    let bandwidth: Int?
    let codecid: Int?
    let width: Int?
    let height: Int?
    let codecs: String?
    let frameRate: Double?

    enum CodingKeys: String, CodingKey {
        case id
        case baseURL = "baseUrl"
        case baseURLSnake = "base_url"
        case backupURL = "backupUrl"
        case backupURLSnake = "backup_url"
        case bandwidth
        case codecid
        case width
        case height
        case codecs
        case frameRate
        case frameRateSnake = "frame_rate"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL)
            ?? container.decode(String.self, forKey: .baseURLSnake)
        backupURL = try container.decodeIfPresent([String].self, forKey: .backupURL)
            ?? container.decodeIfPresent([String].self, forKey: .backupURLSnake)
        bandwidth = try container.decodeIfPresent(Int.self, forKey: .bandwidth)
        codecid = try container.decodeIfPresent(Int.self, forKey: .codecid)
        width = try container.decodeIfPresent(Int.self, forKey: .width)
        height = try container.decodeIfPresent(Int.self, forKey: .height)
        codecs = try container.decodeIfPresent(String.self, forKey: .codecs)
        frameRate = Self.decodeRate(container, key: .frameRate) ?? Self.decodeRate(container, key: .frameRateSnake)
    }

    private static func decodeRate(_ container: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> Double? {
        if let value = try? container.decode(Double.self, forKey: key) {
            return validFrameRate(value)
        }
        guard let raw = try? container.decode(String.self, forKey: key), raw.utf8.count <= 48 else { return nil }
        let fields = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count <= 2, let first = fields.first, let numerator = Double(first) else { return nil }
        if fields.count == 1 { return validFrameRate(numerator) }
        guard let denominator = Double(fields[1]), denominator.isFinite, denominator > 0 else { return nil }
        return validFrameRate(numerator / denominator)
    }

    static func validFrameRate(_ value: Double) -> Double? {
        value.isFinite && (0.001...1000).contains(value) ? value : nil
    }
}

struct DURLSegment: Decodable, Sendable {
    let order: Int?
    let length: Int?
    let url: String?
    let backupURL: [String]?

    enum CodingKeys: String, CodingKey {
        case order
        case length
        case url
        case backupURL = "backup_url"
    }
}
