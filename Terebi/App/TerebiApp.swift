import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientation: UIInterfaceOrientationMask?

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if let orientation = Self.orientation {
            return orientation
        }
        if UIDevice.current.userInterfaceIdiom == .pad {
            return .all
        }
        return .allButUpsideDown
    }
}

@main
struct TerebiApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var auth = AuthStore.shared
    @State private var history = HistoryStore.shared
    @State private var theme = ThemeStore.shared

    init() {
        URLCache.shared = URLCache(
            memoryCapacity: 64 * 1024 * 1024,
            diskCapacity: PlayerSettings.cacheLimitMB * 1024 * 1024
        )
    }

    var body: some Scene {
        WindowGroup {
            content
                .environment(auth)
                .environment(history)
                .environment(theme)
                .tint(theme.color)
        }
        #if targetEnvironment(macCatalyst)
        .defaultSize(width: 1100, height: 760)
        .commands { DesktopCommands() }
        #endif
    }

    @ViewBuilder
    private var content: some View {
        #if DEBUG
        if let bvid = debugBVID {
            NavigationStack {
                PlayerView(card: VideoCard(
                    bvid: bvid,
                    title: "调试视频",
                    coverURL: nil,
                    duration: 0,
                    ownerName: "",
                    ownerFaceURL: nil,
                    views: 0,
                    danmakus: 0
                ))
            }
        } else {
            RootView()
        }
        #else
        RootView()
        #endif
    }

    private var debugBVID: String? {
        let value = ProcessInfo.processInfo.environment["DEBUG_BVID"]
            ?? UserDefaults.standard.string(forKey: "DEBUG_BVID")
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
