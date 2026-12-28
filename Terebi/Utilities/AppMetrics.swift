import CoreGraphics
import Observation
import SwiftUI

enum AppMetrics {
    static let panelRadius: CGFloat = 20
    static let cardRadius: CGFloat = 14
    static let mediaRadius: CGFloat = 12
    static let controlRadius: CGFloat = 12
    static let compactRadius: CGFloat = 10

    static let pageMargin: CGFloat = 16
    static let regularPageMargin: CGFloat = 24
    static let itemSpacing: CGFloat = 12
    static let regularItemSpacing: CGFloat = 18
    static let compactSpacing: CGFloat = 8
    static let minTouchTarget: CGFloat = 44
    static let hairline: CGFloat = 0.5

    static let readableContentWidth: CGFloat = 760
    static let wideHeaderMaxWidth: CGFloat = 960
    static let playerSplitMinWidth: CGFloat = 900
    static let masterDetailMinWidth: CGFloat = 760

    static func horizontalPadding(isRegular: Bool) -> CGFloat {
        isRegular ? regularPageMargin : pageMargin
    }

    static func gridSpacing(isRegular: Bool) -> CGFloat {
        isRegular ? regularItemSpacing : itemSpacing
    }

    static func videoGridColumns(isRegular: Bool) -> [GridItem] {
        [
            GridItem(
                .adaptive(minimum: isRegular ? 220 : 160, maximum: isRegular ? 320 : 240),
                spacing: gridSpacing(isRegular: isRegular),
                alignment: .top
            ),
        ]
    }

    static func compactVideoGridColumns(isRegular: Bool) -> [GridItem] {
        [
            GridItem(
                .adaptive(minimum: isRegular ? 240 : 160, maximum: isRegular ? 360 : 240),
                spacing: isRegular ? 16 : itemSpacing,
                alignment: .top
            ),
        ]
    }

    static func posterGridColumns(isRegular: Bool) -> [GridItem] {
        [
            GridItem(
                .adaptive(minimum: isRegular ? 148 : 110, maximum: isRegular ? 200 : 160),
                spacing: gridSpacing(isRegular: isRegular),
                alignment: .top
            ),
        ]
    }

    static func userGridColumns(isRegular: Bool) -> [GridItem] {
        [
            GridItem(
                .adaptive(minimum: isRegular ? 280 : 240, maximum: isRegular ? 420 : 360),
                spacing: isRegular ? 14 : itemSpacing,
                alignment: .top
            ),
        ]
    }

    static func episodeGridColumns(isRegular: Bool) -> [GridItem] {
        [
            GridItem(
                .adaptive(minimum: isRegular ? 240 : 160, maximum: isRegular ? 360 : 260),
                spacing: isRegular ? 12 : compactSpacing,
                alignment: .top
            ),
        ]
    }
}

enum ViewportWidthTier: Equatable {
    case compact
    case medium
    case wide
    case extraWide

    init(width: CGFloat) {
        switch width {
        case ..<600:
            self = .compact
        case 600..<AppMetrics.playerSplitMinWidth:
            self = .medium
        case AppMetrics.playerSplitMinWidth..<1180:
            self = .wide
        default:
            self = .extraWide
        }
    }

    var usesSplitPlayer: Bool {
        self == .wide || self == .extraWide
    }

    var playerSidebarWidth: CGFloat {
        self == .extraWide ? 400 : 360
    }

    var usesTwoColumnRelated: Bool {
        self == .medium || self == .extraWide
    }
}

@MainActor
@Observable
final class AdaptiveViewport {
    private(set) var tier: ViewportWidthTier = .compact
    private(set) var usesMasterDetail = false

    func update(tier: ViewportWidthTier, usesMasterDetail: Bool) {
        if self.tier != tier {
            self.tier = tier
        }
        if self.usesMasterDetail != usesMasterDetail {
            self.usesMasterDetail = usesMasterDetail
        }
    }
}

private struct ViewportTrackingModifier: ViewModifier {
    let viewport: AdaptiveViewport

    private struct Snapshot: Equatable {
        let tier: ViewportWidthTier
        let usesMasterDetail: Bool
    }

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Snapshot.self) { proxy in
            Snapshot(
                tier: ViewportWidthTier(width: proxy.size.width),
                usesMasterDetail: proxy.size.width >= AppMetrics.masterDetailMinWidth
            )
        } action: { snapshot in
            viewport.update(tier: snapshot.tier, usesMasterDetail: snapshot.usesMasterDetail)
        }
    }
}

struct CompactStatLabel: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
            Text(text)
        }
    }
}

struct CardPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

extension View {
    func hairlineBorder(cornerRadius: CGFloat, opacity: Double = 0.08) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(opacity), lineWidth: AppMetrics.hairline)
        }
    }

    func hairlineCircleBorder(opacity: Double = 0.08) -> some View {
        overlay {
            Circle()
                .strokeBorder(Color.primary.opacity(opacity), lineWidth: AppMetrics.hairline)
        }
    }

    func contentCard(
        cornerRadius: CGFloat = AppMetrics.cardRadius,
        padding: CGFloat = 12,
        backgroundColor: Color = Color(uiColor: .secondarySystemBackground)
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self.padding(padding)
            .background(backgroundColor, in: shape)
            .hairlineBorder(cornerRadius: cornerRadius, opacity: 0.08)
            .containerShape(shape)
    }

    func trackAdaptiveViewport(_ viewport: AdaptiveViewport) -> some View {
        modifier(ViewportTrackingModifier(viewport: viewport))
    }

    func readableColumn(maxWidth: CGFloat = AppMetrics.readableContentWidth) -> some View {
        frame(maxWidth: maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
    }
}
