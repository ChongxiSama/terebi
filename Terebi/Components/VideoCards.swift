import AVFoundation
import ImageIO
import SwiftUI
import UIKit

extension Color {
    @MainActor static var biliPink: Color { ThemeStore.shared.color }
    @MainActor static var biliPinkText: Color { ThemeStore.shared.color }
}

enum ImageCacheStore {
    static func clearAll() async {
        await DownsampledImageLoader.shared.clearCache()
    }
}

private actor DownsampledImageLoader {
    static let shared = DownsampledImageLoader()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = .shared
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 12
        config.timeoutIntervalForRequest = 10
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 250
        c.totalCostLimit = 80 * 1024 * 1024
        return c
    }()
    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    func cachedImage(for url: URL, maxPixelSize: Int) -> CGImage? {
        cache.object(forKey: cacheKey(url: url, maxPixelSize: maxPixelSize))
    }

    func clearCache() {
        cache.removeAllObjects()
    }

    func loadImage(from url: URL, maxPixelSize: Int) async -> CGImage? {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        if let hit = cache.object(forKey: key) {
            return hit
        }

        let keyString = key as String
        if let existing = inFlight[keyString] {
            return await existing.value
        }

        let session = self.session
        let task = Task<CGImage?, Never> {
            defer { inFlight[keyString] = nil }
            do {
                var request = URLRequest(url: url)
                if let host = url.host?.lowercased(), host.hasSuffix("hdslb.com") || host.hasSuffix("bilibili.com") {
                    request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
                    request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
                }
                let (data, _) = try await session.data(for: request)
                guard !Task.isCancelled else { return nil }
                let cgImage = await Task.detached(priority: .userInitiated) {
                    Self.downsample(data: data, maxPixelSize: maxPixelSize)
                }.value
                guard let cgImage, !Task.isCancelled else { return nil }
                let cost = cgImage.bytesPerRow * cgImage.height
                cache.setObject(cgImage, forKey: key, cost: cost)
                return cgImage
            } catch {
                return nil
            }
        }
        inFlight[keyString] = task
        return await task.value
    }

    private func cacheKey(url: URL, maxPixelSize: Int) -> NSString {
        "\(url.absoluteString)#\(maxPixelSize)" as NSString
    }

    private static func downsample(data: Data, maxPixelSize: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }
}

struct RemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var targetPixelWidth: Int = 640
    var showsPlaceholderBackground: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: CGImage?
    @State private var isRevealed = false
    @State private var didFail = false

    var body: some View {
        ZStack {
            if showsPlaceholderBackground {
                Color(uiColor: .secondarySystemFill).opacity(0.55)
            }

            if didFail {
                Image(systemName: "photo")
                    .font(.callout)
                    .foregroundStyle(.quaternary)
            }

            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .blur(radius: (isRevealed || reduceMotion) ? 0 : 12)
                    .scaleEffect((isRevealed || reduceMotion) ? 1 : 1.04)
                    .opacity(isRevealed ? 1 : 0.25)
            }
        }
        .clipped()
        .task(id: url) {
            await loadIfNeeded()
        }
    }

    private func loadIfNeeded() async {
        guard let url else {
            image = nil
            isRevealed = false
            didFail = false
            return
        }
        if let cached = await DownsampledImageLoader.shared.cachedImage(for: url, maxPixelSize: targetPixelWidth) {
            didFail = false
            image = cached
            isRevealed = true
            return
        }
        didFail = false
        image = nil
        isRevealed = false
        let loaded = await DownsampledImageLoader.shared.loadImage(from: url, maxPixelSize: targetPixelWidth)
        if !Task.isCancelled {
            if let loaded {
                image = loaded
                withAnimation(.easeOut(duration: reduceMotion ? 0.16 : 0.34)) {
                    isRevealed = true
                }
            } else {
                didFail = true
            }
        }
    }
}

struct DurationBadge: View {
    let text: String
    var backgroundColor: Color = .black.opacity(0.78)

    init(seconds: Int) {
        self.text = Formatters.duration(seconds)
    }

    init(text: String, backgroundColor: Color = .black.opacity(0.78)) {
        self.text = text
        self.backgroundColor = backgroundColor
    }

    var body: some View {
        Text(text)
            .font(.caption2.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
    }
}

struct VideoCover: View {
    let url: URL?
    let duration: Int
    var cornerRadius: CGFloat = AppMetrics.mediaRadius
    var liveBadge: String? = nil
    var trailingText: String? = nil
    var rank: Int? = nil

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                RemoteImage(url: url, targetPixelWidth: 640)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .hairlineBorder(cornerRadius: cornerRadius)
            .overlay(alignment: .topLeading) {
                if let rank {
                    Text("\(rank)")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 22, minHeight: 20)
                        .padding(.horizontal, 5)
                        .background(
                            rank <= 3 ? Color.biliPinkText : Color.black.opacity(0.68),
                            in: UnevenRoundedRectangle(
                                topLeadingRadius: cornerRadius,
                                bottomLeadingRadius: 0,
                                bottomTrailingRadius: 8,
                                topTrailingRadius: 0
                            )
                        )
                } else if let liveBadge {
                    DurationBadge(text: liveBadge, backgroundColor: .red.opacity(0.9))
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let trailingText {
                    DurationBadge(text: trailingText)
                        .padding(6)
                } else if duration > 0 {
                    DurationBadge(seconds: duration)
                        .padding(6)
                }
            }
            .accessibilityHidden(true)
    }
}

struct GridVideoCard: View {
    let video: VideoCard
    var rank: Int? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VideoCover(url: video.coverURL, duration: video.duration, cornerRadius: AppMetrics.mediaRadius, rank: rank)

            Text(video.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.primary)

            GridVideoCardMetadata(ownerName: video.ownerName, views: video.views)
        }
        .contentShape(Rectangle())
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(video.title)
        .accessibilityValue("时长 \(Formatters.duration(video.duration))，\(Formatters.count(video.views))播放")
    }
}

struct GridVideoCardWithMenu<MenuContent: View>: View {
    let video: VideoCard
    var rank: Int? = nil
    @ViewBuilder let menuContent: () -> MenuContent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VideoLink(video: video, sourceCornerRadius: AppMetrics.mediaRadius) {
                VStack(alignment: .leading, spacing: 6) {
                    VideoCover(
                        url: video.coverURL,
                        duration: video.duration,
                        cornerRadius: AppMetrics.mediaRadius,
                        rank: rank
                    )

                    Text(video.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(.primary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CardPressButtonStyle())
            .hoverEffect(.highlight)
            .contextMenu {
                menuContent()
            } preview: {
                VideoContextPreview(video: video)
            }

            HStack(alignment: .center, spacing: 4) {
                GridVideoCardMetadata(ownerName: video.ownerName, views: video.views)

                Spacer(minLength: 0)

                Menu {
                    menuContent()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 22, alignment: .trailing)
                        .contentShape(Rectangle().inset(by: -11))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多操作")
            }
        }
    }
}

private struct GridVideoCardMetadata: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let ownerName: String
    let views: Int

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                if !ownerName.isEmpty {
                    Text(ownerName)
                        .lineLimit(1)
                }
                Text("\(Formatters.count(views))次观看")
                    .lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 4) {
                if !ownerName.isEmpty {
                    Text(ownerName)
                        .lineLimit(1)
                    Text("·")
                        .fixedSize()
                }
                Text("\(Formatters.count(views))次观看")
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

struct VideoContextPreview: View {
    let video: VideoCard

    @State private var player: AVPlayer?
    @State private var isPlayingPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Color.black
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        RemoteImage(url: video.coverURL, targetPixelWidth: 960)
                    }
                    .overlay {
                        if let player {
                            PreviewPlayerLayer(player: player)
                                .opacity(isPlayingPreview ? 1 : 0)
                                .animation(.easeInOut(duration: 0.2), value: isPlayingPreview)
                        }
                    }

                HStack(spacing: 6) {
                    if isPlayingPreview {
                        Image(systemName: "speaker.slash.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    if video.duration > 0 {
                        DurationBadge(seconds: video.duration)
                    }
                }
                .padding(8)
            }
            .clipShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true))

            VStack(alignment: .leading, spacing: 6) {
                Text(video.title)
                    .font(.headline)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    if !video.ownerName.isEmpty {
                        Label(video.ownerName, systemImage: "person")
                            .lineLimit(1)
                    }
                    Label("\(Formatters.count(video.views))", systemImage: "play.fill")
                    if video.danmakus > 0 {
                        Label("\(Formatters.count(video.danmakus))", systemImage: "captions.bubble")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .frame(width: 320)
        .background(Color(uiColor: .secondarySystemBackground))
        .containerShape(RoundedRectangle(cornerRadius: AppMetrics.panelRadius, style: .continuous))
        .task(id: video.bvid) {
            await loadMutedPreview()
        }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            isPlayingPreview = false
        }
    }

    private func loadMutedPreview() async {
        do {
            let detail = try await BiliAPI.detail(bvid: video.bvid)
            guard !Task.isCancelled else { return }
            let cid = detail.cid
            let playURL = try await BiliAPI.playURL(
                bvid: video.bvid,
                cid: cid,
                qn: 32,
                fnval: 1,
                platform: "html5"
            )
            guard !Task.isCancelled,
                  let rawURL = playURL.durl?.first?.url,
                  let streamURL = URL(string: rawURL)
            else { return }

            let headers = [
                "Referer": "https://www.bilibili.com/",
                "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            ]
            let asset = AVURLAsset(url: streamURL, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            let item = AVPlayerItem(asset: asset)
            let previewPlayer = AVPlayer(playerItem: item)
            previewPlayer.isMuted = true
            previewPlayer.actionAtItemEnd = AVPlayer.ActionAtItemEnd.none
            player = previewPlayer
            previewPlayer.play()
            isPlayingPreview = true
        } catch {
        }
    }
}

private struct PreviewPlayerLayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

struct RowVideoCard: View {
    let video: VideoCard
    var rank: Int? = nil
    var showsAuthor: Bool = true

    @ScaledMetric(relativeTo: .subheadline) private var thumbWidth: CGFloat = 148
    private var thumbHeight: CGFloat { thumbWidth * 9 / 16 }

    var body: some View {
        HStack(alignment: .top, spacing: AppMetrics.itemSpacing) {
            Color.clear
                .frame(width: thumbWidth, height: thumbHeight)
                .overlay {
                    RemoteImage(url: video.coverURL, targetPixelWidth: 420)
                }
                .overlay(alignment: .bottomTrailing) {
                    if video.duration > 0 {
                        DurationBadge(seconds: video.duration)
                            .padding(5)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let rank {
                        Text("\(rank)")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(.white)
                            .frame(minWidth: 20, minHeight: 18)
                            .padding(.horizontal, 4)
                            .background(
                                rank <= 3 ? Color.biliPinkText : Color.black.opacity(0.68),
                                in: UnevenRoundedRectangle(
                                    topLeadingRadius: AppMetrics.compactRadius,
                                    bottomLeadingRadius: 0,
                                    bottomTrailingRadius: 6,
                                    topTrailingRadius: 0
                                )
                            )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(video.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)

                Spacer(minLength: 0)

                if showsAuthor, !video.ownerName.isEmpty {
                    Text(video.ownerName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 10) {
                    CompactStatLabel(icon: "play.fill", text: Formatters.count(video.views))
                    if video.danmakus > 0 {
                        CompactStatLabel(icon: "captions.bubble", text: Formatters.count(video.danmakus))
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: thumbHeight, alignment: .top)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(video.title)
        .accessibilityValue("时长 \(Formatters.duration(video.duration))，\(Formatters.count(video.views))播放")
    }
}

struct RelatedVideoRow: View {
    let video: VideoCard

    var body: some View {
        RowVideoCard(video: video)
    }
}
