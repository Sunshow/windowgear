import AppKit
import SwiftUI

/// Empty regions behind the sidebar and tab bar controls.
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
        private var pendingNativeWindowDrag: NSEvent?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            pendingNativeWindowDrag = nil
            guard let window, let store else { return }
            if event.clickCount >= 2 {
                store.triggerZoomButton()
            } else if store.shouldUseTransparentViewportCutout {
                window.trackHostedMove(from: event, store: store)
            } else {
                // Defer until the first drag so a double click still zooms.
                pendingNativeWindowDrag = event
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down = pendingNativeWindowDrag else { return }
            pendingNativeWindowDrag = nil
            window?.performDrag(with: down)
        }

        override func mouseUp(with event: NSEvent) {
            pendingNativeWindowDrag = nil
        }
    }
}

extension NSWindow {
    func trackHostedMove(from event: NSEvent, store: WorkspaceStore) {
        trackContainerTransform(from: event, store: store) { initial, dx, dy in
            var rect = initial
            rect.origin = CGPoint(x: round(initial.minX + dx), y: round(initial.minY + dy))
            store.updateInteractiveContainerMove(proposedContainerAppKitFrame: rect)
        }
    }

    /// Anchor to the original press, even if the main thread received it late.
    /// Sample again at mouse-up so the final coalesced movement is never lost.
    func trackContainerTransform(
        from event: NSEvent, store: WorkspaceStore,
        update: (CGRect, CGFloat, CGFloat) -> Void
    ) {
        let start = event.cgEvent?.unflippedLocation ?? convertPoint(toScreen: event.locationInWindow)
        let initial = frame
        var started = false
        defer {
            if started { store.endInteractiveContainerTransform() }
        }
        trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration,
                    mode: .eventTracking) { tracked, stop in
            guard let tracked else {
                stop.pointee = true
                return
            }
            let released = tracked.type == .leftMouseUp
            if released { stop.pointee = true }
            // A fast flick can leave the pointer far beyond its release point
            // by the time the event is delivered. During tracking use the
            // latest pointer, then finish at the event's global coordinate.
            let cursor = released ? (tracked.cgEvent?.unflippedLocation ?? NSEvent.mouseLocation) : NSEvent.mouseLocation
            let dx = cursor.x - start.x
            let dy = cursor.y - start.y
            if !started {
                guard tracked.type == .leftMouseDragged, hypot(dx, dy) >= 1 else { return }
                started = true
                store.beginInteractiveContainerTransform()
            }
            update(initial, dx, dy)
        }
    }
}
