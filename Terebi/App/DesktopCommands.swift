#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

struct DesktopNavigationActions {
    let navigate: (AppTab) -> Void
    let openLink: () -> Void
}

private struct DesktopNavigationKey: FocusedValueKey {
    typealias Value = DesktopNavigationActions
}

extension FocusedValues {
    var desktopNavigation: DesktopNavigationActions? {
        get { self[DesktopNavigationKey.self] }
        set { self[DesktopNavigationKey.self] = newValue }
    }
}

struct DesktopCommands: Commands {
    @FocusedValue(\.desktopNavigation) private var actions

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开 B 站链接…") { actions?.openLink() }
                .keyboardShortcut("o")
                .disabled(actions == nil)
        }
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { actions?.navigate(.settings) }
                .keyboardShortcut(",")
                .disabled(actions == nil)
        }
        CommandMenu("导航") {
            Group {
                Button("首页") { actions?.navigate(.home) }.keyboardShortcut("1")
                Button("动态") { actions?.navigate(.dynamics) }.keyboardShortcut("2")
                Button("搜索") { actions?.navigate(.search) }.keyboardShortcut("f")
                Divider()
                Button("离线缓存") { actions?.navigate(.downloads) }.keyboardShortcut("j")
                Button("私信") { actions?.navigate(.messages) }.keyboardShortcut("m", modifiers: [.command, .shift])
                Button("收到的分享") { actions?.navigate(.sharedLinks) }
            }
            .disabled(actions == nil)
        }
    }
}

struct DesktopWindowConfiguration: UIViewRepresentable {
    func makeUIView(context: Context) -> WindowView { WindowView() }
    func updateUIView(_ uiView: WindowView, context: Context) { uiView.configure() }

    final class WindowView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            configure()
        }

        func configure() {
            guard let scene = window?.windowScene else { return }
            scene.sizeRestrictions?.minimumSize = CGSize(width: 720, height: 520)
            scene.title = "Terebi"
        }
    }
}
#endif
