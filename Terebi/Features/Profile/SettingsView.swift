import SwiftUI

struct SettingsView: View {
    var hidesTabBar: Bool = true
    @AppStorage(PlayerSettings.recommendFeedModeKey) private var recommendFeedModeRaw = RecommendFeedMode.web.rawValue
    @AppStorage(PlayerSettings.qnKey) private var preferredQn = 0
    @AppStorage(PlayerSettings.cdnServiceKey) private var cdnServiceRaw = VideoCDNService.baseUrl.rawValue
    @AppStorage(PlayerSettings.danmakuEnabledKey) private var danmakuEnabled = true
    @AppStorage(PlayerSettings.incognitoModeKey) private var isIncognitoMode = false
    @State private var danmakuStore = DanmakuSettingsStore.shared
    @State private var themeStore = ThemeStore.shared
    @State private var cacheDescription = "计算中…"

    private var feedModeTitle: String {
        RecommendFeedMode.resolved(recommendFeedModeRaw).title
    }

    private var networkSummary: String {
        VideoCDNService.resolved(cdnServiceRaw).shortTitle
    }

    private var danmakuSummary: String {
        guard danmakuEnabled else { return "已关闭" }
        let opacity = Int((danmakuStore.opacity * 100).rounded())
        let count = danmakuStore.blockWords.count
        return count > 0 ? "\(opacity)% · 屏蔽 \(count) 词" : "已开启 · \(opacity)%"
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    ThemeSettingsView(hidesTabBar: hidesTabBar)
                } label: {
                    SettingsEntryRow(
                        title: "外观",
                        summary: themeStore.selected.title,
                        systemImage: "paintpalette.fill",
                        tint: themeStore.color
                    )
                }

                NavigationLink {
                    PlaybackSettingsView(hidesTabBar: hidesTabBar)
                } label: {
                    SettingsEntryRow(
                        title: "播放",
                        summary: PreferredQualityOption.option(for: preferredQn).shortTitle,
                        systemImage: "play.fill",
                        tint: .orange
                    )
                }

                NavigationLink {
                    DanmakuSettingsPage(hidesTabBar: hidesTabBar)
                } label: {
                    SettingsEntryRow(
                        title: "弹幕",
                        summary: danmakuSummary,
                        systemImage: "captions.bubble.fill",
                        tint: .blue
                    )
                }
            }

            Section {
                NavigationLink {
                    GeneralSettingsView(hidesTabBar: hidesTabBar)
                } label: {
                    SettingsEntryRow(
                        title: "首页与过滤",
                        summary: isIncognitoMode ? "无痕 · \(feedModeTitle)" : feedModeTitle,
                        systemImage: "rectangle.grid.2x2.fill",
                        tint: .green
                    )
                }
            }

            Section {
                NavigationLink {
                    NetworkSettingsView(hidesTabBar: hidesTabBar)
                } label: {
                    SettingsEntryRow(
                        title: "网络与线路",
                        summary: networkSummary,
                        systemImage: "network",
                        tint: .teal
                    )
                }

                NavigationLink {
                    StorageSettingsView(hidesTabBar: hidesTabBar)
                } label: {
                    SettingsEntryRow(
                        title: "存储与缓存",
                        summary: cacheDescription,
                        systemImage: "internaldrive.fill",
                        tint: .indigo
                    )
                }
            }

            Section {
                NavigationLink {
                    AboutSettingsView(hidesTabBar: hidesTabBar)
                } label: {
                    SettingsEntryRow(
                        title: "关于",
                        summary: appVersion,
                        systemImage: "info.circle.fill",
                        tint: .gray
                    )
                }
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .onAppear {
            updateCacheDescription()
        }
    }

    private func updateCacheDescription() {
        let bytes = URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage
        cacheDescription = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

private struct SettingsEntryRow: View {
    let title: String
    let summary: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            Text(title)
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            Text(summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

private struct ThemeSettingsView: View {
    let hidesTabBar: Bool
    @State private var themeStore = ThemeStore.shared

    var body: some View {
        Form {
            Section {
                ForEach(AppTheme.allCases) { theme in
                    Button {
                        themeStore.selected = theme
                    } label: {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(theme.color)
                                .frame(width: 22, height: 22)
                                .overlay {
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                                }
                            Text(theme.title)
                                .foregroundStyle(.primary)
                            Spacer()
                            if themeStore.selected == theme {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(theme.color)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("主题色")
            } footer: {
                Text("切换后立即生效，覆盖按钮、标签、高亮和播放器等界面强调色。")
            }
        }
        .navigationTitle("外观")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .sensoryFeedback(.selection, trigger: themeStore.selected)
    }
}

private struct NetworkSettingsView: View {
    let hidesTabBar: Bool
    @AppStorage(PlayerSettings.cdnServiceKey) private var cdnServiceRaw = VideoCDNService.baseUrl.rawValue

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    CDNServicePickerView(
                        selectedRaw: $cdnServiceRaw,
                        hidesTabBar: hidesTabBar
                    )
                } label: {
                    LabeledContent("CDN 线路", value: VideoCDNService.resolved(cdnServiceRaw).shortTitle)
                }
            } header: {
                Text("视频流线路")
            } footer: {
                Text("切换 CDN 线路会在下次播放或切换清晰度时生效，优先使用所选线路并在失败时自动回退。")
            }
        }
        .navigationTitle("网络与线路")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
    }
}

private struct PlaybackSettingsView: View {
    let hidesTabBar: Bool
    @AppStorage(PlayerSettings.qnKey) private var preferredQn = 0
    @AppStorage(PlayerSettings.danmakuEnabledKey) private var danmakuEnabled = true
    @AppStorage(PlayerSettings.endOfPlaybackModeKey) private var endOfPlaybackModeRaw = EndOfPlaybackMode.autoNext.rawValue
    @AppStorage(PlayerSettings.rememberPlaybackRateKey) private var rememberPlaybackRate = false
    @AppStorage(PlayerSettings.defaultPlaybackRateKey) private var defaultPlaybackRate = 1.0
    @AppStorage(PlayerSettings.sponsorBlockKey) private var sponsorBlockEnabled = false
    @AppStorage(PlayerSettings.backgroundPlaybackKey) private var backgroundPlaybackEnabled = true
    @AppStorage(PlayerSettings.cloudHistorySyncKey) private var cloudHistorySync = true

    private static let rateOptions: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    private var endModeBinding: Binding<EndOfPlaybackMode> {
        Binding(
            get: { EndOfPlaybackMode(rawValue: endOfPlaybackModeRaw) ?? .autoNext },
            set: { newValue in
                endOfPlaybackModeRaw = newValue.rawValue
                UserDefaults.standard.set(newValue != .pause, forKey: PlayerSettings.autoNextKey)
            }
        )
    }

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    PreferredQualityPickerView(
                        selectedQn: $preferredQn,
                        hidesTabBar: hidesTabBar
                    )
                } label: {
                    LabeledContent("默认清晰度", value: PreferredQualityOption.option(for: preferredQn).title)
                }
            } header: {
                Text("画质")
            } footer: {
                Text("自动会请求账号可用的最高清晰度；实际清晰度受账号权限、设备解码能力和视频片源限制。")
            }

            Section("播放行为") {
                Picker("播完行为", selection: endModeBinding) {
                    ForEach(EndOfPlaybackMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Toggle("记住上次播放倍速", isOn: $rememberPlaybackRate)

                Picker("默认播放倍速", selection: $defaultPlaybackRate) {
                    ForEach(Self.rateOptions, id: \.self) { rate in
                        Text(rate == 1.0 ? "1.0×（正常）" : String(format: "%.2g×", rate)).tag(rate)
                    }
                }

                Toggle("默认开启弹幕", isOn: $danmakuEnabled)
                Toggle("后台与锁屏继续播放", isOn: $backgroundPlaybackEnabled)
                Toggle("同步观看进度到账号", isOn: $cloudHistorySync)
            }

            Section {
                Toggle("自动跳过片头、片尾和赞助片段", isOn: $sponsorBlockEnabled)
            } footer: {
                Text("开启后会将所播视频的 BV 号发送给第三方服务 bsbsb.top 查询片段。无痕模式下仅自动跳过 B 站标记的片段。关闭后不再查询或自动跳过，仍显示 B 站的片段标记。")
            }
        }
        .navigationTitle("播放设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
    }
}

private enum CDNProbeResult: Equatable {
    case testing
    case latency(Int)
    case failed
}

private struct CDNServicePickerView: View {
    @Binding var selectedRaw: String
    let hidesTabBar: Bool
    @AppStorage(PlayerSettings.customCDNHostKey) private var customCDNHost = ""
    @State private var probeResults: [VideoCDNService: CDNProbeResult] = [:]
    @State private var isProbing = false
    @State private var probeTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    private var selected: VideoCDNService {
        VideoCDNService.resolved(selectedRaw)
    }

    private var fastestService: VideoCDNService? {
        probeResults.compactMap { service, result -> (VideoCDNService, Int)? in
            guard case .latency(let ms) = result else { return nil }
            return (service, ms)
        }
        .min { $0.1 < $1.1 }?
        .0
    }

    var body: some View {
        Form {
            Section {
                ForEach(VideoCDNService.allCases) { service in
                    Button {
                        selectedRaw = service.rawValue
                        if service != .custom {
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(service.title)
                                        .foregroundStyle(.primary)
                                    if fastestService == service {
                                        Text("最快")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.14), in: Capsule())
                                    }
                                }
                                if let host = service.targetHost(customHost: customCDNHost) {
                                    Text(host)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            probeBadge(for: service)
                            if selected == service {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.biliPink)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("选择播放线路")
            } footer: {
                Text("仅对 /upgcxcode/ 点播流替换镜像域名；若所选线路失败，会自动回退到原始地址和备用地址。测速基于 HEAD 响应延迟，仅供参考。")
            }

            if selected == .custom {
                Section {
                    TextField("例如：upos-sz-mirrorcos.bilivideo.com", text: $customCDNHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("自定义镜像域名")
                } footer: {
                    if !customCDNHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       VideoCDNService.normalizedHost(customCDNHost) == nil {
                        Text("请输入合法的域名（不要包含路径、查询参数或空格）。")
                            .foregroundStyle(.red)
                    } else {
                        Text("仅填写域名即可；留空或无效时保持原始线路。")
                    }
                }
            }
        }
        .navigationTitle("CDN 线路")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    startProbe()
                } label: {
                    if isProbing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("测速")
                    }
                }
                .disabled(isProbing)
            }
        }
        .onChange(of: customCDNHost) { _, _ in
            probeResults.removeValue(forKey: .custom)
        }
        .onDisappear {
            probeTask?.cancel()
        }
        .sensoryFeedback(.selection, trigger: selectedRaw)
    }

    @ViewBuilder
    private func probeBadge(for service: VideoCDNService) -> some View {
        switch probeResults[service] {
        case .testing:
            ProgressView()
                .controlSize(.mini)
        case .latency(let ms):
            Text("\(ms) ms")
                .font(.caption.monospacedDigit())
                .foregroundStyle(ms < 120 ? Color.green : (ms < 300 ? Color.orange : Color.red))
        case .failed:
            Text("超时")
                .font(.caption)
                .foregroundStyle(.secondary)
        case nil:
            EmptyView()
        }
    }

    private func startProbe() {
        probeTask?.cancel()
        let probedCustomHost = customCDNHost
        let targets: [(VideoCDNService, String)] = VideoCDNService.allCases.compactMap { service in
            guard let host = service.targetHost(customHost: probedCustomHost) else { return nil }
            return (service, host)
        }
        guard !targets.isEmpty else { return }
        isProbing = true
        for (service, _) in targets {
            probeResults[service] = .testing
        }
        probeTask = Task {
            await withTaskGroup(of: (VideoCDNService, Int?).self) { group in
                for (service, host) in targets {
                    group.addTask {
                        let ms = await VideoCDNService.probeLatency(host: host)
                        return (service, ms)
                    }
                }
                for await (service, ms) in group {
                    if Task.isCancelled { break }
                    if service == .custom, customCDNHost != probedCustomHost { continue }
                    if let ms {
                        probeResults[service] = .latency(ms)
                    } else {
                        probeResults[service] = .failed
                    }
                }
            }
            if !Task.isCancelled {
                isProbing = false
            }
        }
    }
}

private struct PreferredQualityPickerView: View {
    @Binding var selectedQn: Int
    let hidesTabBar: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section("常规清晰度") {
                ForEach(PreferredQualityOption.standardOptions) { option in
                    QualityOptionRow(
                        option: option,
                        isSelected: selectedQn == option.qn,
                        onSelect: {
                            selectedQn = option.qn
                            dismiss()
                        }
                    )
                }
            }

            Section {
                ForEach(PreferredQualityOption.highSpecOptions) { option in
                    QualityOptionRow(
                        option: option,
                        isSelected: selectedQn == option.qn,
                        onSelect: {
                            selectedQn = option.qn
                            dismiss()
                        }
                    )
                }
            } header: {
                Text("高规格")
            } footer: {
                Text("若当前视频或账号不支持所选规格，将自动降级为可用的最高清晰度。")
            }
        }
        .navigationTitle("默认清晰度")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .sensoryFeedback(.selection, trigger: selectedQn)
    }
}

private struct QualityOptionRow: View {
    let option: PreferredQualityOption
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title)
                        .foregroundStyle(.primary)
                    if let subtitle = option.subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.biliPink)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct DanmakuSettingsPage: View {
    let hidesTabBar: Bool
    @AppStorage(PlayerSettings.danmakuEnabledKey) private var danmakuEnabled = true
    @State private var store = DanmakuSettingsStore.shared

    var body: some View {
        Form {
            Section {
                DanmakuPreviewCard(
                    style: store.style,
                    enabled: danmakuEnabled
                )
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                .listRowBackground(Color.clear)
            }

            Section {
                Toggle("默认开启弹幕", isOn: $danmakuEnabled)
            }

            DanmakuSettingsFormSections(store: store, hidesTabBar: hidesTabBar)
        }
        .navigationTitle("弹幕设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
    }
}

private struct DanmakuPreviewCard: View {
    let style: DanmakuStyle
    let enabled: Bool

    private var previewFontWeight: Font.Weight {
        switch style.fontWeight {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let areaHeight = max(28, height * CGFloat(style.area))
            let baseSize = max(11, min(24, 15 * CGFloat(style.fontScale)))
            let spacing = style.lineSpacing.extraPoints * 0.55

            ZStack(alignment: .top) {
                LinearGradient(
                    colors: [
                        Color(red: 0.10, green: 0.12, blue: 0.18),
                        Color(red: 0.16, green: 0.14, blue: 0.22),
                        Color(red: 0.09, green: 0.10, blue: 0.14),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if enabled {
                    VStack(spacing: spacing) {
                        if style.showTop {
                            previewLine("顶部固定弹幕预览", color: style.showColor ? .yellow : .white, size: baseSize)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }

                        if style.showScroll {
                            previewLine("前方高能预警！！", color: .white, size: baseSize)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 18)

                            previewLine("哈哈哈哈这段太绝了 ×3", color: style.showColor ? .cyan : .white, size: baseSize)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.trailing, 14)
                        }
                    }
                    .padding(.top, 10)
                    .padding(.horizontal, 12)
                    .frame(height: areaHeight, alignment: .top)
                    .clipped()
                    .opacity(style.opacity)

                    if style.area < 0.98 {
                        VStack(spacing: 0) {
                            Spacer().frame(height: areaHeight)
                            Rectangle()
                                .fill(.white.opacity(0.28))
                                .frame(height: 1)
                            Spacer(minLength: 0)
                        }
                    }

                    if style.showBottom {
                        VStack {
                            Spacer()
                            previewLine("底部弹幕预览", color: style.showColor ? .pink : .white, size: baseSize)
                                .opacity(style.opacity)
                                .padding(.bottom, style.preventSubtitleOverlap ? 26 : 10)
                        }
                    }
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "captions.bubble")
                            .font(.title3)
                        Text("弹幕已关闭")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                VStack {
                    Spacer()
                    Text("示例字幕区域")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(.bottom, 6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
            }
        }
        .frame(height: 148)
    }

    @ViewBuilder
    private func previewLine(_ text: String, color: Color, size: CGFloat) -> some View {
        let base = Text(text)
            .font(.system(size: size, weight: previewFontWeight))
            .foregroundStyle(color)
            .lineLimit(1)

        switch style.strokeStyle {
        case .outline:
            base.shadow(color: .black.opacity(0.85), radius: 1.2, x: 0, y: 0.8)
        case .heavy:
            base
                .shadow(color: .black, radius: 1.2, x: 0, y: 0)
                .shadow(color: .black.opacity(0.9), radius: 2.2, x: 0, y: 1)
        case .shadow:
            base.shadow(color: .black.opacity(0.65), radius: 3.5, x: 0, y: 1.5)
        case .none:
            base
        }
    }
}

private struct GeneralSettingsView: View {
    let hidesTabBar: Bool
    @AppStorage(PlayerSettings.recommendFeedModeKey) private var recommendFeedModeRaw = RecommendFeedMode.web.rawValue
    @AppStorage(PlayerSettings.incognitoModeKey) private var isIncognitoMode = false
    @AppStorage(PlayerSettings.filterCommerceDynamicsKey) private var filterCommerceDynamics = false

    var body: some View {
        Form {
            Section {
                ForEach(RecommendFeedMode.appAvailable ? RecommendFeedMode.allCases : [.web]) { mode in
                    Button {
                        recommendFeedModeRaw = mode.rawValue
                    } label: {
                        HStack {
                            Text(mode.title)
                                .foregroundStyle(.primary)
                            Spacer()
                            if RecommendFeedMode.resolved(recommendFeedModeRaw) == mode {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.biliPink)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("首页推荐流来源")
            } footer: {
                if RecommendFeedMode.appAvailable {
                    Text("可在客户端 App 推荐流与网页端推荐流之间切换，返回首页后自动生效。")
                } else {
                    Text("当前使用网页推荐流。“不感兴趣”仅从本次列表中移除视频。")
                }
            }

            Section {
                Toggle("无痕模式", isOn: $isIncognitoMode)
                Toggle("屏蔽带货推广动态", isOn: $filterCommerceDynamics)
                NavigationLink {
                    BlocklistView(hidesTabBar: hidesTabBar)
                } label: {
                    Text("屏蔽与黑名单")
                }
            } header: {
                Text("隐私与内容过滤")
            } footer: {
                Text("无痕模式下不会写入本地观看历史、向 B 站账号上报观看进度或向第三方服务 bsbsb.top 发送 BV 号查询跳过片段。")
            }
        }
        .navigationTitle("首页与过滤")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .sensoryFeedback(.selection, trigger: recommendFeedModeRaw)
    }
}

private struct StorageSettingsView: View {
    let hidesTabBar: Bool
    @AppStorage(PlayerSettings.cacheLimitMBKey) private var cacheLimitMB = PlayerSettings.defaultCacheLimitMB
    @State private var cacheDescription = "计算中…"
    @State private var isClearing = false
    @State private var showClearConfirm = false
    @State private var toastMessage: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("网络与图片缓存", value: cacheDescription)
                Picker("磁盘缓存上限", selection: $cacheLimitMB) {
                    ForEach(PlayerSettings.cacheLimitOptionsMB, id: \.self) { mb in
                        Text(mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB").tag(mb)
                    }
                }
            } footer: {
                Text("包含已缓存的网络响应与图片磁盘/内存缓存；调小上限后系统会按需回收旧缓存，清理时将一并释放解码图片和进度条缩略图内存缓存。")
            }

            Section {
                Button("清除网络与图片缓存", role: .destructive) {
                    showClearConfirm = true
                }
                .disabled(isClearing)
            }
        }
        .navigationTitle("存储与缓存")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .toast($toastMessage)
        .confirmationDialog("确定清除网络与图片缓存？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清除缓存", role: .destructive) {
                clearCache()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空本地网络缓存、封面图与缩略图缓存，不影响离线缓存的视频、账号登录和观看记录。")
        }
        .onChange(of: cacheLimitMB) { _, newValue in
            PlayerSettings.applyURLCacheLimit(limitMB: newValue)
            updateCacheDescription()
        }
        .onAppear {
            updateCacheDescription()
        }
    }

    private func updateCacheDescription() {
        let bytes = URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage
        cacheDescription = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func clearCache() {
        guard !isClearing else { return }
        isClearing = true
        URLCache.shared.removeAllCachedResponses()
        Task {
            await ImageCacheStore.clearAll()
            await VideoShotSheetCache.shared.clearAll()
            try? await Task.sleep(for: .milliseconds(120))
            updateCacheDescription()
            isClearing = false
            toastMessage = "已清除网络与图片缓存"
        }
    }
}

private struct AboutSettingsView: View {
    let hidesTabBar: Bool
    @State private var updateChecker = UpdateChecker.shared

    private var updateStatusText: String? {
        switch updateChecker.status {
        case .idle, .checking: nil
        case .upToDate: "已是最新"
        case .available(let info): "发现 \(info.version)"
        case .failed(let message): message
        }
    }

    private static let repositoryURL = URL(string: "https://github.com/ChongxiSama/terebi")
    private static let releasesURL = URL(string: "https://github.com/ChongxiSama/terebi/releases")
    private static let issuesURL = URL(string: "https://github.com/ChongxiSama/terebi/issues")
    private static let sponsorBlockURL = URL(string: "https://github.com/hanydd/BilibiliSponsorBlock")

    private var displayName: String {
        Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String
            ?? Bundle.main.infoDictionary?["CFBundleName"] as? String
            ?? "Terebi"
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private var appIconImage: UIImage? {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let name = files.last else {
            return nil
        }
        return UIImage(named: name)
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Group {
                        if let icon = appIconImage {
                            Image(uiImage: icon)
                                .resizable()
                                .scaledToFit()
                        } else {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.biliPink.gradient)
                                .overlay {
                                    Image(systemName: "tv.fill")
                                        .font(.system(size: 34, weight: .semibold))
                                        .foregroundStyle(.white)
                                }
                        }
                    }
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 4)

                    Text(displayName)
                        .font(.title2.weight(.bold))

                    Text("版本 \(appVersion)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
            }

            Section("项目") {
                if let url = Self.repositoryURL {
                    Link(destination: url) {
                        LabeledContent {
                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        } label: {
                            Label("源代码仓库", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                    .foregroundStyle(.primary)
                }

                Button {
                    Task { await updateChecker.check(manual: true) }
                } label: {
                    LabeledContent {
                        if updateChecker.status == .checking {
                            ProgressView()
                                .controlSize(.small)
                        } else if let text = updateStatusText {
                            Text(text)
                                .font(.footnote)
                                .foregroundStyle(
                                    {
                                        if case .available = updateChecker.status { return Color.biliPink }
                                        return Color.secondary
                                    }()
                                )
                        }
                    } label: {
                        Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .disabled(updateChecker.status == .checking)
                .foregroundStyle(.primary)

                if let url = Self.releasesURL {
                    Link(destination: url) {
                        LabeledContent {
                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        } label: {
                            Label("Releases 与更新", systemImage: "shippingbox")
                        }
                    }
                    .foregroundStyle(.primary)
                }

                if let url = Self.issuesURL {
                    Link(destination: url) {
                        LabeledContent {
                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        } label: {
                            Label("反馈问题", systemImage: "exclamationmark.bubble")
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }

            Section {
                LabeledContent("许可证", value: "GPL-3.0-only")
                LabeledContent("内置字体", value: "Noto Sans SC · Noto Emoji")
                if let url = Self.sponsorBlockURL {
                    Link(destination: url) {
                        LabeledContent {
                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        } label: {
                            Text("BilibiliSponsorBlock")
                        }
                    }
                    .foregroundStyle(.primary)
                }
            } header: {
                Text("开源与致谢")
            } footer: {
                Text("Terebi 是非官方客户端，与哔哩哔哩无隶属关系。平台内容版权归各自权利人所有。字体按 SIL OFL 1.1 分发。")
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
    }
}

struct DanmakuSettingsFormSections: View {
    let store: DanmakuSettingsStore
    var hidesTabBar: Bool = true

    var body: some View {
        DanmakuStyleSection(store: store)
        DanmakuTypeLayoutSection(store: store)
        DanmakuFilterSection(store: store, hidesTabBar: hidesTabBar)
        DanmakuResetSection(store: store)
    }
}

private struct DanmakuStyleSection: View {
    @Bindable var store: DanmakuSettingsStore

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("不透明度")
                    Spacer()
                    Text("\(Int((store.opacity * 100).rounded()))%")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $store.opacity, in: 0.1...1.0, step: 0.05)
                    .accessibilityLabel("弹幕不透明度")
                    .accessibilityValue("\(Int((store.opacity * 100).rounded()))%")
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("字号大小")
                    Spacer()
                    Text("\(Int((store.fontScale * 100).rounded()))%")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $store.fontScale, in: 0.6...1.6, step: 0.05)
                    .accessibilityLabel("弹幕字号")
                    .accessibilityValue("\(Int((store.fontScale * 100).rounded()))%")
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("弹幕速度")
                    Spacer()
                    Text(String(format: "%.1f×", store.speedScale))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $store.speedScale, in: 0.5...2.0, step: 0.1)
                    .accessibilityLabel("弹幕速度")
                    .accessibilityValue(String(format: "%.1f 倍", store.speedScale))
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("显示区域")
                    Spacer()
                    Text(areaLabel(store.area))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack(spacing: 8) {
                    DanmakuAreaPresetButton(title: "1/4 屏", isSelected: abs(store.area - 0.25) < 0.03) {
                        store.area = 0.25
                    }
                    DanmakuAreaPresetButton(title: "半屏", isSelected: abs(store.area - 0.5) < 0.03) {
                        store.area = 0.5
                    }
                    DanmakuAreaPresetButton(title: "3/4 屏", isSelected: abs(store.area - 0.75) < 0.03) {
                        store.area = 0.75
                    }
                    DanmakuAreaPresetButton(title: "全屏", isSelected: store.area >= 0.97) {
                        store.area = 1.0
                    }
                }
            }

            Picker("描边样式", selection: $store.strokeStyle) {
                ForEach(DanmakuStrokeStyle.allCases) { item in
                    Text(item.title).tag(item)
                }
            }

            Picker("字体粗细", selection: $store.fontWeight) {
                ForEach(DanmakuFontWeight.allCases) { item in
                    Text(item.title).tag(item)
                }
            }

            Picker("行间距", selection: $store.lineSpacing) {
                ForEach(DanmakuLineSpacing.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
        } header: {
            Text("弹幕样式")
        } footer: {
            Text("所有弹幕样式与屏蔽设置均实时生效。")
        }
    }

    private func areaLabel(_ value: Double) -> String {
        if abs(value - 0.25) < 0.03 { return "顶部 1/4" }
        if abs(value - 0.5) < 0.03 { return "半屏" }
        if abs(value - 0.75) < 0.03 { return "3/4 屏" }
        if value >= 0.97 { return "全屏" }
        return "\(Int((value * 100).rounded()))%"
    }
}

private struct DanmakuAreaPresetButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    isSelected ? AnyShapeStyle(Color.biliPink) : AnyShapeStyle(Color(uiColor: .secondarySystemFill)),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }
}

private struct DanmakuTypeLayoutSection: View {
    @Bindable var store: DanmakuSettingsStore

    var body: some View {
        Section("弹幕类型与排布") {
            Toggle("滚动弹幕", isOn: $store.showScroll)
            Toggle("顶部弹幕", isOn: $store.showTop)
            Toggle("底部弹幕", isOn: $store.showBottom)
            Toggle("彩色弹幕", isOn: $store.showColor)
            Toggle("防挡字幕", isOn: $store.preventSubtitleOverlap)
            Toggle("防止弹幕重叠", isOn: $store.preventOverlap)
            Toggle("速度跟随视频倍速", isOn: $store.followPlaybackRate)
            Toggle("合并重复刷屏（×N）", isOn: $store.mergeDuplicates)
        }
    }
}

private struct DanmakuFilterSection: View {
    @Bindable var store: DanmakuSettingsStore
    let hidesTabBar: Bool

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("智能屏蔽等级")
                    Spacer()
                    Text(store.minWeight == 0 ? "关闭" : "等级 \(store.minWeight)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $store.minWeightDouble, in: 0...10, step: 1)
                    .accessibilityLabel("智能屏蔽等级")
                    .accessibilityValue(store.minWeight == 0 ? "关闭" : "等级 \(store.minWeight)")
            }

            NavigationLink {
                DanmakuBlockWordsView(store: store, hidesTabBar: hidesTabBar)
            } label: {
                LabeledContent(
                    "屏蔽关键词",
                    value: store.blockWords.isEmpty ? "无" : "\(store.blockWords.count) 个"
                )
            }
        } header: {
            Text("屏蔽过滤")
        } footer: {
            Text("等级越高过滤越严格（保留字幕池弹幕）。")
        }
    }
}

private struct DanmakuResetSection: View {
    let store: DanmakuSettingsStore
    @State private var showResetConfirm = false

    var body: some View {
        Section {
            Button("恢复默认弹幕设置", role: .destructive) {
                showResetConfirm = true
            }
        }
        .confirmationDialog("恢复默认弹幕设置？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                store.resetToDefaults()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将重置所有弹幕样式、过滤等级，并清空已添加的屏蔽关键词。")
        }
    }
}

private struct DanmakuBlockWordsView: View {
    let store: DanmakuSettingsStore
    let hidesTabBar: Bool
    @State private var newWord = ""
    @State private var showClearConfirm = false
    @State private var toastMessage: String?

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    TextField("输入要屏蔽的关键词", text: $newWord)
                        .submitLabel(.done)
                        .onSubmit { commitWord() }

                    Button("添加") {
                        commitWord()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } footer: {
                Text("支持包含任意标点的短语，大小写不敏感。")
            }

            if store.blockWords.isEmpty {
                Section {
                    ContentUnavailableView(
                        "暂无屏蔽关键词",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text("添加后会自动隐藏包含该词的弹幕")
                    )
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            } else {
                Section("已屏蔽（\(store.blockWords.count)）") {
                    ForEach(store.blockWords, id: \.self) { word in
                        Text(word)
                    }
                    .onDelete { offsets in
                        store.removeBlockWords(at: offsets)
                    }
                }
            }
        }
        .navigationTitle("屏蔽关键词")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .toast($toastMessage)
        .toolbar {
            if !store.blockWords.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        showClearConfirm = true
                    }
                }
            }
        }
        .confirmationDialog("清空所有屏蔽关键词？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空全部", role: .destructive) {
                store.clearBlockWords()
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func commitWord() {
        let trimmed = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if store.addBlockWord(trimmed) {
            newWord = ""
        } else {
            toastMessage = "该关键词已存在"
        }
    }
}

struct DanmakuSettingsSheet: View {
    let isDanmakuOn: Bool
    let onToggleDanmaku: () -> Void
    let detentHeight: CGFloat
    let onClose: () -> Void

    @State private var store = DanmakuSettingsStore.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(
                        "显示弹幕",
                        isOn: Binding(
                            get: { isDanmakuOn },
                            set: { newValue in
                                if newValue != isDanmakuOn {
                                    onToggleDanmaku()
                                }
                            }
                        )
                    )
                }

                DanmakuSettingsFormSections(store: store, hidesTabBar: false)
            }
            .navigationTitle("弹幕设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: onClose)
                }
            }
        }
        .presentationDetents([.height(detentHeight), .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .height(detentHeight)))
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
    }
}

struct DanmakuLandscapeDrawer: View {
    let isDanmakuOn: Bool
    let onToggleDanmaku: () -> Void
    let onClose: () -> Void

    @State private var store = DanmakuSettingsStore.shared
    @State private var newBlockWord = ""
    @State private var showResetConfirm = false

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            HStack {
                Text("弹幕设置")
                    .font(.headline)
                Spacer()
                Button("恢复默认") {
                    showResetConfirm = true
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
                .buttonStyle(.plain)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .frame(width: 28, height: 28)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭弹幕设置")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider().overlay(.white.opacity(0.15))

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Toggle(
                        "显示弹幕",
                        isOn: Binding(
                            get: { isDanmakuOn },
                            set: { newValue in
                                if newValue != isDanmakuOn {
                                    onToggleDanmaku()
                                }
                            }
                        )
                    )
                    .font(.subheadline.weight(.medium))
                    .tint(Color.biliPink)

                    drawerSlider(
                        title: "不透明度",
                        valueText: "\(Int((store.opacity * 100).rounded()))%",
                        value: $store.opacity,
                        range: 0.1...1.0,
                        step: 0.05
                    )

                    drawerSlider(
                        title: "字号大小",
                        valueText: "\(Int((store.fontScale * 100).rounded()))%",
                        value: $store.fontScale,
                        range: 0.6...1.6,
                        step: 0.05
                    )

                    drawerSlider(
                        title: "弹幕速度",
                        valueText: String(format: "%.1f×", store.speedScale),
                        value: $store.speedScale,
                        range: 0.5...2.0,
                        step: 0.1
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("显示区域")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.85))
                            Spacer()
                            Text("\(Int((store.area * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        HStack(spacing: 6) {
                            drawerAreaChip("1/4", value: 0.25)
                            drawerAreaChip("半屏", value: 0.5)
                            drawerAreaChip("3/4", value: 0.75)
                            drawerAreaChip("全屏", value: 1.0)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("描边样式")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                        Picker("描边样式", selection: $store.strokeStyle) {
                            ForEach(DanmakuStrokeStyle.allCases) { item in
                                Text(item.shortTitle).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("字重")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.85))
                            Picker("字重", selection: $store.fontWeight) {
                                ForEach(DanmakuFontWeight.allCases) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(.white)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("行距")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.85))
                            Picker("行距", selection: $store.lineSpacing) {
                                ForEach(DanmakuLineSpacing.allCases) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(.white)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("类型显示")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            drawerFilterChip("滚动", isOn: $store.showScroll)
                            drawerFilterChip("顶部", isOn: $store.showTop)
                            drawerFilterChip("底部", isOn: $store.showBottom)
                            drawerFilterChip("彩色", isOn: $store.showColor)
                        }
                    }

                    VStack(spacing: 8) {
                        Toggle("防挡字幕", isOn: $store.preventSubtitleOverlap)
                        Toggle("防止重叠", isOn: $store.preventOverlap)
                        Toggle("速度随倍速", isOn: $store.followPlaybackRate)
                        Toggle("合并刷屏 ×N", isOn: $store.mergeDuplicates)
                    }
                    .font(.caption)
                    .tint(Color.biliPink)

                    drawerSlider(
                        title: "智能屏蔽等级",
                        valueText: store.minWeight == 0 ? "关闭" : "等级 \(store.minWeight)",
                        value: $store.minWeightDouble,
                        range: 0...10,
                        step: 1
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        Text("屏蔽关键词")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                        HStack(spacing: 6) {
                            TextField("输入屏蔽词", text: $newBlockWord)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                                .submitLabel(.done)
                                .onSubmit { commitWord() }
                            Button("添加") { commitWord() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(newBlockWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if !store.blockWords.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(store.blockWords, id: \.self) { word in
                                        Button {
                                            store.removeBlockWord(word)
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(word).font(.caption2)
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 9, weight: .bold))
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(.white.opacity(0.16), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .foregroundStyle(.white)
        .frame(width: 316)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
        }
        .environment(\.colorScheme, .dark)
        .confirmationDialog("恢复默认弹幕设置？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                store.resetToDefaults()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将重置所有弹幕样式、过滤等级，并清空已添加的屏蔽关键词。")
        }
    }

    private func commitWord() {
        let trimmed = newBlockWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if store.addBlockWord(trimmed) {
            newBlockWord = ""
        }
    }

    private func drawerSlider(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text(valueText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.65))
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.mini)
                .tint(Color.biliPink)
        }
    }

    private func drawerAreaChip(_ title: String, value: Double) -> some View {
        let active = abs(store.area - value) < 0.03
        return Button {
            store.area = value
        } label: {
            Text(title)
                .font(.caption2.weight(active ? .semibold : .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(active ? Color.biliPink : Color.white.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func drawerFilterChip(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isOn.wrappedValue ? "checkmark.circle.fill" : "circle")
                    .font(.caption2)
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                isOn.wrappedValue ? Color.biliPink.opacity(0.85) : Color.white.opacity(0.12),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }
}
