import SwiftUI
import UIKit

enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case biliPink
    case oceanBlue
    case emerald
    case violet
    case amber
    case crimson
    case teal
    case graphite

    var id: String { rawValue }

    var title: String {
        switch self {
        case .biliPink: return "哔哩粉"
        case .oceanBlue: return "海蓝"
        case .emerald: return "森绿"
        case .violet: return "藤紫"
        case .amber: return "琥珀"
        case .crimson: return "绯红"
        case .teal: return "青黛"
        case .graphite: return "石板"
        }
    }

    private var lightRGB: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .biliPink: return (0.839, 0.200, 0.424)
        case .oceanBlue: return (0.000, 0.478, 0.902)
        case .emerald: return (0.071, 0.588, 0.416)
        case .violet: return (0.435, 0.259, 0.824)
        case .amber: return (0.847, 0.424, 0.000)
        case .crimson: return (0.796, 0.141, 0.173)
        case .teal: return (0.000, 0.525, 0.569)
        case .graphite: return (0.290, 0.345, 0.416)
        }
    }

    private var darkRGB: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .biliPink: return (1.000, 0.531, 0.680)
        case .oceanBlue: return (0.320, 0.660, 1.000)
        case .emerald: return (0.263, 0.808, 0.608)
        case .violet: return (0.682, 0.537, 1.000)
        case .amber: return (1.000, 0.682, 0.259)
        case .crimson: return (1.000, 0.420, 0.447)
        case .teal: return (0.278, 0.788, 0.820)
        case .graphite: return (0.667, 0.725, 0.800)
        }
    }

    var uiColor: UIColor {
        let light = lightRGB
        let dark = darkRGB
        return UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
        }
    }

    var color: Color {
        Color(uiColor: uiColor)
    }

    static func resolved(_ rawValue: String) -> AppTheme {
        AppTheme(rawValue: rawValue) ?? .biliPink
    }
}

@MainActor
@Observable
final class ThemeStore {
    static let shared = ThemeStore()
    static let storageKey = "appTheme"

    var selected: AppTheme {
        didSet {
            UserDefaults.standard.set(selected.rawValue, forKey: Self.storageKey)
            applyTintToWindows()
        }
    }

    var color: Color {
        selected.color
    }

    private init() {
        let raw = UserDefaults.standard.string(forKey: Self.storageKey) ?? ""
        selected = AppTheme.resolved(raw)
        applyTintToWindows()
    }

    func applyTintToWindows() {
        let tint = selected.uiColor
        UIView.appearance().tintColor = tint
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.tintColor = tint
            }
        }
    }
}
