import AppKit
import ApplicationServices

/// Observes live move, resize, title-change, and destroy events on the currently active hosted window
/// so dragging/resizing the hosted window directly via its own native titlebar moves the container in lockstep.
@MainActor
final class ActiveWindowAXObserver {
    enum Event {
        case movedOrResized(CGWindowID, CGRect)
        case titleChanged(CGWindowID, String)
        case destroyed(CGWindowID)
    }

    private var observer: AXObserver?
    private var observedElement: AXUIElement?
    private var observedWindowID: CGWindowID = 0
    private let onEvent: @MainActor (Event) -> Void

    init(onEvent: @escaping @MainActor (Event) -> Void) {
        self.onEvent = onEvent
    }

    deinit {
        if let obs = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        }
    }

    func observe(window: ManagedWindow?) {
        stop()
        guard let window else { return }

        var newObserver: AXObserver?
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let err = AXObserverCreate(
            window.pid,
            { _, element, notification, refcon in
                guard let refcon else { return }
                let notifName = notification as String
                let owner = Unmanaged<ActiveWindowAXObserver>.fromOpaque(refcon).takeUnretainedValue()
                let wid = owner.observedWindowID
                guard wid != 0 else { return }

                if notifName == (kAXUIElementDestroyedNotification as String) {
                    Task { @MainActor in
                        owner.onEvent(.destroyed(wid))
                    }
                } else if notifName == (kAXTitleChangedNotification as String) {
                    let title = AccessibilityBridge.copyString(element, attribute: kAXTitleAttribute as String) ?? ""
                    Task { @MainActor in
                        if !title.isEmpty {
                            owner.onEvent(.titleChanged(wid, title))
                        }
                    }
                } else if notifName == (kAXWindowMovedNotification as String) || notifName == (kAXWindowResizedNotification as String) {
                    if let frame = AccessibilityBridge.copyFrame(element) {
                        Task { @MainActor in
                            owner.onEvent(.movedOrResized(wid, frame))
                        }
                    }
                }
            },
            &newObserver
        )

        guard err == .success, let obs = newObserver else { return }

        observedElement = window.axElement
        observedWindowID = window.id
        observer = obs

        AXObserverAddNotification(obs, window.axElement, kAXWindowMovedNotification as CFString, selfPtr)
        AXObserverAddNotification(obs, window.axElement, kAXWindowResizedNotification as CFString, selfPtr)
        AXObserverAddNotification(obs, window.axElement, kAXTitleChangedNotification as CFString, selfPtr)
        AXObserverAddNotification(obs, window.axElement, kAXUIElementDestroyedNotification as CFString, selfPtr)

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
    }

    func stop() {
        if let obs = observer {
            if let elem = observedElement {
                AXObserverRemoveNotification(obs, elem, kAXWindowMovedNotification as CFString)
                AXObserverRemoveNotification(obs, elem, kAXWindowResizedNotification as CFString)
                AXObserverRemoveNotification(obs, elem, kAXTitleChangedNotification as CFString)
                AXObserverRemoveNotification(obs, elem, kAXUIElementDestroyedNotification as CFString)
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        }
        observer = nil
        observedElement = nil
        observedWindowID = 0
    }
}
