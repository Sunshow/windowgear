import AppKit
import SwiftUI

/// AppKit click & context-menu overlay that guarantees single-click response (`acceptsFirstMouse -> true`)
/// inside non-activating panels and ScrollViews, even while a third-party hosted app holds focus.
struct FirstMouseClickSurface: NSViewRepresentable {
    struct ContextAction {
        let title: String
        let isDestructive: Bool
        let handler: () -> Void

        init(_ title: String, isDestructive: Bool = false, handler: @escaping () -> Void) {
            self.title = title
            self.isDestructive = isDestructive
            self.handler = handler
        }
    }

    let onClick: () -> Void
    var contextActions: [ContextAction] = []

    func makeNSView(context: Context) -> ClickableNSView {
        let view = ClickableNSView()
        view.onClick = onClick
        view.contextActions = contextActions
        return view
    }

    func updateNSView(_ nsView: ClickableNSView, context: Context) {
        nsView.onClick = onClick
        nsView.contextActions = contextActions
    }

    final class ClickableNSView: NSView {
        var onClick: (() -> Void)?
        var contextActions: [ContextAction] = []

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) && !contextActions.isEmpty {
                presentContextMenu(with: event)
                return
            }

            guard let win = window else {
                onClick?()
                return
            }

            let hitBounds = bounds.insetBy(dx: -6, dy: -6)
            win.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { [weak self] tracked, stop in
                guard let self, let tracked else {
                    stop.pointee = true
                    return
                }
                if tracked.type == .leftMouseUp {
                    let upLocal = self.convert(tracked.locationInWindow, from: nil)
                    if hitBounds.contains(upLocal) {
                        self.onClick?()
                    }
                    stop.pointee = true
                }
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            guard !contextActions.isEmpty else {
                super.rightMouseDown(with: event)
                return
            }
            presentContextMenu(with: event)
        }

        private func presentContextMenu(with event: NSEvent) {
            let menu = NSMenu()
            menu.appearance = NSAppearance(named: .darkAqua)
            for (idx, action) in contextActions.enumerated() {
                if action.isDestructive && idx > 0 {
                    menu.addItem(NSMenuItem.separator())
                }
                let item = NSMenuItem(title: action.title, action: #selector(invokeContextAction(_:)), keyEquivalent: "")
                item.target = self
                item.tag = idx
                menu.addItem(item)
            }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func invokeContextAction(_ sender: NSMenuItem) {
            let idx = sender.tag
            guard contextActions.indices.contains(idx) else { return }
            contextActions[idx].handler()
        }
    }
}
