import Foundation
import Observation
import UIKit

enum RecommendFeedMode: String, CaseIterable, Identifiable, Sendable {
    case web
    case app

    static var appAvailable: Bool { RequestSigningConfig.current.recommend != nil }

    static func resolved(_ raw: String, appAvailable: Bool = Self.appAvailable) -> Self {
        appAvailable && raw == Self.app.rawValue ? .app : .web
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .app: return "App 推荐流"
        case .web: return "网页推荐流"
        }
    }
}

enum VideoCDNService: String, CaseIterable, Identifiable, Sendable {
    case baseUrl
    case backupUrl
    case ali
    case aliov
    case cos
    case cosov
    case hw
    case hwov
    case bd
    case akamai
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .baseUrl: return "默认（baseUrl）"
        case .backupUrl: return "备用（backupUrl）"
        case .ali: return "阿里云（ali）"
        case .aliov: return "阿里云海外（aliov）"
        case .cos: return "腾讯云（cos）"
        case .cosov: return "腾讯云海外（cosov）"
        case .hw: return "华为云（hw）"
        case .hwov: return "华为云海外（hwov）"
        case .bd: return "百度云（bd）"
        case .akamai: return "Akamai（海外）"
        case .custom: return "自定义 CDN"
        }
    }

    var shortTitle: String {
        switch self {
        case .baseUrl: return "默认"
        case .backupUrl: return "备用"
        case .ali: return "阿里云"
        case .aliov: return "阿里云海外"
        case .cos: return "腾讯云"
        case .cosov: return "腾讯云海外"
        case .hw: return "华为云"
        case .hwov: return "华为云海外"
        case .bd: return "百度云"
        case .akamai: return "Akamai"
        case .custom: return "自定义"
        }
    }

    var mirrorHost: String? {
        switch self {
        case .baseUrl, .backupUrl, .custom: return nil
        case .ali: return "upos-sz-mirrorali.bilivideo.com"
        case .aliov: return "upos-sz-mirroraliov.bilivideo.com"
        case .cos: return "upos-sz-mirrorcos.bilivideo.com"
        case .cosov: return "upos-sz-mirrorcosov.bilivideo.com"
        case .hw: return "upos-sz-mirrorhw.bilivideo.com"
        case .hwov: return "upos-sz-mirrorhwov.bilivideo.com"
        case .bd: return "upos-sz-mirrorbd.bilivideo.com"
        case .akamai: return "upos-hz-mirrorakam.akamaized.net"
        }
    }

    static func resolved(_ raw: String) -> Self {
        Self(rawValue: raw) ?? .baseUrl
    }

    static func normalizedHost(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.lowercased().hasPrefix("https://") {
            value = String(value.dropFirst("https://".count))
        } else if value.lowercased().hasPrefix("http://") {
            value = String(value.dropFirst("http://".count))
        }
        while value.hasSuffix("/") {
            value.removeLast()
        }
        guard !value.isEmpty,
              !value.contains("/"),
              !value.contains("?"),
              !value.contains("#"),
              !value.contains("@"),
              !value.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = value
        return components.host
    }

    func targetHost(customHost: String) -> String? {
        if self == .custom {
            return Self.normalizedHost(customHost)
        }
        return mirrorHost
    }

    static func canRewriteToMirror(_ url: URL) -> Bool {
        guard url.path.contains("/upgcxcode/"),
              let host = url.host?.lowercased(),
              !host.contains("mcdn"),
              !host.contains("szbdyd.com"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        if let os = components.queryItems?.first(where: { $0.name.lowercased() == "os" })?.value?.lowercased(),
           os != "upos" {
            return false
        }
        return true
    }

    func rewrite(_ url: URL, customHost: String = "") -> URL {
        guard let host = targetHost(customHost: customHost),
              Self.canRewriteToMirror(url),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        let currentHostMatches = url.host?.lowercased() == host.lowercased()
        if currentHostMatches && components.scheme?.lowercased() == "https" && components.port == nil {
            return url
        }
        components.scheme = "https"
        components.host = host
        components.port = nil
        return components.url ?? url
    }

    static func probeLatency(host: String) async -> Int? {
        guard let normalized = normalizedHost(host) else { return nil }
        guard let url = URL(string: "https://\(normalized)/") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4.0)
        request.httpMethod = "HEAD"
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 4.0
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let start = ContinuousClock.now
        do {
            let (_, response) = try await session.data(for: request)
            guard response is HTTPURLResponse else { return nil }
            let elapsed = start.duration(to: .now)
            let ms = Double(elapsed.components.seconds) * 1000.0
                + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
            return max(1, Int(ms.rounded()))
        } catch {
            return nil
        }
    }
}

struct PreferredQualityOption: Identifiable, Hashable, Sendable {
    let qn: Int
    let title: String
    let shortTitle: String
    let subtitle: String?
    let isHighSpec: Bool

    var id: Int { qn }

    static let standardOptions: [PreferredQualityOption] = [
        .init(qn: 0, title: "自动（账号最高）", shortTitle: "自动", subtitle: "优先选择当前账号可用的最高画质", isHighSpec: false),
        .init(qn: 116, title: "1080P60", shortTitle: "1080P60", subtitle: "高帧率 · 需大会员", isHighSpec: false),
        .init(qn: 112, title: "1080P+", shortTitle: "1080P+", subtitle: "高码率 · 需大会员", isHighSpec: false),
        .init(qn: 80, title: "1080P 高清", shortTitle: "1080P", subtitle: "登录后可用", isHighSpec: false),
        .init(qn: 74, title: "720P60", shortTitle: "720P60", subtitle: "高帧率", isHighSpec: false),
        .init(qn: 64, title: "720P 高清", shortTitle: "720P", subtitle: nil, isHighSpec: false),
        .init(qn: 32, title: "480P 清晰", shortTitle: "480P", subtitle: nil, isHighSpec: false),
        .init(qn: 16, title: "360P 流畅", shortTitle: "360P", subtitle: "省流量", isHighSpec: false),
    ]

    static let highSpecOptions: [PreferredQualityOption] = [
        .init(qn: 129, title: "HDR Vivid", shortTitle: "HDR Vivid", subtitle: "需大会员及片源支持", isHighSpec: true),
        .init(qn: 127, title: "8K 超高清", shortTitle: "8K", subtitle: "需大会员及片源支持", isHighSpec: true),
        .init(qn: 126, title: "杜比视界", shortTitle: "杜比视界", subtitle: "需大会员及设备支持", isHighSpec: true),
        .init(qn: 125, title: "HDR 真彩", shortTitle: "HDR 真彩", subtitle: "需大会员及设备支持", isHighSpec: true),
        .init(qn: 120, title: "4K 超清", shortTitle: "4K", subtitle: "需大会员及片源支持", isHighSpec: true),
    ]

    static let allOptions: [PreferredQualityOption] = standardOptions + highSpecOptions

    static func option(for qn: Int) -> PreferredQualityOption {
        allOptions.first { $0.qn == qn } ?? standardOptions[0]
    }
}

enum DanmakuStrokeStyle: String, CaseIterable, Identifiable, Sendable, Equatable {
    case outline
    case heavy
    case shadow
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .outline: return "标准描边"
        case .heavy: return "重墨描边"
        case .shadow: return "柔和阴影"
        case .none: return "无描边"
        }
    }

    var shortTitle: String {
        switch self {
        case .outline: return "标准"
        case .heavy: return "重墨"
        case .shadow: return "阴影"
        case .none: return "无"
        }
    }
}

enum DanmakuFontWeight: String, CaseIterable, Identifiable, Sendable, Equatable {
    case regular
    case medium
    case semibold
    case bold

    var id: String { rawValue }

    var title: String {
        switch self {
        case .regular: return "常规"
        case .medium: return "中粗"
        case .semibold: return "半粗"
        case .bold: return "粗体"
        }
    }

    var uiWeight: UIFont.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }
}

enum DanmakuLineSpacing: String, CaseIterable, Identifiable, Sendable, Equatable {
    case compact
    case standard
    case relaxed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: return "紧凑"
        case .standard: return "标准"
        case .relaxed: return "宽松"
        }
    }

    var extraPoints: CGFloat {
        switch self {
        case .compact: return 4
        case .standard: return 8
        case .relaxed: return 14
        }
    }
}

struct DanmakuStyle: Sendable, Equatable {
    var opacity: Double = 0.88
    var fontScale: Double = 1.0
    var speedScale: Double = 1.0
    var area: Double = 0.75
    var strokeStyle: DanmakuStrokeStyle = .outline
    var fontWeight: DanmakuFontWeight = .semibold
    var lineSpacing: DanmakuLineSpacing = .standard
    var showScroll: Bool = true
    var showTop: Bool = true
    var showBottom: Bool = true
    var showColor: Bool = true
    var preventSubtitleOverlap: Bool = true
    var preventOverlap: Bool = true
    var followPlaybackRate: Bool = true
    var mergeDuplicates: Bool = true
    var minWeight: Int = 0
    var blockWords: [String] = []
}

@MainActor
@Observable
final class DanmakuSettingsStore {
    static let shared = DanmakuSettingsStore()

    var opacity: Double { didSet { handleContinuousChange() } }
    var fontScale: Double { didSet { handleContinuousChange() } }
    var speedScale: Double { didSet { handleContinuousChange() } }
    var area: Double { didSet { handleDiscreteChange(area, forKey: PlayerSettings.danmakuAreaKey) } }
    var strokeStyle: DanmakuStrokeStyle { didSet { handleDiscreteChange(strokeStyle.rawValue, forKey: PlayerSettings.danmakuStrokeStyleKey) } }
    var fontWeight: DanmakuFontWeight { didSet { handleDiscreteChange(fontWeight.rawValue, forKey: PlayerSettings.danmakuFontWeightKey) } }
    var lineSpacing: DanmakuLineSpacing { didSet { handleDiscreteChange(lineSpacing.rawValue, forKey: PlayerSettings.danmakuLineSpacingKey) } }
    var showScroll: Bool { didSet { handleDiscreteChange(showScroll, forKey: PlayerSettings.danmakuShowScrollKey) } }
    var showTop: Bool { didSet { handleDiscreteChange(showTop, forKey: PlayerSettings.danmakuShowTopKey) } }
    var showBottom: Bool { didSet { handleDiscreteChange(showBottom, forKey: PlayerSettings.danmakuShowBottomKey) } }
    var showColor: Bool { didSet { handleDiscreteChange(showColor, forKey: PlayerSettings.danmakuShowColorKey) } }
    var preventSubtitleOverlap: Bool { didSet { handleDiscreteChange(preventSubtitleOverlap, forKey: PlayerSettings.danmakuPreventSubtitleKey) } }
    var preventOverlap: Bool { didSet { handleDiscreteChange(preventOverlap, forKey: PlayerSettings.danmakuPreventOverlapKey) } }
    var followPlaybackRate: Bool { didSet { handleDiscreteChange(followPlaybackRate, forKey: PlayerSettings.danmakuFollowRateKey) } }
    var mergeDuplicates: Bool { didSet { handleDiscreteChange(mergeDuplicates, forKey: PlayerSettings.danmakuMergeDuplicatesKey) } }
    var minWeight: Int { didSet { handleContinuousChange() } }
    private(set) var blockWords: [String] { didSet { handleDiscreteChange(blockWords, forKey: PlayerSettings.danmakuBlockWordsListKey) } }

    private(set) var style: DanmakuStyle = DanmakuStyle()

    @ObservationIgnored private var isBatchUpdating = false
    @ObservationIgnored private var debouncedPersistTask: Task<Void, Never>?

    var minWeightDouble: Double {
        get { Double(minWeight) }
        set { minWeight = min(max(Int(newValue.rounded()), 0), 10) }
    }

    private init() {
        let d = UserDefaults.standard
        let rawOpacity = d.object(forKey: PlayerSettings.danmakuOpacityKey) as? Double ?? 0.88
        let rawFont = d.object(forKey: PlayerSettings.danmakuFontScaleKey) as? Double ?? 1.0
        let rawSpeed = d.object(forKey: PlayerSettings.danmakuSpeedKey) as? Double ?? 1.0
        let rawArea = d.object(forKey: PlayerSettings.danmakuAreaKey) as? Double ?? 0.75

        isBatchUpdating = true
        opacity = rawOpacity.isFinite ? min(max(rawOpacity, 0.1), 1.0) : 0.88
        fontScale = rawFont.isFinite ? min(max(rawFont, 0.6), 1.6) : 1.0
        speedScale = rawSpeed.isFinite ? min(max(rawSpeed, 0.5), 2.0) : 1.0
        area = rawArea.isFinite ? min(max(rawArea, 0.25), 1.0) : 0.75
        strokeStyle = DanmakuStrokeStyle(rawValue: d.string(forKey: PlayerSettings.danmakuStrokeStyleKey) ?? "") ?? .outline
        fontWeight = DanmakuFontWeight(rawValue: d.string(forKey: PlayerSettings.danmakuFontWeightKey) ?? "") ?? .semibold
        lineSpacing = DanmakuLineSpacing(rawValue: d.string(forKey: PlayerSettings.danmakuLineSpacingKey) ?? "") ?? .standard
        showScroll = d.object(forKey: PlayerSettings.danmakuShowScrollKey) as? Bool ?? true
        showTop = d.object(forKey: PlayerSettings.danmakuShowTopKey) as? Bool ?? true
        showBottom = d.object(forKey: PlayerSettings.danmakuShowBottomKey) as? Bool ?? true
        showColor = d.object(forKey: PlayerSettings.danmakuShowColorKey) as? Bool ?? true
        preventSubtitleOverlap = d.object(forKey: PlayerSettings.danmakuPreventSubtitleKey) as? Bool ?? true
        preventOverlap = d.object(forKey: PlayerSettings.danmakuPreventOverlapKey) as? Bool ?? true
        followPlaybackRate = d.object(forKey: PlayerSettings.danmakuFollowRateKey) as? Bool ?? true
        mergeDuplicates = d.object(forKey: PlayerSettings.danmakuMergeDuplicatesKey) as? Bool ?? true
        minWeight = min(max(d.integer(forKey: PlayerSettings.danmakuMinWeightKey), 0), 10)

        if let savedList = d.stringArray(forKey: PlayerSettings.danmakuBlockWordsListKey) {
            blockWords = Self.normalizeWords(savedList)
        } else {
            // Migrate legacy comma-separated block words string into an array.
            let legacy = d.string(forKey: PlayerSettings.danmakuBlockWordsKey) ?? ""
            let split = legacy
                .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" })
                .map(String.init)
            let migrated = Self.normalizeWords(split)
            blockWords = migrated
            if !migrated.isEmpty {
                d.set(migrated, forKey: PlayerSettings.danmakuBlockWordsListKey)
                d.removeObject(forKey: PlayerSettings.danmakuBlockWordsKey)
            }
        }
        isBatchUpdating = false
        rebuildStyle()
    }

    @discardableResult
    func addBlockWord(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard !blockWords.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return false }
        blockWords.append(trimmed)
        return true
    }

    func removeBlockWord(_ word: String) {
        blockWords.removeAll { $0 == word }
    }

    func removeBlockWords(at offsets: IndexSet) {
        var updated = blockWords
        for index in offsets.sorted(by: >) where updated.indices.contains(index) {
            updated.remove(at: index)
        }
        blockWords = updated
    }

    func clearBlockWords() {
        blockWords = []
    }

    func resetToDefaults() {
        debouncedPersistTask?.cancel()
        debouncedPersistTask = nil
        isBatchUpdating = true
        opacity = 0.88
        fontScale = 1.0
        speedScale = 1.0
        area = 0.75
        strokeStyle = .outline
        fontWeight = .semibold
        lineSpacing = .standard
        showScroll = true
        showTop = true
        showBottom = true
        showColor = true
        preventSubtitleOverlap = true
        preventOverlap = true
        followPlaybackRate = true
        mergeDuplicates = true
        minWeight = 0
        blockWords = []
        isBatchUpdating = false

        persistAll()
        rebuildStyle()
    }

    private func handleContinuousChange() {
        guard !isBatchUpdating else { return }
        rebuildStyle()
        scheduleContinuousPersist()
    }

    private func handleDiscreteChange(_ value: Any, forKey key: String) {
        guard !isBatchUpdating else { return }
        UserDefaults.standard.set(value, forKey: key)
        rebuildStyle()
    }

    private func scheduleContinuousPersist() {
        debouncedPersistTask?.cancel()
        debouncedPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            let d = UserDefaults.standard
            d.set(self.opacity, forKey: PlayerSettings.danmakuOpacityKey)
            d.set(self.fontScale, forKey: PlayerSettings.danmakuFontScaleKey)
            d.set(self.speedScale, forKey: PlayerSettings.danmakuSpeedKey)
            d.set(self.minWeight, forKey: PlayerSettings.danmakuMinWeightKey)
        }
    }

    private func persistAll() {
        let d = UserDefaults.standard
        d.set(opacity, forKey: PlayerSettings.danmakuOpacityKey)
        d.set(fontScale, forKey: PlayerSettings.danmakuFontScaleKey)
        d.set(speedScale, forKey: PlayerSettings.danmakuSpeedKey)
        d.set(area, forKey: PlayerSettings.danmakuAreaKey)
        d.set(strokeStyle.rawValue, forKey: PlayerSettings.danmakuStrokeStyleKey)
        d.set(fontWeight.rawValue, forKey: PlayerSettings.danmakuFontWeightKey)
        d.set(lineSpacing.rawValue, forKey: PlayerSettings.danmakuLineSpacingKey)
        d.set(showScroll, forKey: PlayerSettings.danmakuShowScrollKey)
        d.set(showTop, forKey: PlayerSettings.danmakuShowTopKey)
        d.set(showBottom, forKey: PlayerSettings.danmakuShowBottomKey)
        d.set(showColor, forKey: PlayerSettings.danmakuShowColorKey)
        d.set(preventSubtitleOverlap, forKey: PlayerSettings.danmakuPreventSubtitleKey)
        d.set(preventOverlap, forKey: PlayerSettings.danmakuPreventOverlapKey)
        d.set(followPlaybackRate, forKey: PlayerSettings.danmakuFollowRateKey)
        d.set(mergeDuplicates, forKey: PlayerSettings.danmakuMergeDuplicatesKey)
        d.set(minWeight, forKey: PlayerSettings.danmakuMinWeightKey)
        d.set(blockWords, forKey: PlayerSettings.danmakuBlockWordsListKey)
        d.removeObject(forKey: PlayerSettings.danmakuBlockWordsKey)
    }

    private static func normalizeWords(_ rawWords: [String]) -> [String] {
        var result: [String] = []
        for item in rawWords {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if !result.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                result.append(trimmed)
            }
        }
        return result
    }

    private func rebuildStyle() {
        style = DanmakuStyle(
            opacity: min(max(opacity.isFinite ? opacity : 0.88, 0.1), 1.0),
            fontScale: min(max(fontScale.isFinite ? fontScale : 1.0, 0.6), 1.6),
            speedScale: min(max(speedScale.isFinite ? speedScale : 1.0, 0.5), 2.0),
            area: min(max(area.isFinite ? area : 0.75, 0.25), 1.0),
            strokeStyle: strokeStyle,
            fontWeight: fontWeight,
            lineSpacing: lineSpacing,
            showScroll: showScroll,
            showTop: showTop,
            showBottom: showBottom,
            showColor: showColor,
            preventSubtitleOverlap: preventSubtitleOverlap,
            preventOverlap: preventOverlap,
            followPlaybackRate: followPlaybackRate,
            mergeDuplicates: mergeDuplicates,
            minWeight: min(max(minWeight, 0), 10),
            blockWords: blockWords
        )
    }
}

enum PlayerSettings {
    static let qnKey = "player.preferredQn"
    static let maxQn = 129
    static let cdnServiceKey = "player.cdnService"
    static let customCDNHostKey = "player.customCDNHost"
    static let cacheLimitMBKey = "storage.cacheLimitMB"
    static let defaultCacheLimitMB = 512
    static let cacheLimitOptionsMB: [Int] = [128, 256, 512, 1024, 2048]

    static let danmakuEnabledKey = "player.danmakuEnabled"
    static let danmakuOpacityKey = "danmaku.opacity"
    static let danmakuFontScaleKey = "danmaku.fontScale"
    static let danmakuSpeedKey = "danmaku.speed"
    static let danmakuAreaKey = "danmaku.area"
    static let danmakuStrokeStyleKey = "danmaku.strokeStyle"
    static let danmakuFontWeightKey = "danmaku.fontWeight"
    static let danmakuLineSpacingKey = "danmaku.lineSpacing"
    static let danmakuShowScrollKey = "danmaku.showScroll"
    static let danmakuShowTopKey = "danmaku.showTop"
    static let danmakuShowBottomKey = "danmaku.showBottom"
    static let danmakuShowColorKey = "danmaku.showColor"
    static let danmakuPreventSubtitleKey = "danmaku.preventSubtitleOverlap"
    static let danmakuPreventOverlapKey = "danmaku.preventOverlap"
    static let danmakuFollowRateKey = "danmaku.followPlaybackRate"
    static let danmakuMergeDuplicatesKey = "danmaku.mergeDuplicates"
    static let danmakuMinWeightKey = "danmaku.minWeight"
    static let danmakuBlockWordsKey = "danmaku.blockWords"
    static let danmakuBlockWordsListKey = "danmaku.blockWordsList"
    static let autoNextKey = "player.autoNextPage"
    static let sponsorBlockKey = "player.sponsorBlockWithBV"
    static let backgroundPlaybackKey = "player.backgroundPlayback"
    static let cloudHistorySyncKey = "history.cloudSync"
    static let recommendFeedModeKey = "home.recommendFeedMode"
    static let incognitoModeKey = "privacy.incognitoMode"
    static let defaultPlaybackRateKey = "player.defaultPlaybackRate"
    static let rememberPlaybackRateKey = "player.rememberPlaybackRate"
    static let endOfPlaybackModeKey = "player.endOfPlaybackMode"
    static let filterCommerceDynamicsKey = "dynamics.filterCommerce"

    static var cdnService: VideoCDNService {
        let raw = UserDefaults.standard.string(forKey: cdnServiceKey) ?? VideoCDNService.baseUrl.rawValue
        return VideoCDNService.resolved(raw)
    }

    static var customCDNHost: String {
        UserDefaults.standard.string(forKey: customCDNHostKey) ?? ""
    }

    static var cacheLimitMB: Int {
        let value = UserDefaults.standard.object(forKey: cacheLimitMBKey) as? Int ?? defaultCacheLimitMB
        return cacheLimitOptionsMB.contains(value) ? value : defaultCacheLimitMB
    }

    static func applyURLCacheLimit(limitMB: Int = cacheLimitMB) {
        let clamped = cacheLimitOptionsMB.contains(limitMB) ? limitMB : defaultCacheLimitMB
        let memoryBytes = 64 * 1024 * 1024
        let diskBytes = clamped * 1024 * 1024
        URLCache.shared.memoryCapacity = memoryBytes
        URLCache.shared.diskCapacity = diskBytes
    }

    static var recommendFeedMode: RecommendFeedMode {
        let raw = UserDefaults.standard.string(forKey: recommendFeedModeKey) ?? RecommendFeedMode.web.rawValue
        return RecommendFeedMode.resolved(raw)
    }

    static var isIncognitoMode: Bool {
        UserDefaults.standard.object(forKey: incognitoModeKey) as? Bool ?? false
    }

    static var defaultPlaybackRate: Float {
        let rawObject = UserDefaults.standard.object(forKey: defaultPlaybackRateKey)
        let rate: Float
        if let floatValue = rawObject as? Float {
            rate = floatValue
        } else if let doubleValue = rawObject as? Double {
            rate = Float(doubleValue)
        } else {
            return 1.0
        }
        guard rate.isFinite, rate > 0 else { return 1.0 }
        return min(max(rate, 0.25), 4.0)
    }

    static var rememberPlaybackRate: Bool {
        UserDefaults.standard.object(forKey: rememberPlaybackRateKey) as? Bool ?? false
    }

    static var endOfPlaybackMode: EndOfPlaybackMode {
        if let raw = UserDefaults.standard.string(forKey: endOfPlaybackModeKey),
           let mode = EndOfPlaybackMode(rawValue: raw) {
            return mode
        }
        return autoNextPage ? .autoNext : .pause
    }

    static var filterCommerceDynamics: Bool {
        UserDefaults.standard.object(forKey: filterCommerceDynamicsKey) as? Bool ?? false
    }

    static var preferredQn: Int {
        UserDefaults.standard.integer(forKey: qnKey)
    }

    static var danmakuEnabled: Bool {
        UserDefaults.standard.object(forKey: danmakuEnabledKey) as? Bool ?? true
    }

    static var autoNextPage: Bool {
        UserDefaults.standard.object(forKey: autoNextKey) as? Bool ?? true
    }

    static var sponsorBlockEnabled: Bool {
        UserDefaults.standard.object(forKey: sponsorBlockKey) as? Bool ?? false
    }

    static func allowsSponsorBlockLookup(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: sponsorBlockKey) as? Bool == true && !defaults.bool(forKey: incognitoModeKey)
    }

    static var backgroundPlaybackEnabled: Bool {
        UserDefaults.standard.object(forKey: backgroundPlaybackKey) as? Bool ?? true
    }

    static var cloudHistorySyncEnabled: Bool {
        UserDefaults.standard.object(forKey: cloudHistorySyncKey) as? Bool ?? true
    }

    @MainActor
    static var danmakuStyle: DanmakuStyle {
        DanmakuSettingsStore.shared.style
    }
}
