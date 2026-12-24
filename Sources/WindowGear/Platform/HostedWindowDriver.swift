import AppKit
import ApplicationServices

enum HostedFrameChange: Equatable, Sendable {
    case move
    case resize(keepOrigin: Bool)
    case present(knownSize: CGSize?)
}

/// Read back one window's AX geometry. Do not enumerate WindowServer's window
/// dictionaries to obtain position, size or ordering during interaction.
struct HostedWindowPlacement: Equatable, Sendable {
    let frame: CGRect

    func matches(_ target: CGRect) -> Bool {
        abs(frame.minX - target.minX) <= 2 && abs(frame.minY - target.minY) <= 2 &&
        abs(frame.width - target.width) <= 2 && abs(frame.height - target.height) <= 2
    }

    /// An app may constrain its size or stop at a display edge. Never follow
    /// a stale parking coordinate, an unrelated desktop position, or an empty frame.
    func canDisplay(in target: CGRect) -> Bool {
        guard !frame.isEmpty, !frame.isInfinite, frame.width > 1, frame.height > 1,
              !ScreenCoordinateConverter.isEffectivelyOffScreen(frame) else { return false }
        if matches(target) { return true }
        let overlap = frame.intersection(target)
        return !overlap.isNull && overlap.width >= min(frame.width, target.width) * 0.5 &&
            overlap.height >= min(frame.height, target.height) * 0.5
    }

    /// Check the visible part of the hosted surface. A small child sheet or
    /// popover can cover the center while the rest of the host is still exposed.
    func isExposed(
        windowID: CGWindowID, ignoring outgoing: Set<CGWindowID>,
        hitTest: (CGPoint, Int) -> Int
    ) -> Bool {
        let visible = ScreenCoordinateConverter.allScreensInQuartz()
            .map { $0.intersection(frame) }
            .filter { !$0.isNull && !$0.isEmpty }
            .max { $0.width * $0.height < $1.width * $1.height }
        guard let visible else { return false }
        let rect = ScreenCoordinateConverter.quartzToAppKit(visible)
        for ratio: CGFloat in [0.5, 0.15, 0.85] {
            let point = CGPoint(x: rect.minX + ratio * rect.width, y: rect.midY)
            var below = 0
            for _ in 0...outgoing.count {
                let hit = hitTest(point, below)
                if hit == Int(windowID) { return true }
                guard hit != below, let id = CGWindowID(exactly: hit), outgoing.contains(id) else { break }
                below = hit
            }
        }
        return false
    }
}

protocol HostedWindowDriving: Sendable {
    func apply(_ frame: CGRect, to window: ManagedWindow, change: HostedFrameChange)
    func raise(_ window: ManagedWindow, focus: Bool)
    func restore(_ window: ManagedWindow, to frame: CGRect) -> Bool
    @MainActor var frontmostPID: pid_t? { get }
    @MainActor func activate(_ window: ManagedWindow)
    func placement(of window: ManagedWindow) -> HostedWindowPlacement?
    @MainActor func isExposed(_ window: ManagedWindow, at frame: CGRect, ignoring outgoing: Set<CGWindowID>) -> Bool
}

struct SystemHostedWindowDriver: HostedWindowDriving {
    func apply(_ frame: CGRect, to window: ManagedWindow, change: HostedFrameChange) {
        let element = window.axElement
        switch change {
        case .move:
            AccessibilityBridge.setPosition(element, origin: frame.origin, interactive: true)
        case .resize(let keepOrigin):
            if !keepOrigin {
                AccessibilityBridge.setPosition(element, origin: frame.origin, interactive: true)
            }
            AccessibilityBridge.setSize(element, size: frame.size, interactive: true)
        case .present(let knownSize):
            // A tab may have been hidden or minimized since its last successful placement.
            AccessibilityBridge.unhideAppIfNeeded(pid: window.pid)
            AccessibilityBridge.unminimizeIfNeeded(element)
            // Bring a parked surface back onto the destination display before resizing it.
            AccessibilityBridge.setPosition(element, origin: frame.origin)
            let size = knownSize ?? AccessibilityBridge.copySize(element)
            if let size, abs(size.width - frame.width) <= 1.5, abs(size.height - frame.height) <= 1.5 {
                return
            }
            AccessibilityBridge.setSize(element, size: frame.size)
            AccessibilityBridge.setPosition(element, origin: frame.origin)
        }
    }

    func restore(_ window: ManagedWindow, to frame: CGRect) -> Bool {
        AccessibilityBridge.restoreFrame(window.axElement, frame: frame)
    }

    func raise(_ window: ManagedWindow, focus: Bool) {
        AccessibilityBridge.raise(window.axElement, focus: focus)
    }

    @MainActor var frontmostPID: pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    @MainActor func activate(_ window: ManagedWindow) {
        AccessibilityBridge.activateProcess(pid: window.pid, windowID: window.id)
    }

    func placement(of window: ManagedWindow) -> HostedWindowPlacement? {
        AccessibilityBridge.copyFrame(window.axElement).map(HostedWindowPlacement.init(frame:))
    }

    @MainActor
    func isExposed(_ window: ManagedWindow, at frame: CGRect, ignoring outgoing: Set<CGWindowID>) -> Bool {
        HostedWindowPlacement(frame: frame).isExposed(windowID: window.id, ignoring: outgoing) { point, below in
            NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: below)
        }
    }
}
