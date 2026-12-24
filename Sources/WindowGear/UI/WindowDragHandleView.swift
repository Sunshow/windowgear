import AppKit
import SwiftUI

/// AppKit background drag surface placed behind empty header/tabbar regions.
/// Uses global NSEvent.mouseLocation tracking so SwiftUI Buttons in front receive instant first-mouse clicks
/// while dragging empty chrome moves the container + hosted window in 1:1 lockstep without ghosting.
struct WindowDragHandleView: NSViewRepresentable {
    @ObservedObject var store: WorkspaceStore

    func makeNSView(context: Context) -> DragSurfaceNSView {
        let view = DragSurfaceNSView()
        view.store = store
        return view
    }

    func updateNSView(_ nsView: DragSurfaceNSView, context: Context) {
        nsView.store = store
    }

    final class DragSurfaceNSView: NSView {
        weak var store: WorkspaceStore?
        private var pendingNativeWindowDrag = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override func mouseDown(with event: NSEvent) {
            pendingNativeWindowDrag = false
            guard let win = window, let store else { return }

            if event.clickCount >= 2 {
                store.triggerZoomButton()
                return
            }

            // When no external window is currently displayed in the transparent viewport cutout,
            // defer to `mouseDragged` and hand off directly to macOS WindowServer (`win.performDrag`)
            // so dragging is 100% native 120Hz compositor-driven while preserving reliable double-click zoom.
            if !store.shouldUseTransparentViewportCutout {
                pendingNativeWindowDrag = true
                return
            }

            runHostedWindowLockstepDrag(in: win, store: store)
        }

        override func mouseDragged(with event: NSEvent) {
            guard pendingNativeWindowDrag, let win = window else { return }
            pendingNativeWindowDrag = false

            if let store, store.shouldUseTransparentViewportCutout {
                runHostedWindowLockstepDrag(in: win, store: store)
            } else {
                win.performDrag(with: event)
            }
        }

        override func mouseUp(with event: NSEvent) {
            pendingNativeWindowDrag = false
        }

        private func runHostedWindowLockstepDrag(in win: NSWindow, store: WorkspaceStore) {
            let startMouse = NSEvent.mouseLocation
            let startFrame = win.frame
            var didDrag = false
            NSEvent.isMouseCoalescingEnabled = true

            win.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { trackedEvent, stop in
                guard let trackedEvent else {
                    stop.pointee = true
                    return
                }

                switch trackedEvent.type {
                case .leftMouseDragged:
                    let currentMouse = NSEvent.mouseLocation
                    let dx = currentMouse.x - startMouse.x
                    let dy = currentMouse.y - startMouse.y
                    if !didDrag {
                        if hypot(dx, dy) < 1.0 {
                            return
                        }
                        didDrag = true
                        store.beginInteractiveContainerTransform()
                    }
                    var proposed = startFrame
                    proposed.origin.x = round(startFrame.origin.x + dx)
                    proposed.origin.y = round(startFrame.origin.y + dy)
                    store.updateInteractiveContainerMove(proposedContainerAppKitFrame: proposed)

                case .leftMouseUp:
                    if didDrag {
                        store.endInteractiveContainerTransform()
                    }
                    stop.pointee = true

                default:
                    break
                }
            }
        }
    }
}
