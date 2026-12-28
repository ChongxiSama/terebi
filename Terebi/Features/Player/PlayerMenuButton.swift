import SwiftUI
import UIKit

enum PlayerMenuItem {
    case action(String, icon: String? = nil, selected: Bool = false, enabled: Bool = true, perform: @MainActor () -> Void)
    case submenu(String, icon: String, children: [PlayerMenuItem])

    @MainActor
    var element: UIMenuElement {
        switch self {
        case let .action(title, icon, selected, enabled, perform):
            return UIAction(
                title: title,
                image: icon.flatMap { UIImage(systemName: $0) },
                attributes: enabled ? [] : .disabled,
                state: selected ? .on : .off
            ) { _ in
                perform()
            }
        case let .submenu(title, icon, children):
            return UIMenu(title: title, image: UIImage(systemName: icon), children: children.map { $0.element })
        }
    }
}

struct PlayerMenuButton: UIViewRepresentable {
    let title: String
    let onMenuChange: ((ObjectIdentifier, Bool) -> Void)?
    let items: @MainActor () -> [PlayerMenuItem]

    final class Button: UIButton {
        var onMenuChange: ((ObjectIdentifier, Bool) -> Void)?
        var items: (@MainActor () -> [PlayerMenuItem])?
        var isPresenting = false

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            isPresenting = true
            onMenuChange?(ObjectIdentifier(self), true)
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            isPresenting = false
            onMenuChange?(ObjectIdentifier(self), false)
        }
    }

    func makeUIView(context: Context) -> Button {
        let button = Button(frame: .zero)
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak button] completion in
                completion((button?.items?() ?? []).map { $0.element })
            }
        ])
        return button
    }

    func updateUIView(_ button: Button, context: Context) {
        button.accessibilityLabel = title
        button.onMenuChange = onMenuChange
        button.items = items
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Button, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleUIView(_ button: Button, coordinator: ()) {
        if button.isPresenting, let notify = button.onMenuChange {
            let id = ObjectIdentifier(button)
            Task { @MainActor in notify(id, false) }
        }
        button.onMenuChange = nil
        button.items = nil
    }
}
