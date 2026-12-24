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
        var values: CFArray?
        let names = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        let result = AXUIElementCopyMultipleAttributeValues(element, names, [], &values)
        if result == .success, let pair = values as? [AnyObject], pair.count == 2,
           CFGetTypeID(pair[0]) == AXValueGetTypeID(), CFGetTypeID(pair[1]) == AXValueGetTypeID() {
            var rect = CGRect.zero
            if AXValueGetValue(pair[0] as! AXValue, .cgPoint, &rect.origin),
               AXValueGetValue(pair[1] as! AXValue, .cgSize, &rect.size) {
                return rect
            }
        }
        guard result != .cannotComplete, result != .invalidUIElement,
              let origin = copyPosition(element), let size = copySize(element) else { return nil }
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

    enum WindowStatus: Equatable, Sendable {
        case closed
        case title(String)
        case unknown

        init(result: AXError, title: String?) {
            if result == .invalidUIElement {
                self = .closed
            } else if result == .success, let title {
                self = .title(title)
            } else {
                // Busy applications can time out during a drag or switch.
                self = .unknown
            }
        }
    }

    static func windowStatus(_ window: ManagedWindow) -> WindowStatus {
        var wid: CGWindowID = 0
        if _AXUIElementGetWindow(window.axElement, &wid) == .success, wid != 0, wid != window.id {
            return .closed
        }
        var ref: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(window.axElement, kAXTitleAttribute as CFString, &ref)
        return WindowStatus(result: result, title: ref as? String)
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
        excludingWindowIDs: Set<CGWindowID> = [],
        limitingToPIDs: Set<pid_t>? = nil
    ) -> [DiscoveredAppSection] {
        let runningApps = NSWorkspace.shared.runningApplications.filter { app in
            !app.isTerminated &&
            app.activationPolicy == .regular &&
            !excludingPIDs.contains(app.processIdentifier) &&
            (limitingToPIDs?.contains(app.processIdentifier) ?? true)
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

    @discardableResult
    static func setPosition(_ element: AXUIElement, origin: CGPoint, interactive: Bool = false) -> AXError {
        configureTimeout(element, seconds: interactive ? interactiveDragTimeoutSeconds : defaultTimeoutSeconds)
        var pt = origin
        guard let axPos = AXValueCreate(.cgPoint, &pt) else { return .illegalArgument }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, axPos)
    }

    @discardableResult
    static func setSize(_ element: AXUIElement, size: CGSize, interactive: Bool = false) -> AXError {
        configureTimeout(element, seconds: interactive ? interactiveDragTimeoutSeconds : defaultTimeoutSeconds)
        var sz = size
        guard let axSize = AXValueCreate(.cgSize, &sz) else { return .illegalArgument }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, axSize)
    }

    /// Move off-screen tabs back to their display first. Stop on a timeout
    /// instead of issuing multiple more requests to an unresponsive application.
    @discardableResult
    static func restoreFrame(_ element: AXUIElement, frame: CGRect) -> Bool {
        let moved = setPosition(element, origin: frame.origin, interactive: true)
        if moved == .invalidUIElement { return true }
        guard moved != .cannotComplete else { return false }

        let minimized = copyBool(element, attribute: kAXMinimizedAttribute as String) == true
        if minimized && AXUIElementSetAttributeValue(
            element, kAXMinimizedAttribute as CFString, kCFBooleanFalse
        ) != .success { return false }

        // After moving back from a different display, AX can report success
        // while applying only one dimension. Verify before clearing recovery.
        guard var current = copyFrame(element) else { return false }
        let target = HostedWindowPlacement(frame: frame)
        if !minimized && target.matches(current) { return true }
        for attempt in 0..<2 {
            // A second write in the same display transaction can be ignored.
            // Allow a slow display change to settle off the main thread.
            if attempt == 1 && !Thread.isMainThread {
                Thread.sleep(forTimeInterval: 0.1)
                guard let settled = copyFrame(element) else { return false }
                if target.matches(settled) { return true }
                current = settled
            }
            let resize = abs(current.width - frame.width) > 1.5 || abs(current.height - frame.height) > 1.5
            if resize && setSize(element, size: frame.size, interactive: true) != .success { return false }
            guard setPosition(element, origin: frame.origin, interactive: true) == .success,
                  let actual = copyFrame(element) else { return false }
            if target.matches(actual) { return true }
            current = actual
        }
        return false
    }

    static func parkWindow(_ element: AXUIElement, at parkingOrigin: CGPoint) {
        setPosition(element, origin: parkingOrigin, interactive: true)
    }

    static func raise(_ window: AXUIElement, focus: Bool) {
        configureTimeout(window, seconds: focus ? defaultTimeoutSeconds : interactiveDragTimeoutSeconds)
        if focus {
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    @MainActor
    static func activateProcess(pid: pid_t, windowID: CGWindowID) {
        let app = NSRunningApplication(processIdentifier: pid)
        if let app, NSApp.isActive {
            NSApp.yieldActivation(to: app)
        }
        _ = SkyLightFocusBridge.forceFocusProcessWindow(pid: pid, windowID: windowID)
        _ = app?.activate()
    }

    static func raiseAndActivate(window: AXUIElement, windowID: CGWindowID, pid: pid_t) {
        unhideAppIfNeeded(pid: pid)
        raise(window, focus: true)
        DispatchQueue.main.async {
            activateProcess(pid: pid, windowID: windowID)
        }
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
