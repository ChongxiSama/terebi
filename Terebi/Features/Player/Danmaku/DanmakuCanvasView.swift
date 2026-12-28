import AVFoundation
import UIKit

final class DanmakuCanvasView: UIView {
    weak var player: AVPlayer?

    private var items: [Danmaku] = []
    private var style: DanmakuStyle = PlayerSettings.danmakuStyle
    private var isEnabled = true
    private var isPlaying = false
    private var playbackRate: Float = 1.0
    private var bottomAvoidanceInset: CGFloat = 0

    private var lastRevision = -1
    private var lastHandledSelfID: Int64?

    private var displayLink: CADisplayLink?
    private var activeLayers: [ActiveDanmaku] = []
    private var nextIndex = 0
    private var lastPlaybackTime: Double = -1
    private var clockAnchorMediaTime: Double = 0
    private var clockAnchorPlayerTime: Double = 0
    private var clockAnchorRate: Double = 0
    private var lastRenderedBoundsSize: CGSize = .zero

    private let bitmapCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 360
        return cache
    }()

    private final class DisplayLinkProxy: NSObject {
        weak var owner: DanmakuCanvasView?

        init(owner: DanmakuCanvasView) {
            self.owner = owner
        }

        @objc func tick(_ link: CADisplayLink) {
            owner?.tick(link)
        }
    }

    private struct ActiveDanmaku {
        let item: Danmaku
        let trimmedText: String
        let layer: CALayer
        var size: CGSize
        var lane: Int
        var span: Int
        var startTime: Double
        var duration: Double
        var duplicateCount: Int
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopDisplayLink()
        } else if isEnabled && isPlaying {
            syncClockFromPlayer(at: CACurrentMediaTime())
            startDisplayLink()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let sizeChanged = abs(bounds.width - lastRenderedBoundsSize.width) > 2
            || abs(bounds.height - lastRenderedBoundsSize.height) > 2
        guard sizeChanged, bounds.width > 0, bounds.height > 0 else { return }
        let isCompactChanged = (bounds.height < 280) != (lastRenderedBoundsSize.height < 280)
        lastRenderedBoundsSize = bounds.size
        if isCompactChanged {
            bitmapCache.removeAllObjects()
        }
        if isEnabled, !items.isEmpty {
            let now = rawPlayerTime()
            resetLayers()
            backfillAndRender(at: now)
        }
    }

    deinit {
        displayLink?.invalidate()
    }

    func updateBottomAvoidanceInset(_ inset: CGFloat) {
        let clamped = max(0, inset)
        guard abs(bottomAvoidanceInset - clamped) > 0.5 else { return }
        let releasedSpace = clamped < bottomAvoidanceInset
        bottomAvoidanceInset = clamped
        guard isEnabled, bounds.width > 0, bounds.height > 0 else { return }
        if releasedSpace, !isPlaying, !items.isEmpty {
            resetLayers()
            backfillAndRender(at: rawPlayerTime())
        } else if !activeLayers.isEmpty {
            reflowActiveLayers()
            layoutActiveLayers(at: rawPlayerTime())
        }
    }

    func configure(
        items: [Danmaku],
        revision: Int,
        lastSent: Danmaku?,
        enabled: Bool,
        style: DanmakuStyle,
        isPlaying: Bool,
        playbackRate: Float,
        bottomAvoidanceInset: CGFloat
    ) {
        let oldStyle = self.style
        let oldRate = self.playbackRate
        let newRate = playbackRate.isFinite && playbackRate > 0 ? playbackRate : 1.0
        let insetChange = max(0, bottomAvoidanceInset) - self.bottomAvoidanceInset
        var needsFullReset = enabled && (!isEnabled || (!isPlaying && insetChange < -0.5))

        self.style = style
        self.isEnabled = enabled
        self.isPlaying = isPlaying
        self.playbackRate = newRate
        self.bottomAvoidanceInset = max(0, bottomAvoidanceInset)

        let now = rawPlayerTime()
        let hasNewSelf = lastSent != nil && lastSent?.id != lastHandledSelfID
        let revisionChanged = revision != lastRevision

        var needsCacheClear = false
        var needsInPlaceRerender = false

        if oldStyle != style {
            if oldStyle.opacity != style.opacity {
                for active in activeLayers {
                    active.layer.opacity = Float(style.opacity)
                }
            }

            let strokeOrWeightChanged = oldStyle.strokeStyle != style.strokeStyle
                || oldStyle.fontWeight != style.fontWeight
            let layoutAffectingChanged = oldStyle.fontScale != style.fontScale
                || oldStyle.lineSpacing != style.lineSpacing
                || oldStyle.area != style.area
                || oldStyle.speedScale != style.speedScale
                || oldStyle.preventOverlap != style.preventOverlap
                || oldStyle.followPlaybackRate != style.followPlaybackRate
                || oldStyle.mergeDuplicates != style.mergeDuplicates
            let filterChanged = oldStyle.showScroll != style.showScroll
                || oldStyle.showTop != style.showTop
                || oldStyle.showBottom != style.showBottom
                || oldStyle.showColor != style.showColor
                || oldStyle.minWeight != style.minWeight
                || oldStyle.blockWords != style.blockWords

            if oldStyle.fontScale != style.fontScale || strokeOrWeightChanged {
                needsCacheClear = true
            }
            if layoutAffectingChanged || filterChanged {
                needsFullReset = true
            } else if strokeOrWeightChanged {
                needsInPlaceRerender = true
            }
        }

        if abs(oldRate - newRate) > 0.01, !style.followPlaybackRate, !activeLayers.isEmpty {
            rescaleActiveDurations(fromRate: oldRate, toRate: newRate, at: now)
        }

        if needsCacheClear {
            bitmapCache.removeAllObjects()
        }

        if revisionChanged {
            lastRevision = revision
            let wasEmpty = self.items.isEmpty
            let isReset = items.isEmpty
            self.items = items

            if isReset {
                lastHandledSelfID = nil
                resetLayers()
            } else if hasNewSelf, let newSelf = lastSent {
                lastHandledSelfID = newSelf.id
                if lastPlaybackTime >= 0 {
                    advanceIndex(to: lastPlaybackTime + 0.05)
                }
                if enabled && bounds.width > 0 && bounds.height > 0 && !needsFullReset {
                    spawnIfAllowed(newSelf, at: now, now: now, force: true)
                    layoutActiveLayers(at: now)
                }
            } else if wasEmpty || activeLayers.isEmpty {
                needsFullReset = true
            } else if !needsFullReset {
                let anchor = lastPlaybackTime >= 0 ? lastPlaybackTime + 0.05 : now + 0.05
                advanceIndex(to: anchor)
            }
        } else if hasNewSelf, let newSelf = lastSent {
            lastHandledSelfID = newSelf.id
            if enabled && bounds.width > 0 && bounds.height > 0 && !needsFullReset {
                spawnIfAllowed(newSelf, at: now, now: now, force: true)
                layoutActiveLayers(at: now)
            }
        }

        if needsFullReset {
            resetLayers()
            if enabled && bounds.width > 0 && bounds.height > 0 && !self.items.isEmpty {
                backfillAndRender(at: now)
            }
        } else if needsInPlaceRerender {
            rerenderActiveLayers(at: now)
        } else if abs(insetChange) > 0.5 && enabled && !activeLayers.isEmpty && bounds.width > 0 && bounds.height > 0 {
            reflowActiveLayers()
            layoutActiveLayers(at: now)
        }

        if !enabled {
            isHidden = true
            stopDisplayLink()
        } else {
            isHidden = false
            syncClockFromPlayer(at: CACurrentMediaTime())
            if isPlaying {
                startDisplayLink()
            } else {
                stopDisplayLink()
                renderFrame(at: rawPlayerTime())
            }
        }
    }

    func stop() {
        stopDisplayLink()
        resetLayers()
    }

    private func startDisplayLink() {
        guard displayLink == nil, window != nil else { return }
        let proxy = DisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard isEnabled, !isHidden else { return }
        let now = smoothPlaybackTime(at: link.timestamp)
        renderFrame(at: now)
    }

    private func rawPlayerTime() -> Double {
        guard let seconds = player?.currentTime().seconds, seconds.isFinite, seconds >= 0 else {
            return 0
        }
        return seconds
    }

    private func syncClockFromPlayer(at mediaTime: Double) {
        clockAnchorMediaTime = mediaTime
        clockAnchorPlayerTime = rawPlayerTime()
        clockAnchorRate = Double(player?.rate ?? (isPlaying ? playbackRate : 0))
    }

    // Smooth 120Hz clock interpolated from CACurrentMediaTime to eliminate AVPlayer.currentTime() frame judder.
    private func smoothPlaybackTime(at mediaTime: Double) -> Double {
        let playerTime = rawPlayerTime()
        let rate = Double(player?.rate ?? 0)
        if rate <= 0 {
            syncClockFromPlayer(at: mediaTime)
            return playerTime
        }
        if abs(rate - clockAnchorRate) > 0.01 || clockAnchorMediaTime <= 0 {
            syncClockFromPlayer(at: mediaTime)
            return playerTime
        }
        let predicted = clockAnchorPlayerTime + (mediaTime - clockAnchorMediaTime) * rate
        let drift = abs(predicted - playerTime)
        if drift > 0.08 {
            syncClockFromPlayer(at: mediaTime)
            return playerTime
        }
        return max(0, predicted)
    }

    private func rescaleActiveDurations(fromRate: Float, toRate: Float, at now: Double) {
        guard fromRate > 0, toRate > 0 else { return }
        let ratio = Double(toRate) / Double(fromRate)
        for index in activeLayers.indices {
            let active = activeLayers[index]
            let progress = max(0, min(1, (now - active.startTime) / max(0.1, active.duration)))
            let newDuration = max(0.5, active.duration * ratio)
            activeLayers[index].duration = newDuration
            activeLayers[index].startTime = now - progress * newDuration
        }
    }

    private func reflowActiveLayers() {
        let previous = activeLayers
        activeLayers.removeAll(keepingCapacity: true)
        for var active in previous {
            guard let placement = pickLane(
                for: active.item,
                size: active.size,
                startTime: active.startTime,
                duration: active.duration,
                preferredLane: active.lane
            ) else {
                active.layer.removeFromSuperlayer()
                continue
            }
            active.lane = placement.lane
            active.span = placement.span
            activeLayers.append(active)
        }
    }

    private func rerenderActiveLayers(at now: Double) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for index in activeLayers.indices {
            let active = activeLayers[index]
            guard let img = renderedImage(
                for: active.item,
                text: active.trimmedText,
                duplicateCount: active.duplicateCount
            ) else { continue }
            active.layer.bounds = CGRect(origin: .zero, size: img.size)
            active.layer.contents = img.cgImage
            active.layer.contentsScale = img.scale
            activeLayers[index].size = img.size
        }
        CATransaction.commit()
        reflowActiveLayers()
        layoutActiveLayers(at: now)
    }

    private func resetLayers() {
        activeLayers.forEach { $0.layer.removeFromSuperlayer() }
        activeLayers.removeAll()
        nextIndex = 0
        lastPlaybackTime = -1
    }

    private func backfillAndRender(at now: Double) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let lookback = 11.5 * rateFactor
        advanceIndex(to: max(0, now - lookback))
        lastPlaybackTime = now

        while nextIndex < items.count {
            let item = items[nextIndex]
            let itemTime = Double(item.progress) / 1000.0
            if itemTime > now + 0.05 { break }
            nextIndex += 1
            spawnIfAllowed(item, at: itemTime, now: now, force: item.isSelf)
        }
        layoutActiveLayers(at: now)
    }

    private func renderFrame(at now: Double) {
        guard bounds.width > 0, bounds.height > 0 else { return }

        if lastPlaybackTime >= 0, (now < lastPlaybackTime - 0.45 || now > lastPlaybackTime + 1.8) {
            resetLayers()
            backfillAndRender(at: now)
            return
        }
        if lastPlaybackTime < 0 {
            backfillAndRender(at: now)
            return
        }
        lastPlaybackTime = now

        activeLayers.removeAll { active in
            if now >= active.startTime + active.duration || now < active.startTime - 0.1 {
                active.layer.removeFromSuperlayer()
                return true
            }
            return false
        }

        while nextIndex < items.count {
            let item = items[nextIndex]
            let itemTime = Double(item.progress) / 1000.0
            if itemTime > now + 0.05 { break }
            nextIndex += 1
            if now - itemTime > 1.8 { continue }
            spawnIfAllowed(item, at: itemTime, now: now, force: item.isSelf)
        }

        layoutActiveLayers(at: now)
    }

    private func layoutActiveLayers(at now: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = bounds.width
        let laneHeight = currentLaneHeight
        let topInset: CGFloat = isCompactStage ? 4 : 8
        let effectiveBottom = bounds.height - bottomAvoidanceInset - topInset

        for active in activeLayers {
            let progress = max(0, min(1, (now - active.startTime) / active.duration))
            let offset = CGFloat(active.lane) * laneHeight
                + (CGFloat(active.span) * laneHeight - active.size.height) / 2
            let y = offset + topInset

            switch active.item.mode {
            case 5:
                let clampedX = max(4, (width - active.size.width) * 0.5)
                active.layer.position = CGPoint(x: clampedX, y: y)
            case 4:
                let bottomY = effectiveBottom - offset - active.size.height
                let clampedX = max(4, (width - active.size.width) * 0.5)
                active.layer.position = CGPoint(x: clampedX, y: bottomY)
            case 6:
                let totalDistance = width + active.size.width
                let x = -active.size.width + totalDistance * CGFloat(progress)
                active.layer.position = CGPoint(x: x, y: y)
            default:
                let totalDistance = width + active.size.width
                let x = width - totalDistance * CGFloat(progress)
                active.layer.position = CGPoint(x: x, y: y)
            }
        }
        CATransaction.commit()
    }

    private func advanceIndex(to targetTime: Double) {
        var low = 0
        var high = items.count
        while low < high {
            let mid = (low + high) / 2
            if Double(items[mid].progress) / 1000.0 < targetTime {
                low = mid + 1
            } else {
                high = mid
            }
        }
        nextIndex = low
    }

    private var isCompactStage: Bool {
        bounds.height < 280
    }

    private var maxRollingDanmakuCount: Int {
        isCompactStage ? 18 : 44
    }

    private var maxFixedDanmakuCount: Int {
        isCompactStage ? 6 : 12
    }

    private var rateFactor: Double {
        style.followPlaybackRate ? 1.0 : max(0.5, Double(playbackRate))
    }

    private func modeBucket(for mode: Int) -> Int {
        switch mode {
        case 5: return 5
        case 4: return 4
        default: return 1
        }
    }

    private func isAllowedByFilter(_ item: Danmaku, trimmedText: String) -> Bool {
        switch item.mode {
        case 5: guard style.showTop else { return false }
        case 4: guard style.showBottom else { return false }
        case 1, 2, 3, 6: guard style.showScroll else { return false }
        default: return false
        }

        if item.isSelf { return true }
        if item.pool != 1 && item.weight < style.minWeight { return false }
        if !style.showColor && (item.color & 0xFFFFFF) != 0xFFFFFF { return false }
        if style.blockWords.contains(where: { trimmedText.localizedCaseInsensitiveContains($0) }) { return false }
        return true
    }

    private func tryMergeDuplicate(_ item: Danmaku, trimmed: String, at time: Double, now: Double) -> Bool {
        guard style.mergeDuplicates, !item.isSelf else { return false }
        let bucket = modeBucket(for: item.mode)
        let mergeWindow = 1.6 * rateFactor

        guard let matchIndex = activeLayers.lastIndex(where: { active in
            modeBucket(for: active.item.mode) == bucket
                && active.trimmedText == trimmed
                && abs(time - active.startTime) <= mergeWindow
                && now < active.startTime + active.duration - 0.35
        }) else {
            return false
        }

        let updatedCount = min(999, activeLayers[matchIndex].duplicateCount + 1)
        activeLayers[matchIndex].duplicateCount = updatedCount
        let matched = activeLayers[matchIndex]
        if let img = renderedImage(for: matched.item, text: matched.trimmedText, duplicateCount: updatedCount) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            matched.layer.bounds = CGRect(origin: .zero, size: img.size)
            matched.layer.contents = img.cgImage
            matched.layer.contentsScale = img.scale
            CATransaction.commit()
            activeLayers[matchIndex].size = img.size
            if img.size.height != matched.size.height || (style.preventOverlap && img.size.width != matched.size.width) {
                reflowActiveLayers()
            }
        }
        return true
    }

    private func spawnIfAllowed(_ item: Danmaku, at time: Double, now: Double, force: Bool) {
        let trimmed = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard isAllowedByFilter(item, trimmedText: trimmed) else { return }

        if !force, tryMergeDuplicate(item, trimmed: trimmed, at: time, now: now) {
            return
        }

        let isFixed = item.mode == 4 || item.mode == 5
        if !force {
            if isFixed {
                let fixedCount = activeLayers.reduce(0) { $0 + (($1.item.mode == 4 || $1.item.mode == 5) ? 1 : 0) }
                if fixedCount >= maxFixedDanmakuCount { return }
            } else {
                let rollingCount = activeLayers.reduce(0) { $0 + (($1.item.mode != 4 && $1.item.mode != 5) ? 1 : 0) }
                if rollingCount >= maxRollingDanmakuCount { return }
                if rollingCount > maxRollingDanmakuCount * 2 / 3 && item.pool != 1 && item.weight < 4 { return }
            }
        }

        guard let image = renderedImage(for: item, text: trimmed, duplicateCount: 1) else { return }

        let safeSpeed = (style.speedScale.isFinite && style.speedScale > 0) ? style.speedScale : 1.0

        let duration: Double
        if isFixed {
            let baseFixed = max(2.4, min(6.0, 4.0 / sqrt(safeSpeed)))
            duration = baseFixed * rateFactor
        } else {
            let baseSpeed: CGFloat = isCompactStage ? 108 : 138
            let baseTravel = Double(bounds.width / baseSpeed)
            let lengthBonus = Double(image.size.width / (baseSpeed * 2.1))
            duration = max(4.2, min(11.5, (baseTravel + lengthBonus) / safeSpeed)) * rateFactor
        }

        guard now < time + duration - 0.15 else { return }

        guard let placement = pickLane(
            for: item,
            size: image.size,
            startTime: time,
            duration: duration
        ) else {
            return
        }

        let layer = CALayer()
        layer.anchorPoint = .zero
        layer.bounds = CGRect(origin: .zero, size: image.size)
        layer.contents = image.cgImage
        layer.contentsScale = image.scale
        layer.opacity = Float(style.opacity)
        self.layer.addSublayer(layer)

        activeLayers.append(
            ActiveDanmaku(
                item: item,
                trimmedText: trimmed,
                layer: layer,
                size: image.size,
                lane: placement.lane,
                span: placement.span,
                startTime: time,
                duration: duration,
                duplicateCount: 1
            )
        )
    }

    private func font(for item: Danmaku, scaleMultiplier: CGFloat = 1.0) -> UIFont {
        let base: CGFloat = isCompactStage ? 13.5 : 18.0
        let relativeSize: CGFloat = {
            guard item.fontSize > 0 else { return 1.0 }
            return min(max(CGFloat(item.fontSize) / 25.0, 0.85), 1.22)
        }()
        let fontSize = max(11, base * CGFloat(style.fontScale) * relativeSize * scaleMultiplier)
        return UIFont.systemFont(ofSize: fontSize, weight: style.fontWeight.uiWeight)
    }

    private var currentLaneHeight: CGFloat {
        let referenceFont = UIFont.systemFont(
            ofSize: max(11, (isCompactStage ? 13.5 : 18.0) * CGFloat(style.fontScale)),
            weight: style.fontWeight.uiWeight
        )
        return DanmakuLanePlanner.laneHeight(
            fontLineHeight: referenceFont.lineHeight,
            extraSpacing: style.lineSpacing.extraPoints
        )
    }

    private func pickLane(
        for item: Danmaku,
        size: CGSize,
        startTime: Double,
        duration: Double,
        preferredLane: Int? = nil
    ) -> (lane: Int, span: Int)? {
        let laneHeight = currentLaneHeight
        let topInset: CGFloat = isCompactStage ? 4 : 8
        let usableHeight = max(0, bounds.height - topInset * 2 - bottomAvoidanceInset)
        let totalLanes = Int(usableHeight / laneHeight)
        let scrollMaxLanes = max(1, Int(usableHeight * CGFloat(style.area) / laneHeight))
        let isFixed = item.mode == 4 || item.mode == 5
        let span = DanmakuLanePlanner.laneSpan(imageHeight: size.height, laneHeight: laneHeight, isSelf: item.isSelf)
        let slots = activeLayers.map {
            DanmakuLanePlanner.ActiveSlot(
                mode: $0.item.mode,
                lane: $0.lane,
                width: $0.size.width,
                startTime: $0.startTime,
                duration: $0.duration,
                span: $0.span
            )
        }
        guard let lane = DanmakuLanePlanner.pickLane(
            mode: item.mode,
            width: size.width,
            startTime: startTime,
            duration: duration,
            viewWidth: bounds.width,
            maxLanes: isFixed ? totalLanes : scrollMaxLanes,
            active: slots,
            totalLanes: totalLanes,
            preventOverlap: style.preventOverlap,
            span: span,
            preferredLane: preferredLane
        ) else { return nil }
        return (lane, span)
    }

    private func buildAttributedText(
        text: String,
        duplicateCount: Int,
        font: UIFont,
        color: UIColor,
        isStrokePass: Bool,
        centeredWrap: Bool
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = centeredWrap ? .center : .left
        paragraph.lineBreakMode = centeredWrap ? .byWordWrapping : .byClipping

        var mainAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph,
        ]

        if isStrokePass {
            switch style.strokeStyle {
            case .outline:
                let shadow = NSShadow()
                shadow.shadowColor = UIColor.black.withAlphaComponent(0.55)
                shadow.shadowBlurRadius = 2.0
                shadow.shadowOffset = CGSize(width: 0, height: 1)
                mainAttrs[.strokeColor] = UIColor.black.withAlphaComponent(0.88)
                mainAttrs[.strokeWidth] = 3.2
                mainAttrs[.shadow] = shadow
            case .heavy:
                let shadow = NSShadow()
                shadow.shadowColor = UIColor.black.withAlphaComponent(0.72)
                shadow.shadowBlurRadius = 2.5
                shadow.shadowOffset = CGSize(width: 0, height: 1.2)
                mainAttrs[.strokeColor] = UIColor.black.withAlphaComponent(0.96)
                mainAttrs[.strokeWidth] = 5.0
                mainAttrs[.shadow] = shadow
            case .shadow, .none:
                break
            }
        } else {
            mainAttrs[.foregroundColor] = color
            if style.strokeStyle == .shadow {
                let shadow = NSShadow()
                shadow.shadowColor = UIColor.black.withAlphaComponent(0.85)
                shadow.shadowBlurRadius = 3.5
                shadow.shadowOffset = CGSize(width: 0, height: 1.5)
                mainAttrs[.shadow] = shadow
            }
        }

        let result = NSMutableAttributedString(string: text, attributes: mainAttrs)

        if duplicateCount > 1 {
            let badgeFont = UIFont.monospacedDigitSystemFont(ofSize: max(10, font.pointSize * 0.8), weight: .bold)
            var badgeAttrs = mainAttrs
            badgeAttrs[.font] = badgeFont
            if !isStrokePass {
                badgeAttrs[.foregroundColor] = UIColor(red: 1.0, green: 0.90, blue: 0.45, alpha: 0.98)
            }
            result.append(NSAttributedString(string: " ×\(duplicateCount)", attributes: badgeAttrs))
        }

        return result
    }

    private func renderedImage(for item: Danmaku, text: String, duplicateCount: Int) -> UIImage? {
        let isFixed = item.mode == 4 || item.mode == 5
        let maxWidthBucket = isFixed ? Int(max(120, bounds.width - 24)) : 0
        var font = self.font(for: item)
        let cacheKey = "\(item.color)#\(Int(font.pointSize * 10))#\(style.strokeStyle.rawValue)#\(style.fontWeight.rawValue)#\(item.isSelf ? 1 : 0)#\(duplicateCount)#\(maxWidthBucket)#\(text)" as NSString
        if let cached = bitmapCache.object(forKey: cacheKey) {
            return cached
        }

        let color = UIColor(
            red: CGFloat((item.color >> 16) & 0xFF) / 255,
            green: CGFloat((item.color >> 8) & 0xFF) / 255,
            blue: CGFloat(item.color & 0xFF) / 255,
            alpha: 1
        )

        let padX: CGFloat = item.isSelf ? 10 : 5
        let padY: CGFloat = item.isSelf ? 6 : 5
        let needsStrokePass = style.strokeStyle == .outline || style.strokeStyle == .heavy

        var fillAttr = buildAttributedText(
            text: text,
            duplicateCount: duplicateCount,
            font: font,
            color: color,
            isStrokePass: false,
            centeredWrap: false
        )
        var singleLineSize = fillAttr.size()
        var drawRectSize = CGSize(width: ceil(singleLineSize.width), height: ceil(singleLineSize.height))
        var useMultilineWrap = false

        if isFixed, bounds.width > 0 {
            let maxTextWidth = max(100, bounds.width - 24 - padX * 2)
            if singleLineSize.width > maxTextWidth {
                let shrinkRatio = max(0.75, maxTextWidth / singleLineSize.width)
                font = self.font(for: item, scaleMultiplier: shrinkRatio)
                fillAttr = buildAttributedText(
                    text: text,
                    duplicateCount: duplicateCount,
                    font: font,
                    color: color,
                    isStrokePass: false,
                    centeredWrap: false
                )
                singleLineSize = fillAttr.size()
                if singleLineSize.width <= maxTextWidth {
                    drawRectSize = CGSize(width: ceil(singleLineSize.width), height: ceil(singleLineSize.height))
                } else {
                    useMultilineWrap = true
                    fillAttr = buildAttributedText(
                        text: text,
                        duplicateCount: duplicateCount,
                        font: font,
                        color: color,
                        isStrokePass: false,
                        centeredWrap: true
                    )
                    let maxHeight = ceil(font.lineHeight * 2.15)
                    let bounding = fillAttr.boundingRect(
                        with: CGSize(width: maxTextWidth, height: maxHeight),
                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                        context: nil
                    )
                    drawRectSize = CGSize(
                        width: min(maxTextWidth, ceil(bounding.width)),
                        height: min(maxHeight, ceil(bounding.height))
                    )
                }
            }
        }

        let strokeAttr = needsStrokePass
            ? buildAttributedText(
                text: text,
                duplicateCount: duplicateCount,
                font: font,
                color: color,
                isStrokePass: true,
                centeredWrap: useMultilineWrap
            )
            : nil

        let canvasSize = CGSize(
            width: drawRectSize.width + padX * 2,
            height: drawRectSize.height + padY * 2
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = max(2, traitCollection.displayScale)
        format.opaque = false

        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        let img = renderer.image { ctx in
            if item.isSelf {
                let borderRect = CGRect(origin: .zero, size: canvasSize).insetBy(dx: 1, dy: 1)
                let pill = UIBezierPath(roundedRect: borderRect, cornerRadius: borderRect.height / 2)
                UIColor.black.withAlphaComponent(0.35).setFill()
                pill.fill()
                UIColor.white.withAlphaComponent(0.88).setStroke()
                pill.lineWidth = 1.25
                pill.stroke()
            }
            ctx.cgContext.setLineJoin(.round)
            let targetRect = CGRect(x: padX, y: padY, width: drawRectSize.width, height: drawRectSize.height)
            if useMultilineWrap {
                strokeAttr?.draw(with: targetRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                fillAttr.draw(with: targetRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            } else {
                strokeAttr?.draw(at: targetRect.origin)
                fillAttr.draw(at: targetRect.origin)
            }
        }
        bitmapCache.setObject(img, forKey: cacheKey)
        return img
    }
}
