import AppKit
import ApplicationServices

/// The run-loop callback only invalidates data. AX reads can block for the target's
/// messaging timeout, including notifications caused by our own drag writes.
@MainActor
final class ActiveWindowAXObserver {
    enum Event {
        case movedOrResized(CGWindowID, CGRect)
        case titleChanged(CGWindowID, String)
        case destroyed(CGWindowID)
    }

    private let queue = DispatchQueue(label: "com.sunshow.windowgear.ax-observer", qos: .userInteractive)
    private var registration: DispatchWorkItem?
    private var observer: AXObserver?
    private var window: ManagedWindow?
    private var generation = 0
    private var readingFrame = false
    private var needsFrame = false
    private let shouldReadFrame: @MainActor (CGWindowID) -> Bool
    private let onEvent: @MainActor (Event) -> Void

    init(
        shouldReadFrame: @escaping @MainActor (CGWindowID) -> Bool,
        onEvent: @escaping @MainActor (Event) -> Void
    ) {
        self.shouldReadFrame = shouldReadFrame
        self.onEvent = onEvent
    }

    deinit {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    func observe(window: ManagedWindow) {
        guard self.window?.id != window.id || self.window?.capturedAt != window.capturedAt else { return }
        stop()
        self.window = window
        let revision = generation
        let registration = DispatchWorkItem { [weak self] in
            guard let self else { return }
            var newObserver: AXObserver?
            let err = AXObserverCreate(window.pid, { source, _, notification, refcon in
                guard let refcon else { return }
                // The source is installed exclusively on the main run loop.
                MainActor.assumeIsolated {
                    let owner = Unmanaged<ActiveWindowAXObserver>.fromOpaque(refcon).takeUnretainedValue()
                    guard owner.observer === source else { return }
                    owner.receive(notification as String)
                }
            }, &newObserver)
            guard err == .success, let obs = newObserver else { return }

            let context = Unmanaged.passUnretained(self).toOpaque()
            for name in [kAXWindowMovedNotification, kAXWindowResizedNotification,
                         kAXTitleChangedNotification, kAXUIElementDestroyedNotification] {
                AXObserverAddNotification(obs, window.axElement, name as CFString, context)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == revision else { return }
                self.observer = obs
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
            }
        }
        self.registration = registration
        queue.async(execute: registration)
    }

    private func receive(_ name: String) {
        guard let window else { return }
        switch name {
        case kAXUIElementDestroyedNotification:
            onEvent(.destroyed(window.id))
        case kAXTitleChangedNotification:
            let revision = generation
            queue.async { [weak self] in
                guard let title = AccessibilityBridge.copyString(window.axElement, attribute: kAXTitleAttribute as String),
                      !title.isEmpty else { return }
                DispatchQueue.main.async {
                    guard let self, self.generation == revision else { return }
                    self.onEvent(.titleChanged(window.id, title))
                }
            }
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            requestFrame(for: window)
        default:
            break
        }
    }

    private func requestFrame(for window: ManagedWindow) {
        guard shouldReadFrame(window.id) else { return }
        if readingFrame {
            needsFrame = true
            return
        }
        readingFrame = true
        let revision = generation
        queue.async { [weak self] in
            let frame = AccessibilityBridge.copyFrame(window.axElement)
            DispatchQueue.main.async {
                guard let self, self.generation == revision else { return }
                self.readingFrame = false
                if let frame, self.shouldReadFrame(window.id) {
                    self.onEvent(.movedOrResized(window.id, frame))
                }
                if self.needsFrame {
                    self.needsFrame = false
                    self.requestFrame(for: window)
                }
            }
        }
    }

    func stop() {
        generation &+= 1
        registration?.cancel()
        registration = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        // Releasing the observer unregisters its notifications without four synchronous AX calls.
        observer = nil
        window = nil
        readingFrame = false
        needsFrame = false
    }
}
