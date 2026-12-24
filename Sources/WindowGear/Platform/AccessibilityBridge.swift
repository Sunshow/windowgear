import AppKit
import ApplicationServices
import Darwin

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ wid: UnsafeMutablePointer<CGWindowID>) -> AXError

private struct LegacyProcessSerialNumber {
    var highLongOfPSN: UInt32 = 0
    var lowLongOfPSN: UInt32 = 0
}

private enum SkyLightFocusBridge {
    typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32
    typealias SLPSSetFrontProcessWithOptionsFn = @convention(c) (
        UnsafeMutableRawPointer,
        UInt32,
        UInt32
    ) -> Int32

    private static let kCPSUserGenerated: UInt32 = 0x200

    private static let getProcessForPID: GetProcessForPIDFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let sym = dlsym(handle, "GetProcessForPID") else {
            return nil
        }
        return unsafeBitCast(sym, to: GetProcessForPIDFn.self)
    }()

    private static let setFrontProcessWithOptions: SLPSSetFrontProcessWithOptionsFn? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let sym = dlsym(handle, "_SLPSSetFrontProcessWithOptions") else {
            return nil
        }
        return unsafeBitCast(sym, to: SLPSSetFrontProcessWithOptionsFn.self)
    }()

    @discardableResult
    static func forceFocusProcessWindow(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let getPSN = getProcessForPID,
              let setFront = setFrontProcessWithOptions else {
            return false
        }
        var psn = LegacyProcessSerialNumber()
        return withUnsafeMutableBytes(of: &psn) { rawBuf in
            guard let base = rawBuf.baseAddress else { return false }
            guard getPSN(pid, base) == 0 else { return false }
            return setFront(base, windowID, kCPSUserGenerated) == 0
        }
    }
}

enum AccessibilityBridge {
    private static let defaultTimeoutSeconds: Float = 0.25
    private static let interactiveDragTimeoutSeconds: Float = 0.08

    static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            let options = [key: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    static func openSystemAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func appGroupID(bundleIdentifier: String?, pid: pid_t) -> String {
        if let bundleID = RemoteStreamDetector.normalizedBundleIdentifier(bundleIdentifier), !bundleID.isEmpty {
            return bundleID
        }
        return "pid:\(pid)"
    }

    static func appIcon(for app: NSRunningApplication) -> NSImage {
        if let icon = app.icon {
            return icon
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    // MARK: - AX Attribute Helpers

    static func configureTimeout(_ element: AXUIElement, seconds: Float = defaultTimeoutSeconds) {
        AXUIElementSetMessagingTimeout(element, seconds)
    }

    static func copyString(_ element: AXUIElement, attribute: String) -> String? {
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &ref)
        guard err == .success, let str = ref as? String else { return nil }
        return str
    }

    static func copyBool(_ element: AXUIElement, attribute: String) -> Bool? {
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &ref)
        guard err == .success, let num = ref as? NSNumber else { return nil }
        return num.boolValue
    }

    static func copyPosition(_ element: AXUIElement) -> CGPoint? {
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &ref)
        guard err == .success, let val = ref, CFGetTypeID(val) == AXValueGetTypeID() else {
            return nil
        }
        let axVal = val as! AXValue
        var point = CGPoint.zero
        guard AXValueGetValue(axVal, .cgPoint, &point) else { return nil }
        return point
    }

    static func copySize(_ element: AXUIElement) -> CGSize? {
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &ref)
        guard err == .success, let val = ref, CFGetTypeID(val) == AXValueGetTypeID() else {
            return nil
        }
        let axVal = val as! AXValue
        var size = CGSize.zero
        guard AXValueGetValue(axVal, .cgSize, &size) else { return nil }
        return size
    }

    static func copyFrame(_ element: AXUIElement) -> CGRect? {
        guard let origin = copyPosition(element), let size = copySize(element) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    static func windowID(for element: AXUIElement, pid: pid_t, fallbackFrame: CGRect?, fallbackTitle: String?) -> CGWindowID? {
        var wid: CGWindowID = 0
        let err = _AXUIElementGetWindow(element, &wid)
        if err == .success, wid != 0 {
            return wid
        }

        guard let infoList = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for entry in infoList {
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let number = entry[kCGWindowNumber as String] as? UInt32 else {
                continue
            }
            if let title = fallbackTitle, !title.isEmpty,
               let cgName = entry[kCGWindowName as String] as? String,
               cgName == title {
                return number
            }
            if let frame = fallbackFrame,
               let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
               let bounds = CGRect(dictionaryRepresentation: boundsDict),
               abs(bounds.minX - frame.minX) < 4,
               abs(bounds.minY - frame.minY) < 4,
               abs(bounds.width - frame.width) < 4 {
                return number
            }
        }
        return nil
    }

    static func isWindowAlive(_ element: AXUIElement, expectedWindowID: CGWindowID) -> Bool {
        configureTimeout(element)
        var wid: CGWindowID = 0
        if _AXUIElementGetWindow(element, &wid) == .success, wid == expectedWindowID {
            return copyString(element, attribute: kAXRoleAttribute as String) != nil
        }
        return copyPosition(element) != nil
    }

    static func isStandardManageableWindow(_ element: AXUIElement) -> Bool {
        configureTimeout(element)
        guard copyString(element, attribute: kAXRoleAttribute as String) == (kAXWindowRole as String) else {
            return false
        }
        let subrole = copyString(element, attribute: kAXSubroleAttribute as String)
        guard subrole == (kAXStandardWindowSubrole as String) else {
            return false
        }
        if let size = copySize(element), (size.width < 160 || size.height < 100) {
            return false
        }
        return true
    }

    // MARK: - Window Discovery

    static func discoverWindows(
        excludingPIDs: Set<pid_t>,
        excludingWindowIDs: Set<CGWindowID> = []
    ) -> [DiscoveredAppSection] {
        let runningApps = NSWorkspace.shared.runningApplications.filter { app in
            !app.isTerminated &&
            app.activationPolicy == .regular &&
            !excludingPIDs.contains(app.processIdentifier)
        }

        var sectionsByGroup: [String: DiscoveredAppSection] = [:]
        var orderedGroupIDs: [String] = []

        for app in runningApps {
            let pid = app.processIdentifier
            let appElem = AXUIElementCreateApplication(pid)
            configureTimeout(appElem)

            var windowsRef: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &windowsRef)
            guard err == .success, let axWindows = windowsRef as? [AXUIElement], !axWindows.isEmpty else {
                continue
            }

            let appName = app.localizedName ?? app.bundleIdentifier ?? "App (\(pid))"
            let normalizedBundleID = RemoteStreamDetector.normalizedBundleIdentifier(app.bundleIdentifier)
            let isDockProxy = RemoteStreamDetector.isOpenUUDockProxy(
                bundleIdentifier: app.bundleIdentifier,
                bundleURL: app.bundleURL
            )
            let groupID = appGroupID(bundleIdentifier: normalizedBundleID, pid: pid)
            let icon = appIcon(for: app)

            var discovered: [DiscoveredWindow] = []
            for (index, winElem) in axWindows.enumerated() {
                guard isStandardManageableWindow(winElem) else { continue }
                let frame = copyFrame(winElem) ?? .zero
                let rawTitle = copyString(winElem, attribute: kAXTitleAttribute as String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard let wid = windowID(for: winElem, pid: pid, fallbackFrame: frame, fallbackTitle: rawTitle),
                      !excludingWindowIDs.contains(wid) else {
                    continue
                }

                let isMinimized = copyBool(winElem, attribute: kAXMinimizedAttribute as String) ?? false
                let displayTitle = rawTitle.isEmpty ? "\(appName) 窗口 #\(index + 1)" : rawTitle
                let isRemoteStream = RemoteStreamDetector.isRemoteStreamWindow(
                    bundleIdentifier: app.bundleIdentifier,
                    bundleURL: app.bundleURL,
                    appName: appName,
                    windowTitle: rawTitle
                )

                discovered.append(
                    DiscoveredWindow(
                        id: wid,
                        pid: pid,
                        appGroupID: groupID,
                        bundleIdentifier: normalizedBundleID,
                        appName: appName,
                        title: displayTitle,
                        frame: frame,
                        isMinimized: isMinimized,
                        isRemoteStreamWindow: isRemoteStream,
                        axElement: winElem
                    )
                )
            }

            if !discovered.isEmpty {
                if var existing = sectionsByGroup[groupID] {
                    existing = DiscoveredAppSection(
                        id: existing.id,
                        pid: existing.pid,
                        appName: existing.appName,
                        icon: existing.icon,
                        isRemoteStreamApp: existing.isRemoteStreamApp || isDockProxy,
                        windows: existing.windows + discovered
                    )
                    sectionsByGroup[groupID] = existing
                } else {
                    orderedGroupIDs.append(groupID)
                    sectionsByGroup[groupID] = DiscoveredAppSection(
                        id: groupID,
                        pid: pid,
                        appName: appName,
                        icon: icon,
                        isRemoteStreamApp: isDockProxy,
                        windows: discovered
                    )
                }
            }
        }

        return orderedGroupIDs
            .compactMap { sectionsByGroup[$0] }
            .sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }

    static func focusedExternalWindow(selfPID: pid_t) -> DiscoveredWindow? {
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.processIdentifier != selfPID,
              frontApp.activationPolicy == .regular else {
            return nil
        }
        return focusedWindow(of: frontApp)
    }

    static func focusedWindow(of app: NSRunningApplication) -> DiscoveredWindow? {
        let pid = app.processIdentifier
        let appElem = AXUIElementCreateApplication(pid)
        configureTimeout(appElem)

        var focusedRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &focusedRef)
        guard err == .success, let winObj = focusedRef, CFGetTypeID(winObj) == AXUIElementGetTypeID() else {
            return nil
        }
        let winElem = winObj as! AXUIElement
        guard isStandardManageableWindow(winElem) else { return nil }

        let frame = copyFrame(winElem) ?? .zero
        let rawTitle = copyString(winElem, attribute: kAXTitleAttribute as String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let wid = windowID(for: winElem, pid: pid, fallbackFrame: frame, fallbackTitle: rawTitle) else {
            return nil
        }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "App (\(pid))"
        let normalizedBundleID = RemoteStreamDetector.normalizedBundleIdentifier(app.bundleIdentifier)
        let groupID = appGroupID(bundleIdentifier: normalizedBundleID, pid: pid)
        let isMinimized = copyBool(winElem, attribute: kAXMinimizedAttribute as String) ?? false
        let isRemoteStream = RemoteStreamDetector.isRemoteStreamWindow(
            bundleIdentifier: app.bundleIdentifier,
            bundleURL: app.bundleURL,
            appName: appName,
            windowTitle: rawTitle
        )

        return DiscoveredWindow(
            id: wid,
            pid: pid,
            appGroupID: groupID,
            bundleIdentifier: normalizedBundleID,
            appName: appName,
            title: rawTitle.isEmpty ? appName : rawTitle,
            frame: frame,
            isMinimized: isMinimized,
            isRemoteStreamWindow: isRemoteStream,
            axElement: winElem
        )
    }

    // MARK: - Window Mutation

    static func unminimizeIfNeeded(_ element: AXUIElement) {
        configureTimeout(element)
        if copyBool(element, attribute: kAXMinimizedAttribute as String) == true {
            AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
    }

    static func unhideAppIfNeeded(pid: pid_t) {
        if let app = NSRunningApplication(processIdentifier: pid), app.isHidden {
            app.unhide()
        }
    }

    static func setPosition(_ element: AXUIElement, origin: CGPoint, interactive: Bool = false) {
        configureTimeout(element, seconds: interactive ? interactiveDragTimeoutSeconds : defaultTimeoutSeconds)
        var pt = origin
        if let axPos = AXValueCreate(.cgPoint, &pt) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, axPos)
        }
    }

    static func setSize(_ element: AXUIElement, size: CGSize, interactive: Bool = false) {
        configureTimeout(element, seconds: interactive ? interactiveDragTimeoutSeconds : defaultTimeoutSeconds)
        var sz = size
        if let axSize = AXValueCreate(.cgSize, &sz) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, axSize)
        }
    }

    /// Sets window frame using minimal AX IPC round-trips during interactive gestures and Size -> Position -> Size
    /// for cross-display programmatic placement, returning actual post-clamp frame.
    @discardableResult
    static func setFrame(
        _ element: AXUIElement,
        frame: CGRect,
        skipSizeIfMatching knownSize: CGSize? = nil,
        skipPositionIfMatching knownOrigin: CGPoint? = nil,
        interactive: Bool = false
    ) -> CGRect {
        configureTimeout(element, seconds: interactive ? interactiveDragTimeoutSeconds : defaultTimeoutSeconds)
        if !interactive {
            unminimizeIfNeeded(element)
        }

        let sizeAlreadyMatches: Bool
        if let ks = knownSize {
            sizeAlreadyMatches = abs(ks.width - frame.width) <= 1.5 && abs(ks.height - frame.height) <= 1.5
        } else if let cs = copySize(element) {
            sizeAlreadyMatches = abs(cs.width - frame.width) <= 1.5 && abs(cs.height - frame.height) <= 1.5
        } else {
            sizeAlreadyMatches = false
        }

        if sizeAlreadyMatches {
            setPosition(element, origin: frame.origin, interactive: interactive)
            if let actualOrigin = copyPosition(element) {
                return CGRect(origin: actualOrigin, size: knownSize ?? frame.size)
            }
            return frame
        } else if interactive {
            let originAlreadyMatches: Bool
            if let ko = knownOrigin {
                originAlreadyMatches = abs(ko.x - frame.origin.x) <= 1.0 && abs(ko.y - frame.origin.y) <= 1.0
            } else {
                originAlreadyMatches = false
            }

            if originAlreadyMatches {
                // Right / bottom / bottom-right interactive resize: top-left Quartz origin is unchanged (2 AX IPCs instead of 5).
                setSize(element, size: frame.size, interactive: true)
                let actualSize = copySize(element) ?? frame.size
                return CGRect(origin: knownOrigin ?? frame.origin, size: actualSize)
            } else {
                setPosition(element, origin: frame.origin, interactive: true)
                setSize(element, size: frame.size, interactive: true)
                return copyFrame(element) ?? frame
            }
        } else {
            setSize(element, size: frame.size, interactive: false)
            setPosition(element, origin: frame.origin, interactive: false)
            setSize(element, size: frame.size, interactive: false)
            return copyFrame(element) ?? frame
        }
    }

    static func parkWindow(_ element: AXUIElement, at parkingOrigin: CGPoint) {
        setPosition(element, origin: parkingOrigin, interactive: true)
    }

    /// Checks whether the exact `windowID` has risen above all other applications' visible on-screen normal windows
    /// in WindowServer's global Z-order stack (ignoring WindowGear itself and any off-screen parked windows).
    static func isExactWindowAboveOtherApps(windowID: CGWindowID, pid: pid_t, selfPID: pid_t) -> Bool {
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return true
        }
        for entry in infoList {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let ownerPID = entry[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID != selfPID else {
                continue
            }
            if let alpha = entry[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }
            var bounds: CGRect = .zero
            if let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
               let parsed = CGRect(dictionaryRepresentation: boundsDict) {
                bounds = parsed
                if bounds.width < 80 || bounds.height < 80 {
                    continue
                }
                // Skip 1px corner-parked windows so a previously active sibling tab doesn't mask a buried target tab
                if ScreenCoordinateConverter.isEffectivelyOffScreen(bounds) {
                    continue
                }
            }

            let number = (entry[kCGWindowNumber as String] as? UInt32) ?? 0
            if number == windowID {
                return true
            }
            if ownerPID != pid {
                // Another application's visible window is still in front of `windowID`
                return false
            }
            // Same PID (e.g. a transient child dialog or sibling window still being parked): keep scanning downward
        }
        return false
    }

    /// Reliably brings a specific target window to front and activates its owning process on macOS 14/15.
    static func raiseAndActivate(window: AXUIElement, windowID: CGWindowID, pid: pid_t, unminimizeFirst: Bool = false) {
        configureTimeout(window)
        unhideAppIfNeeded(pid: pid)
        if unminimizeFirst {
            unminimizeIfNeeded(window)
        }

        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)

        // Execute cooperative yield + SkyLight user-generated front-process + Cocoa activate together on Main Thread.
        // Never skip runningApp.activate(): SkyLight sets front PSN, while activate() tells AppKit to raise the window above other apps.
        DispatchQueue.main.syncIfNeeded {
            if let runningApp = NSRunningApplication(processIdentifier: pid) {
                if NSApp.isActive {
                    NSApp.yieldActivation(to: runningApp)
                }
                _ = SkyLightFocusBridge.forceFocusProcessWindow(pid: pid, windowID: windowID)
                _ = runningApp.activate()
            } else {
                _ = SkyLightFocusBridge.forceFocusProcessWindow(pid: pid, windowID: windowID)
            }
        }

        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    @discardableResult
    static func closeWindow(_ element: AXUIElement) -> Bool {
        configureTimeout(element)
        var closeBtnRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &closeBtnRef)
        guard err == .success, let btnObj = closeBtnRef, CFGetTypeID(btnObj) == AXUIElementGetTypeID() else {
            return false
        }
        let closeBtn = btnObj as! AXUIElement
        return AXUIElementPerformAction(closeBtn, kAXPressAction as CFString) == .success
    }
}

private extension DispatchQueue {
    func syncIfNeeded(_ block: () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.sync(execute: block)
        }
    }
}

/// Latest-wins background frame syncer that streams position/size mutations on a dedicated `.userInteractive` queue,
/// skipping redundant readback IPCs during normal interior moves while guaranteeing post-clamp alignment.
final class WindowFrameSyncCoalescer: @unchecked Sendable {
    struct SyncJob: @unchecked Sendable {
        let element: AXUIElement
        let windowID: CGWindowID
        let targetRect: CGRect
        let cachedSize: CGSize?
        let cachedOrigin: CGPoint?
        let positionOnly: Bool
        let verifyActualPosition: Bool
        let onAppliedActualFrame: (@MainActor @Sendable (CGWindowID, CGRect) -> Void)?

        init(
            element: AXUIElement,
            windowID: CGWindowID,
            targetRect: CGRect,
            cachedSize: CGSize?,
            cachedOrigin: CGPoint? = nil,
            positionOnly: Bool,
            verifyActualPosition: Bool = true,
            onAppliedActualFrame: (@MainActor @Sendable (CGWindowID, CGRect) -> Void)?
        ) {
            self.element = element
            self.windowID = windowID
            self.targetRect = targetRect
            self.cachedSize = cachedSize
            self.cachedOrigin = cachedOrigin
            self.positionOnly = positionOnly
            self.verifyActualPosition = verifyActualPosition
            self.onAppliedActualFrame = onAppliedActualFrame
        }
    }

    struct ReconcileJob: @unchecked Sendable {
        let element: AXUIElement
        let windowID: CGWindowID
        let fallbackSize: CGSize
        let onActualFrame: @MainActor @Sendable (CGWindowID, CGRect) -> Void
    }

    private let lock = NSLock()
    private var pendingJob: SyncJob?
    private var pendingReconcile: ReconcileJob?
    private var isRunning = false
    private let queue = DispatchQueue(label: "com.sunshow.windowgear.ax-frame-sync", qos: .userInteractive)

    func schedule(_ job: SyncJob) {
        lock.lock()
        pendingJob = job
        pendingReconcile = nil
        let shouldStart = !isRunning
        if shouldStart {
            isRunning = true
        }
        lock.unlock()

        guard shouldStart else { return }
        queue.async { [weak self] in
            self?.drainLoop()
        }
    }

    func scheduleReconcile(_ reconcile: ReconcileJob) {
        lock.lock()
        pendingReconcile = reconcile
        let shouldStart = !isRunning
        if shouldStart {
            isRunning = true
        }
        lock.unlock()

        guard shouldStart else { return }
        queue.async { [weak self] in
            self?.drainLoop()
        }
    }

    private func drainLoop() {
        while true {
            lock.lock()
            if let job = pendingJob {
                pendingJob = nil
                lock.unlock()
                executeSyncJob(job)
                continue
            }
            if let reconcile = pendingReconcile {
                pendingReconcile = nil
                lock.unlock()
                executeReconcileJob(reconcile)
                continue
            }
            isRunning = false
            lock.unlock()
            return
        }
    }

    private func executeSyncJob(_ job: SyncJob) {
        if job.positionOnly {
            AccessibilityBridge.setPosition(job.element, origin: job.targetRect.origin, interactive: true)
            guard job.verifyActualPosition, let callback = job.onAppliedActualFrame else {
                return
            }
            let actualOrigin = AccessibilityBridge.copyPosition(job.element) ?? job.targetRect.origin
            let actualRect = CGRect(origin: actualOrigin, size: job.cachedSize ?? job.targetRect.size)
            let wid = job.windowID
            DispatchQueue.main.async {
                callback(wid, actualRect)
            }
        } else {
            let actualRect = AccessibilityBridge.setFrame(
                job.element,
                frame: job.targetRect,
                skipSizeIfMatching: job.cachedSize,
                skipPositionIfMatching: job.cachedOrigin,
                interactive: true
            )
            if let callback = job.onAppliedActualFrame {
                let wid = job.windowID
                DispatchQueue.main.async {
                    callback(wid, actualRect)
                }
            }
        }
    }

    private func executeReconcileJob(_ reconcile: ReconcileJob) {
        AccessibilityBridge.configureTimeout(reconcile.element, seconds: 0.08)
        guard let actualOrigin = AccessibilityBridge.copyPosition(reconcile.element) else { return }
        let actualRect = CGRect(origin: actualOrigin, size: reconcile.fallbackSize)
        let wid = reconcile.windowID
        let callback = reconcile.onActualFrame
        DispatchQueue.main.async {
            callback(wid, actualRect)
        }
    }
}
