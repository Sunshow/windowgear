import AppKit
import Combine
import Foundation

@MainActor
protocol ContainerWindowControlling: AnyObject {
    func minimumViewportSize() -> CGSize
    func maximumVisibleViewportSize() -> CGSize
    func clampContainerAppKitFrameToScreenTop(_ proposedFrame: CGRect) -> CGRect
    func viewportQuartzRect() -> CGRect
    func viewportQuartzRect(forContainerAppKitFrame containerFrame: CGRect) -> CGRect
    func setViewportCutout(quartzRect: CGRect?)
    func wrapContainerAroundViewport(quartzRect: CGRect, cutoutQuartzRect: CGRect?)
    func setDirectContainerFrame(_ appKitFrame: CGRect)
    func updateViewportPresentation()
    func updateAutoCapturePromptPresentation()
    func updateAppearance()
    func keepContainerFrontNonActivating()
    func orderContainerAbove(windowID: CGWindowID)
    func bringContainerToFront(activateApp: Bool)
    func ensureContainerVisible()
    func minimizeContainer()
    func toggleZoomContainer()
    func requestCloseContainer()
}

extension ContainerWindowControlling {
    func wrapContainerAroundViewport(quartzRect: CGRect) {
        wrapContainerAroundViewport(quartzRect: quartzRect, cutoutQuartzRect: nil)
    }

    func updateAppearance() {}
}

enum ViewportOverlayTab: String, CaseIterable {
    case windowPicker = "可收入窗口"
    case logicalGroups = "逻辑分组"
    case autoCaptureRules = "自动收入规则"
    case aboutAndUpdate = "关于与更新"
}

struct LogicalGroupEditorContext: Equatable {
    var draft: LogicalGroupDefinition
    var isCreatingNew: Bool
    var sampleCandidate: WindowMatchCandidate?
    var seedWindowIDs: [CGWindowID]
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var isAccessibilityTrusted: Bool
    @Published private(set) var appGroups: [AppGroup] = []
    @Published var selectedAppGroupID: String?
    @Published var activeWindowID: CGWindowID?
    @Published var isSidebarCollapsed: Bool = false {
        didSet {
            guard oldValue != isSidebarCollapsed else { return }
            containerController?.updateViewportPresentation()
            if let active = activeWindow, !isWindowPickerPresented {
                activateAndOrderHostedWindow(active, previousWindow: nil, forceResize: true)
            }
        }
    }
    @Published var isWindowPickerPresented: Bool = false {
        didSet {
            containerController?.updateViewportPresentation()
        }
    }
    @Published var overlayTab: ViewportOverlayTab = .windowPicker
    @Published var activeLogicalGroupEditor: LogicalGroupEditorContext? = nil
    @Published var pendingAutoCapturePrompt: PendingAutoCapturePrompt? = nil {
        didSet {
            containerController?.updateAutoCapturePromptPresentation()
        }
    }
    @Published private(set) var discoveredSections: [DiscoveredAppSection] = []
    @Published private(set) var isScanningWindows: Bool = false
    @Published var statusMessage: String?
    @Published var appearanceMode: AppearanceMode {
        didSet {
            guard oldValue != appearanceMode else { return }
            if !isInMemoryPreview {
                appearanceMode.save(to: appearanceDefaults)
            }
            applyAppearanceMode()
        }
    }
    @Published private(set) var systemIsDark: Bool

    let autoCaptureStore: AutoCaptureRuleStore
    let logicalGroupStore: LogicalGroupStore
    private(set) var updateService: UpdateService!
    weak var containerController: ContainerWindowControlling?

    private let isInMemoryPreview: Bool
    private let appearanceDefaults: UserDefaults
    private var distributedAppearanceObserver: NSObjectProtocol?
    private var effectiveAppearanceCancellable: AnyCancellable?

    let selfPID: pid_t = ProcessInfo.processInfo.processIdentifier
    private var lastSelectedWindowByGroup: [String: CGWindowID] = [:]
    /// Explicit session manual group pin (`windowID -> groupID`), taking priority over automatic rules until cleared.
    private var manualWindowGroupOverrides: [CGWindowID: String] = [:]
    /// Remembers last applied Quartz size per window ID so tab switching skips redundant 3-step resizing when size already matches.
    private var lastAppliedSizeByWindow: [CGWindowID: CGSize] = [:]
    /// Remembers last applied Quartz origin per window ID so interactive right/bottom resizing skips redundant position AX IPCs.
    private var lastAppliedOriginByWindow: [CGWindowID: CGPoint] = [:]
    /// Last container frame applied during an interactive drag/resize gesture to deduplicate sub-pixel mouse events.
    private var lastInteractiveContainerFrame: CGRect?
    /// Cooldown timestamp preventing resize ping-pong when a remote stream window updates its own resolution externally.
    private var lastExternalAspectSyncAtByWindow: [CGWindowID: CFAbsoluteTime] = [:]
    /// Windows explicitly released by the user in this session (won't be re-sucked by live auto-capture).
    private var manuallyReleasedWindowIDs: Set<CGWindowID> = []
    private var hasPerformedStartupAutoCapture: Bool = false
    private var autoCaptureCancellable: AnyCancellable?
    private var logicalGroupCancellable: AnyCancellable?
    private var updateServiceCancellable: AnyCancellable?

    private let frameSyncCoalescer = WindowFrameSyncCoalescer()
    private let axMutationQueue = DispatchQueue(label: "com.sunshow.windowgear.ax-mutation", qos: .userInteractive)
    private var activeWindowObserver: ActiveWindowAXObserver?

    private var permissionTimer: Timer?
    private var healthTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var globalMouseMonitor: Any?

    private var isSwitchingWindow: Bool = false
    private var isInteractiveContainerDraggingOrResizing: Bool = false
    private var suppressAXMoveObserverUntil: CFAbsoluteTime = 0
    private var postSwitchBurialGuardUntil: CFAbsoluteTime = 0
    private var isContainerMinimized: Bool = false

    init() {
        self.isInMemoryPreview = false
        self.appearanceDefaults = .standard
        let initialMode = AppearanceMode.load(from: .standard)
        self.appearanceMode = initialMode
        NSApp?.appearance = initialMode.nsAppearance
        self.systemIsDark = AppearanceMode.detectSystemIsDark()
        self.isAccessibilityTrusted = AccessibilityBridge.isTrusted(prompt: false)
        self.autoCaptureStore = AutoCaptureRuleStore()
        self.logicalGroupStore = LogicalGroupStore()
        // Forward nested ObservableObject changes so SwiftUI views observing `store` refresh when rules mutate
        self.autoCaptureCancellable = autoCaptureStore.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        self.logicalGroupCancellable = logicalGroupStore.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        let updater = UpdateService { [weak self] in
            self?.releaseAllWindows(synchronously: true)
            NSApp.terminate(nil)
        }
        updater.onNotice = { [weak self] msg in
            self?.showStatus(msg)
        }
        self.updateService = updater
        self.updateServiceCancellable = updater.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        rebuildAppGroupsPreservingOrder()
        setupActiveWindowObserver()
        setupWorkspaceObservers()
        setupAppearanceObservers()
        setupGlobalMouseMonitor()
        startTimers()
    }

    /// Hermetic in-memory initializer for generating sanitized documentation screenshots with zero access
    /// to live local windows, Accessibility APIs, timers, or user configuration files on disk.
    init(
        previewAppGroups: [AppGroup],
        previewDiscoveredSections: [DiscoveredAppSection],
        previewLogicalGroups: [LogicalGroupDefinition],
        previewAutoCaptureRules: [AppAutoCaptureRule],
        selectedAppGroupID: String?,
        activeWindowID: CGWindowID?,
        isWindowPickerPresented: Bool,
        overlayTab: ViewportOverlayTab,
        editorContext: LogicalGroupEditorContext? = nil,
        statusMessage: String? = nil,
        previewUpdateStatus: UpdateStatus? = nil,
        previewAppearanceMode: AppearanceMode = .dark
    ) {
        let tempDefaults = UserDefaults(suiteName: "com.sunshow.windowgear.preview.\(UUID().uuidString)") ?? .standard
        self.isInMemoryPreview = true
        self.appearanceDefaults = tempDefaults
        self.appearanceMode = previewAppearanceMode
        self.systemIsDark = (previewAppearanceMode != .light)
        self.isAccessibilityTrusted = true
        self.autoCaptureStore = AutoCaptureRuleStore(previewRules: previewAutoCaptureRules)
        self.logicalGroupStore = LogicalGroupStore(previewGroups: previewLogicalGroups)
        self.appGroups = previewAppGroups
        self.discoveredSections = previewDiscoveredSections
        self.selectedAppGroupID = selectedAppGroupID
        self.activeWindowID = activeWindowID
        self.isWindowPickerPresented = isWindowPickerPresented
        self.overlayTab = overlayTab
        self.activeLogicalGroupEditor = editorContext
        self.statusMessage = statusMessage

        let updater = UpdateService(
            dataDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("windowgear-preview"),
            currentVersion: "0.2.2",
            userDefaults: tempDefaults,
            initialDelay: 0,
            periodicInterval: 0,
            triggerQuit: {}
        )
        if let previewUpdateStatus {
            updater.applyPreviewStatus(previewUpdateStatus)
        }
        self.updateService = updater
    }

    // MARK: - Computed Properties

    var effectiveIsDark: Bool {
        appearanceMode.resolvedIsDark(systemIsDark: systemIsDark)
    }

    var theme: ThemePalette {
        effectiveIsDark ? .dark : .light
    }

    func applyAppearanceMode() {
        if !isInMemoryPreview {
            NSApp?.appearance = appearanceMode.nsAppearance
            systemIsDark = AppearanceMode.detectSystemIsDark()
        } else {
            systemIsDark = (appearanceMode != .light)
        }
        containerController?.updateAppearance()
    }

    func refreshSystemAppearance() {
        guard !isInMemoryPreview else { return }
        let detected = AppearanceMode.detectSystemIsDark()
        if systemIsDark != detected {
            systemIsDark = detected
        }
        if appearanceMode == .system {
            containerController?.updateAppearance()
        }
    }

    private func setupAppearanceObservers() {
        distributedAppearanceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSystemAppearance()
            }
        }

        if let app = NSApp {
            effectiveAppearanceCancellable = app.publisher(for: \.effectiveAppearance)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.refreshSystemAppearance()
                }
        }
    }

    var allManagedWindows: [ManagedWindow] {
        appGroups.flatMap(\.windows)
    }

    var managedWindowIDs: Set<CGWindowID> {
        Set(allManagedWindows.map(\.id))
    }

    var selectedAppGroup: AppGroup? {
        guard let gid = selectedAppGroupID else { return nil }
        return appGroups.first { $0.id == gid }
    }

    var activeWindow: ManagedWindow? {
        guard let wid = activeWindowID else { return nil }
        for group in appGroups {
            if let match = group.windows.first(where: { $0.id == wid }) {
                return match
            }
        }
        return nil
    }

    var shouldUseTransparentViewportCutout: Bool {
        isAccessibilityTrusted && !isWindowPickerPresented && activeWindow != nil
    }

    /// True when the active window is aspect-locked and the current container viewport leaves visible letterbox/pillarbox margins.
    var activeWindowHasAspectMatteBars: Bool {
        guard shouldUseTransparentViewportCutout,
              let active = activeWindow,
              active.isAspectRatioLocked,
              let controller = containerController else {
            return false
        }
        let vp = controller.viewportQuartzRect()
        let fitted = ScreenCoordinateConverter.aspectFitRect(in: vp, aspectRatio: active.preferredAspectRatio)
        return abs(vp.width - fitted.width) > 2.0 || abs(vp.height - fitted.height) > 2.0
    }

    // MARK: - Container Window Actions (Custom Traffic Lights)

    func triggerCloseButton() {
        containerController?.requestCloseContainer()
    }

    func triggerMinimizeButton() {
        containerController?.minimizeContainer()
    }

    func triggerZoomButton() {
        containerController?.toggleZoomContainer()
    }

    // MARK: - Startup & Permissions

    func performStartupChecks() {
        updateService.startBackgroundChecks()
        let trusted = AccessibilityBridge.isTrusted(prompt: true)
        isAccessibilityTrusted = trusted
        if trusted {
            let rescued = RecoveryStore.rescueStrandedWindows(selfPID: selfPID, rescueAllOffScreen: false)
            if rescued > 0 {
                showStatus("已自动恢复上次未正常退出的 \(rescued) 个窗口位置")
            }
            performStartupAutoCaptureIfNeeded()
        }
    }

    func performStartupAutoCaptureIfNeeded() {
        guard isAccessibilityTrusted, !hasPerformedStartupAutoCapture else {
            refreshDiscoveredWindows()
            return
        }
        hasPerformedStartupAutoCapture = true

        guard autoCaptureStore.hasAnyEnabledAutoCaptureRules || logicalGroupStore.hasAnyAutoCaptureGroups else {
            refreshDiscoveredWindows()
            return
        }

        let excludedPIDs: Set<pid_t> = [selfPID]
        let excludedWIDs = managedWindowIDs

        Task.detached(priority: .userInitiated) {
            let sections = AccessibilityBridge.discoverWindows(
                excludingPIDs: excludedPIDs,
                excludingWindowIDs: excludedWIDs
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                var matchedWindows: [DiscoveredWindow] = []
                var matchedGroupLabels: Set<String> = []

                for section in sections {
                    let bundleID = section.windows.first?.bundleIdentifier
                    let appRuleEnabled = self.autoCaptureStore.isAutoCaptureEnabled(
                        bundleIdentifier: bundleID,
                        appName: section.appName
                    )
                    for win in section.windows {
                        let matchedLogical = self.logicalGroupStore.firstMatchingGroup(
                            appName: win.appName,
                            windowTitle: win.title,
                            bundleIdentifier: win.bundleIdentifier,
                            isRemoteStream: win.isRemoteStreamWindow
                        )
                        if let lg = matchedLogical, lg.autoCaptureMatchedWindows {
                            matchedWindows.append(win)
                            matchedGroupLabels.insert(lg.name)
                        } else if appRuleEnabled {
                            matchedWindows.append(win)
                            matchedGroupLabels.insert(section.appName)
                        }
                    }
                }

                if !matchedWindows.isEmpty {
                    for (idx, win) in matchedWindows.enumerated() {
                        let isLast = (idx == matchedWindows.count - 1)
                        self.captureWindow(win, activateImmediately: isLast, isManualUserCapture: false)
                    }
                    self.showStatus("启动自动收入：已聚合 \(matchedGroupLabels.count) 个分组的 \(matchedWindows.count) 个窗口")
                } else {
                    self.discoveredSections = sections
                }
            }
        }
    }

    func requestAccessibilityPermission() {
        let trusted = AccessibilityBridge.isTrusted(prompt: true)
        isAccessibilityTrusted = trusted
        if !trusted {
            AccessibilityBridge.openSystemAccessibilitySettings()
        }
    }

    // MARK: - Window Discovery & Picker

    func openWindowPicker() {
        guard isAccessibilityTrusted else {
            requestAccessibilityPermission()
            return
        }
        activeLogicalGroupEditor = nil
        overlayTab = .windowPicker
        isWindowPickerPresented = true
        containerController?.bringContainerToFront(activateApp: true)
        refreshDiscoveredWindows()
    }

    func openLogicalGroupsManager() {
        guard isAccessibilityTrusted else {
            requestAccessibilityPermission()
            return
        }
        activeLogicalGroupEditor = nil
        overlayTab = .logicalGroups
        isWindowPickerPresented = true
        containerController?.bringContainerToFront(activateApp: true)
        refreshDiscoveredWindows()
    }

    func openAutoCaptureRulesManager() {
        guard isAccessibilityTrusted else {
            requestAccessibilityPermission()
            return
        }
        activeLogicalGroupEditor = nil
        overlayTab = .autoCaptureRules
        isWindowPickerPresented = true
        containerController?.bringContainerToFront(activateApp: true)
        refreshDiscoveredWindows()
    }

    func openAboutAndUpdatePanel(triggerCheck: Bool = false) {
        activeLogicalGroupEditor = nil
        overlayTab = .aboutAndUpdate
        isWindowPickerPresented = true
        containerController?.bringContainerToFront(activateApp: true)
        if triggerCheck && !updateService.status.isActionRunning {
            Task { [weak self] in
                _ = await self?.updateService.checkForUpdates(userInitiated: true)
            }
        }
    }

    func closeWindowPicker() {
        guard isWindowPickerPresented else { return }
        activeLogicalGroupEditor = nil
        isWindowPickerPresented = false
        if let active = activeWindow {
            activateAndOrderHostedWindow(active, previousWindow: nil, forceResize: false)
        }
    }

    func toggleWindowPicker() {
        if isWindowPickerPresented {
            closeWindowPicker()
        } else {
            openWindowPicker()
        }
    }

    func refreshDiscoveredWindows() {
        guard isAccessibilityTrusted else { return }
        isScanningWindows = true
        let excludedPIDs: Set<pid_t> = [selfPID]
        let excludedWIDs = managedWindowIDs

        Task.detached(priority: .userInitiated) {
            let sections = AccessibilityBridge.discoverWindows(
                excludingPIDs: excludedPIDs,
                excludingWindowIDs: excludedWIDs
            )
            await MainActor.run { [weak self] in
                self?.discoveredSections = sections
                self?.isScanningWindows = false
            }
        }
    }

    // MARK: - Capture Windows

    func captureWindow(
        _ discovered: DiscoveredWindow,
        activateImmediately: Bool = true,
        isManualUserCapture: Bool = true
    ) {
        guard isAccessibilityTrusted else {
            requestAccessibilityPermission()
            return
        }
        manuallyReleasedWindowIDs.remove(discovered.id)

        guard !managedWindowIDs.contains(discovered.id) else {
            if activateImmediately {
                selectWindow(discovered.id)
            }
            return
        }

        containerController?.ensureContainerVisible()

        let safeOriginalFrame = ScreenCoordinateConverter.clampToVisibleScreen(discovered.frame)
        let aspectSourceSize = (discovered.frame.width > 10 && discovered.frame.height > 10)
            ? discovered.frame.size
            : safeOriginalFrame.size
        let initialAspect = RemoteStreamDetector.validAspectRatio(for: aspectSourceSize)
        let lockAspect = autoCaptureStore.effectiveAspectRatioLock(
            bundleIdentifier: discovered.bundleIdentifier,
            appName: discovered.appName,
            defaultLocked: discovered.isRemoteStreamWindow
        )
        let effectiveGroupID = resolveEffectiveGroupID(
            windowID: discovered.id,
            defaultAppGroupID: discovered.appGroupID,
            appName: discovered.appName,
            windowTitle: discovered.title,
            bundleIdentifier: discovered.bundleIdentifier,
            isRemoteStream: discovered.isRemoteStreamWindow
        )
        let managed = ManagedWindow(
            id: discovered.id,
            pid: discovered.pid,
            defaultAppGroupID: discovered.appGroupID,
            appGroupID: effectiveGroupID,
            bundleIdentifier: discovered.bundleIdentifier,
            appName: discovered.appName,
            title: discovered.title,
            originalFrame: safeOriginalFrame,
            isRemoteStreamWindow: discovered.isRemoteStreamWindow,
            isAspectRatioLocked: lockAspect,
            preferredAspectRatio: initialAspect,
            axElement: discovered.axElement,
            capturedAt: Date()
        )

        insertManagedWindow(managed)
        RecoveryStore.saveSnapshot(allManagedWindows)

        if activateImmediately {
            isWindowPickerPresented = false
            activeLogicalGroupEditor = nil
            selectWindow(managed.id, forceResize: true, unminimizeTarget: discovered.isMinimized)
            if isManualUserCapture {
                let prefix = lockAspect ? "已等比收入" : "已收入"
                showStatus("\(prefix)：\(managed.appName) - \(managed.title)")
            }
        } else {
            let parkingOrigin = ScreenCoordinateConverter.safeParkingOrigin()
            suppressAXObserver(for: 0.25)
            axMutationQueue.async {
                if discovered.isMinimized {
                    AccessibilityBridge.unminimizeIfNeeded(managed.axElement)
                }
                AccessibilityBridge.parkWindow(managed.axElement, at: parkingOrigin)
            }
        }

        if isManualUserCapture {
            let coveredByAutoLogicalGroup = (logicalGroupStore.group(forID: effectiveGroupID)?.autoCaptureMatchedWindows == true)
            if !coveredByAutoLogicalGroup {
                maybeOfferAutoCapturePrompt(
                    bundleIdentifier: discovered.bundleIdentifier,
                    appGroupID: discovered.appGroupID,
                    appName: discovered.appName,
                    pid: discovered.pid
                )
            }
        }

        refreshDiscoveredWindows()
    }

    func captureAllWindows(in section: DiscoveredAppSection, isManualUserCapture: Bool = true) {
        guard !section.windows.isEmpty else { return }
        for (idx, win) in section.windows.enumerated() {
            let isLast = (idx == section.windows.count - 1)
            captureWindow(win, activateImmediately: isLast, isManualUserCapture: false)
        }
        if isManualUserCapture, let sample = section.windows.first {
            showStatus("已收入 \(section.appName) 的 \(section.windows.count) 个窗口")
            maybeOfferAutoCapturePrompt(
                bundleIdentifier: sample.bundleIdentifier,
                appGroupID: sample.appGroupID,
                appName: section.appName,
                pid: section.pid
            )
        }
    }

    // MARK: - Per-App Auto-Capture Prompt & Rule Actions

    private func maybeOfferAutoCapturePrompt(
        bundleIdentifier: String?,
        appGroupID: String,
        appName: String,
        pid: pid_t
    ) {
        guard autoCaptureStore.shouldPromptOnManualCapture(bundleIdentifier: bundleIdentifier, appName: appName) else {
            return
        }
        let ruleKey = AutoCaptureRuleStore.makeRuleKey(bundleIdentifier: bundleIdentifier, appName: appName)
        if pendingAutoCapturePrompt?.ruleKey == ruleKey {
            return
        }
        let icon: NSImage
        if let app = NSRunningApplication(processIdentifier: pid) {
            icon = AccessibilityBridge.appIcon(for: app)
        } else {
            icon = NSWorkspace.shared.icon(for: .applicationBundle)
        }
        pendingAutoCapturePrompt = PendingAutoCapturePrompt(
            ruleKey: ruleKey,
            bundleIdentifier: bundleIdentifier,
            appGroupID: appGroupID,
            appName: appName,
            icon: icon
        )
    }

    func confirmAutoCaptureFromPrompt() {
        guard let prompt = pendingAutoCapturePrompt else { return }
        autoCaptureStore.setAutoCapture(
            enabled: true,
            dontAskAgain: true,
            bundleIdentifier: prompt.bundleIdentifier,
            appName: prompt.appName
        )
        let groupID = prompt.appGroupID
        let appName = prompt.appName
        pendingAutoCapturePrompt = nil
        showStatus("已开启「\(appName)」启动自动收入")

        // Also pull in any other currently open standard windows of this app quietly
        let excludedPIDs: Set<pid_t> = [selfPID]
        let excludedWIDs = managedWindowIDs
        Task.detached(priority: .userInitiated) {
            let sections = AccessibilityBridge.discoverWindows(
                excludingPIDs: excludedPIDs,
                excludingWindowIDs: excludedWIDs
            )
            guard let remaining = sections.first(where: { $0.id == groupID }), !remaining.windows.isEmpty else {
                return
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                for win in remaining.windows {
                    self.captureWindow(win, activateImmediately: false, isManualUserCapture: false)
                }
                self.showStatus("已开启「\(appName)」自动收入，并归入其余 \(remaining.windows.count) 个窗口")
            }
        }
    }

    func dismissAutoCapturePrompt(dontAskAgain: Bool) {
        guard let prompt = pendingAutoCapturePrompt else { return }
        if dontAskAgain {
            autoCaptureStore.setDontAskAgain(
                true,
                bundleIdentifier: prompt.bundleIdentifier,
                appName: prompt.appName
            )
            showStatus("已对「\(prompt.appName)」设置不再提醒")
        }
        pendingAutoCapturePrompt = nil
    }

    func toggleAutoCapture(for group: AppGroup) {
        let currentlyEnabled = autoCaptureStore.isAutoCaptureEnabled(
            bundleIdentifier: group.bundleIdentifier,
            appName: group.appName
        )
        let nextState = !currentlyEnabled
        autoCaptureStore.setAutoCapture(
            enabled: nextState,
            dontAskAgain: nextState ? true : nil,
            bundleIdentifier: group.bundleIdentifier,
            appName: group.appName
        )
        if let prompt = pendingAutoCapturePrompt, prompt.appGroupID == group.id {
            pendingAutoCapturePrompt = nil
        }
        showStatus(nextState ? "已开启「\(group.appName)」启动自动收入" : "已关闭「\(group.appName)」启动自动收入")
    }

    func captureRemainingWindowsOfGroup(_ groupID: String) {
        if let logicalDef = logicalGroupStore.group(forID: groupID) {
            pullMatchingWindowsIntoLogicalGroup(logicalDef.id)
            return
        }
        let excludedPIDs: Set<pid_t> = [selfPID]
        let excludedWIDs = managedWindowIDs
        Task.detached(priority: .userInitiated) {
            let sections = AccessibilityBridge.discoverWindows(
                excludingPIDs: excludedPIDs,
                excludingWindowIDs: excludedWIDs
            )
            guard let match = sections.first(where: { $0.id == groupID }) else {
                await MainActor.run { [weak self] in
                    self?.showStatus("该应用没有其他可收入的标准窗口")
                }
                return
            }
            await MainActor.run { [weak self] in
                self?.captureAllWindows(in: match)
            }
        }
    }

    func captureFocusedExternalWindow() {
        guard isAccessibilityTrusted else {
            containerController?.ensureContainerVisible()
            containerController?.bringContainerToFront(activateApp: true)
            requestAccessibilityPermission()
            return
        }

        let pid = selfPID
        Task.detached(priority: .userInitiated) {
            guard let focused = AccessibilityBridge.focusedExternalWindow(selfPID: pid) else {
                await MainActor.run { [weak self] in
                    self?.showStatus("未检测到可收入的外部焦点标准窗口")
                }
                return
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.containerController?.ensureContainerVisible()
                if self.managedWindowIDs.contains(focused.id) {
                    self.selectWindow(focused.id, forceResize: true)
                    self.showStatus("窗口已在容器中，已自动对齐")
                } else {
                    self.captureWindow(focused, activateImmediately: true)
                }
            }
        }
    }

    // MARK: - Selection & Fast Tab Switching

    func selectAppGroup(_ groupID: String) {
        guard let group = appGroups.first(where: { $0.id == groupID }) else {
            return
        }
        guard !group.windows.isEmpty else {
            if group.isLogicalGroup {
                if let def = logicalGroupStore.group(forID: groupID), !def.isManualOnlyGroup {
                    pullMatchingWindowsIntoLogicalGroup(groupID, openEditorIfNoneFound: true)
                } else {
                    openEditLogicalGroupEditor(groupID: groupID)
                }
            }
            return
        }
        if let lastID = lastSelectedWindowByGroup[groupID],
           group.windows.contains(where: { $0.id == lastID }) {
            selectWindow(lastID)
        } else if let first = group.windows.first {
            selectWindow(first.id)
        }
    }

    func selectWindow(_ windowID: CGWindowID, forceResize: Bool = false, unminimizeTarget: Bool = false) {
        guard let (group, targetWindow) = findWindow(windowID) else { return }

        let previousWindow = (activeWindowID != windowID) ? activeWindow : nil

        if isWindowPickerPresented {
            isWindowPickerPresented = false
        }

        selectedAppGroupID = group.id
        activeWindowID = targetWindow.id
        lastSelectedWindowByGroup[group.id] = targetWindow.id
        containerController?.updateViewportPresentation()
        activeWindowObserver?.observe(window: targetWindow)

        activateAndOrderHostedWindow(
            targetWindow,
            previousWindow: previousWindow,
            forceResize: forceResize,
            unminimizeTarget: unminimizeTarget
        )
    }

    func selectAdjacentTab(delta: Int) {
        let flatWindows = allManagedWindows
        guard flatWindows.count > 1 else { return }
        let currentIndex = flatWindows.firstIndex(where: { $0.id == activeWindowID }) ?? 0
        let nextIndex = (currentIndex + delta + flatWindows.count) % flatWindows.count
        selectWindow(flatWindows[nextIndex].id)
    }

    // MARK: - Release & Close Windows

    func releaseActiveWindow() {
        guard let wid = activeWindowID else { return }
        releaseWindow(wid, activateReleased: true)
    }

    func releaseWindow(_ windowID: CGWindowID, activateReleased: Bool = false) {
        guard let (group, removedWindow) = removeManagedWindow(windowID) else { return }
        manuallyReleasedWindowIDs.insert(windowID)
        manualWindowGroupOverrides.removeValue(forKey: windowID)
        lastAppliedSizeByWindow.removeValue(forKey: windowID)
        lastAppliedOriginByWindow.removeValue(forKey: windowID)
        lastExternalAspectSyncAtByWindow.removeValue(forKey: windowID)
        RecoveryStore.saveSnapshot(allManagedWindows)

        let restoreFrame = ScreenCoordinateConverter.clampToVisibleScreen(removedWindow.originalFrame)
        let nextSelection = chooseFallbackWindow(afterRemovingFrom: group.id)

        suppressAXObserver(for: 0.3)
        axMutationQueue.async {
            AccessibilityBridge.setFrame(removedWindow.axElement, frame: restoreFrame)
            if activateReleased {
                AccessibilityBridge.raiseAndActivate(
                    window: removedWindow.axElement,
                    windowID: removedWindow.id,
                    pid: removedWindow.pid
                )
            }
        }

        if let next = nextSelection {
            selectWindow(next.id)
        } else {
            selectedAppGroupID = nil
            activeWindowID = nil
            activeWindowObserver?.stop()
            containerController?.updateViewportPresentation()
            refreshDiscoveredWindows()
        }

        showStatus("已移出并恢复原位：\(removedWindow.title)")
    }

    func releaseAllWindowsOfGroup(_ groupID: String) {
        guard let groupIndex = appGroups.firstIndex(where: { $0.id == groupID }) else { return }
        let targetGroup = appGroups[groupIndex]
        let windowsToRestore = targetGroup.windows
        guard !windowsToRestore.isEmpty else {
            showStatus("分组「\(targetGroup.appName)」当前没有已收入的窗口")
            return
        }
        if targetGroup.isLogicalGroup {
            appGroups[groupIndex].windows.removeAll()
        } else {
            appGroups.remove(at: groupIndex)
        }
        for win in windowsToRestore {
            manuallyReleasedWindowIDs.insert(win.id)
            manualWindowGroupOverrides.removeValue(forKey: win.id)
            lastAppliedSizeByWindow.removeValue(forKey: win.id)
            lastAppliedOriginByWindow.removeValue(forKey: win.id)
            lastExternalAspectSyncAtByWindow.removeValue(forKey: win.id)
        }
        lastSelectedWindowByGroup.removeValue(forKey: groupID)
        RecoveryStore.saveSnapshot(allManagedWindows)

        suppressAXObserver(for: 0.35)
        axMutationQueue.async {
            for win in windowsToRestore {
                let restoreFrame = ScreenCoordinateConverter.clampToVisibleScreen(win.originalFrame)
                AccessibilityBridge.setFrame(win.axElement, frame: restoreFrame)
            }
        }

        if selectedAppGroupID == groupID {
            if let fallbackGroup = appGroups.first(where: { !$0.windows.isEmpty }) {
                selectAppGroup(fallbackGroup.id)
            } else {
                selectedAppGroupID = nil
                activeWindowID = nil
                activeWindowObserver?.stop()
                containerController?.updateViewportPresentation()
                refreshDiscoveredWindows()
            }
        }
        showStatus("已释放「\(targetGroup.appName)」的全部窗口")
    }

    func releaseAllWindows(synchronously: Bool = false) {
        let windowsToRestore = allManagedWindows
        if !synchronously {
            for win in windowsToRestore {
                manuallyReleasedWindowIDs.insert(win.id)
            }
        }
        manualWindowGroupOverrides.removeAll()
        appGroups.removeAll()
        lastSelectedWindowByGroup.removeAll()
        lastAppliedSizeByWindow.removeAll()
        lastAppliedOriginByWindow.removeAll()
        lastExternalAspectSyncAtByWindow.removeAll()
        selectedAppGroupID = nil
        activeWindowID = nil
        activeWindowObserver?.stop()
        RecoveryStore.clearSnapshot()
        if !synchronously {
            rebuildAppGroupsPreservingOrder()
        }
        containerController?.updateViewportPresentation()

        guard !windowsToRestore.isEmpty else { return }

        let restoreWork: @Sendable () -> Void = {
            for win in windowsToRestore {
                let restoreFrame = ScreenCoordinateConverter.clampToVisibleScreen(win.originalFrame)
                AccessibilityBridge.setFrame(win.axElement, frame: restoreFrame)
            }
        }

        if synchronously {
            restoreWork()
        } else {
            axMutationQueue.async(execute: restoreWork)
            refreshDiscoveredWindows()
            showStatus("已释放全部 \(windowsToRestore.count) 个窗口并恢复原布局")
        }
    }

    func closeUnderlyingApplicationWindow(_ windowID: CGWindowID) {
        guard let (group, target) = removeManagedWindow(windowID) else { return }
        manualWindowGroupOverrides.removeValue(forKey: windowID)
        lastAppliedSizeByWindow.removeValue(forKey: windowID)
        lastAppliedOriginByWindow.removeValue(forKey: windowID)
        lastExternalAspectSyncAtByWindow.removeValue(forKey: windowID)
        RecoveryStore.saveSnapshot(allManagedWindows)

        let nextSelection = chooseFallbackWindow(afterRemovingFrom: group.id)
        suppressAXObserver(for: 0.35)
        axMutationQueue.async {
            let safeRect = ScreenCoordinateConverter.clampToVisibleScreen(target.originalFrame)
            AccessibilityBridge.setFrame(target.axElement, frame: safeRect)
            AccessibilityBridge.raiseAndActivate(window: target.axElement, windowID: target.id, pid: target.pid)
            AccessibilityBridge.closeWindow(target.axElement)
        }

        if let next = nextSelection {
            selectWindow(next.id)
        } else {
            selectedAppGroupID = nil
            activeWindowID = nil
            activeWindowObserver?.stop()
            containerController?.updateViewportPresentation()
            refreshDiscoveredWindows()
        }
    }

    func emergencyRescueAllOffScreenWindows() {
        let pid = selfPID
        releaseAllWindows(synchronously: false)
        Task.detached(priority: .userInitiated) {
            let rescued = RecoveryStore.rescueStrandedWindows(selfPID: pid, rescueAllOffScreen: true)
            await MainActor.run { [weak self] in
                self?.showStatus("紧急恢复完成，共救回 \(rescued) 个屏幕边缘/屏幕外窗口")
                self?.refreshDiscoveredWindows()
            }
        }
    }

    // MARK: - Lockstep Interactive Container Drag & Resize

    func beginInteractiveContainerTransform() {
        isInteractiveContainerDraggingOrResizing = true
        lastInteractiveContainerFrame = nil
        suppressAXObserver(for: 0.5)
        ScreenCoordinateConverter.refreshCachedScreens()
        if let active = activeWindow, shouldUseTransparentViewportCutout {
            containerController?.orderContainerAbove(windowID: active.id)
        }
    }

    func updateInteractiveContainerMove(proposedContainerAppKitFrame: CGRect) {
        guard let controller = containerController else { return }
        let clampedContainerFrame = controller.clampContainerAppKitFrameToScreenTop(proposedContainerAppKitFrame)

        if let prev = lastInteractiveContainerFrame,
           abs(prev.origin.x - clampedContainerFrame.origin.x) <= 0.25,
           abs(prev.origin.y - clampedContainerFrame.origin.y) <= 0.25,
           abs(prev.width - clampedContainerFrame.width) <= 0.5,
           abs(prev.height - clampedContainerFrame.height) <= 0.5 {
            return
        }
        lastInteractiveContainerFrame = clampedContainerFrame

        // Move our own container panel immediately on the main thread via `setFrameOrigin` (0ms cursor latency, zero layout/redraw).
        controller.setDirectContainerFrame(clampedContainerFrame)

        guard shouldUseTransparentViewportCutout, let active = activeWindow else {
            return
        }

        suppressAXObserver(for: 0.35)
        let desiredViewportQuartz = controller.viewportQuartzRect(forContainerAppKitFrame: clampedContainerFrame)
        let isAspectLocked = active.isAspectRatioLocked
        let desiredHostedQuartz = isAspectLocked
            ? ScreenCoordinateConverter.aspectFitRect(in: desiredViewportQuartz, aspectRatio: active.preferredAspectRatio)
            : desiredViewportQuartz
        let offsetX = desiredHostedQuartz.origin.x - desiredViewportQuartz.origin.x
        let offsetY = desiredHostedQuartz.origin.y - desiredViewportQuartz.origin.y
        let cachedSize = lastAppliedSizeByWindow[active.id] ?? desiredHostedQuartz.size
        lastAppliedOriginByWindow[active.id] = desiredHostedQuartz.origin

        // Only pay for a second `copyPosition` IPC readback when dragging near screen edges where macOS might clamp the window.
        let needsBoundaryClampReadback = ScreenCoordinateConverter.mightHitWindowServerPositionClamp(desiredHostedQuartz)
        let clampCallback: (@MainActor @Sendable (CGWindowID, CGRect) -> Void)?
        if needsBoundaryClampReadback {
            clampCallback = { [weak self] wid, actualHostedQuartz in
                guard let self, self.activeWindowID == wid, self.shouldUseTransparentViewportCutout else { return }
                let clampedX = abs(actualHostedQuartz.origin.x - desiredHostedQuartz.origin.x) > 1.0
                let clampedY = abs(actualHostedQuartz.origin.y - desiredHostedQuartz.origin.y) > 1.0
                guard clampedX || clampedY else { return }

                self.lastAppliedOriginByWindow[wid] = actualHostedQuartz.origin
                self.suppressAXObserver(for: 0.25)
                let liveVP = self.containerController?.viewportQuartzRect() ?? desiredViewportQuartz
                var correctedVP = liveVP
                if clampedX {
                    correctedVP.origin.x = actualHostedQuartz.origin.x - offsetX
                }
                if clampedY {
                    correctedVP.origin.y = actualHostedQuartz.origin.y - offsetY
                }
                let correctedCutout: CGRect? = isAspectLocked
                    ? CGRect(
                        x: correctedVP.origin.x + offsetX,
                        y: correctedVP.origin.y + offsetY,
                        width: actualHostedQuartz.width,
                        height: actualHostedQuartz.height
                    )
                    : nil
                self.containerController?.wrapContainerAroundViewport(
                    quartzRect: correctedVP,
                    cutoutQuartzRect: correctedCutout
                )
            }
        } else {
            clampCallback = nil
        }

        frameSyncCoalescer.schedule(
            WindowFrameSyncCoalescer.SyncJob(
                element: active.axElement,
                windowID: active.id,
                targetRect: desiredHostedQuartz,
                cachedSize: cachedSize,
                positionOnly: true,
                verifyActualPosition: needsBoundaryClampReadback,
                onAppliedActualFrame: clampCallback
            )
        )
    }

    func updateInteractiveContainerResize(proposedContainerAppKitFrame: CGRect) {
        guard let controller = containerController else { return }

        if let prev = lastInteractiveContainerFrame,
           abs(prev.origin.x - proposedContainerAppKitFrame.origin.x) <= 0.25,
           abs(prev.origin.y - proposedContainerAppKitFrame.origin.y) <= 0.25,
           abs(prev.width - proposedContainerAppKitFrame.width) <= 0.5,
           abs(prev.height - proposedContainerAppKitFrame.height) <= 0.5 {
            return
        }
        lastInteractiveContainerFrame = proposedContainerAppKitFrame

        guard shouldUseTransparentViewportCutout, let active = activeWindow else {
            controller.setDirectContainerFrame(proposedContainerAppKitFrame)
            return
        }

        suppressAXObserver(for: 0.4)
        let desiredViewportQuartz = controller.viewportQuartzRect(forContainerAppKitFrame: proposedContainerAppKitFrame)
        let isAspectLocked = active.isAspectRatioLocked
        let desiredHostedQuartz = isAspectLocked
            ? ScreenCoordinateConverter.aspectFitRect(in: desiredViewportQuartz, aspectRatio: active.preferredAspectRatio)
            : desiredViewportQuartz
        let knownOrigin = lastAppliedOriginByWindow[active.id]

        frameSyncCoalescer.schedule(
            WindowFrameSyncCoalescer.SyncJob(
                element: active.axElement,
                windowID: active.id,
                targetRect: desiredHostedQuartz,
                cachedSize: nil,
                cachedOrigin: knownOrigin,
                positionOnly: false,
                onAppliedActualFrame: { [weak self] wid, actualHostedQuartz in
                    guard let self, self.activeWindowID == wid, self.shouldUseTransparentViewportCutout else { return }
                    self.lastAppliedSizeByWindow[wid] = actualHostedQuartz.size
                    self.lastAppliedOriginByWindow[wid] = actualHostedQuartz.origin
                    self.suppressAXObserver(for: 0.25)
                    if isAspectLocked {
                        let resolvedViewport = Self.resolveViewportAroundAspectLockedWindow(
                            desiredViewport: desiredViewportQuartz,
                            desiredHosted: desiredHostedQuartz,
                            actualHosted: actualHostedQuartz
                        )
                        self.containerController?.wrapContainerAroundViewport(
                            quartzRect: resolvedViewport,
                            cutoutQuartzRect: actualHostedQuartz
                        )
                    } else {
                        self.containerController?.wrapContainerAroundViewport(
                            quartzRect: actualHostedQuartz,
                            cutoutQuartzRect: nil
                        )
                    }
                }
            )
        )
    }

    func endInteractiveContainerTransform() {
        isInteractiveContainerDraggingOrResizing = false
        lastInteractiveContainerFrame = nil
        suppressAXObserver(for: 0.35)
        guard let active = activeWindow,
              shouldUseTransparentViewportCutout,
              let controller = containerController else {
            return
        }

        controller.orderContainerAbove(windowID: active.id)

        let expectedViewport = controller.viewportQuartzRect()
        let isAspectLocked = active.isAspectRatioLocked
        let expectedHosted = isAspectLocked
            ? ScreenCoordinateConverter.aspectFitRect(in: expectedViewport, aspectRatio: active.preferredAspectRatio)
            : expectedViewport
        let offsetX = expectedHosted.origin.x - expectedViewport.origin.x
        let offsetY = expectedHosted.origin.y - expectedViewport.origin.y
        let fallbackSize = lastAppliedSizeByWindow[active.id] ?? expectedHosted.size

        // One final serialized post-drag position check ensures 100% flush alignment even if the target app clamped or lagged.
        frameSyncCoalescer.scheduleReconcile(
            WindowFrameSyncCoalescer.ReconcileJob(
                element: active.axElement,
                windowID: active.id,
                fallbackSize: fallbackSize,
                onActualFrame: { [weak self] wid, actualHostedQuartz in
                    guard let self,
                          !self.isInteractiveContainerDraggingOrResizing,
                          !self.isSwitchingWindow,
                          self.activeWindowID == wid,
                          self.shouldUseTransparentViewportCutout else {
                        return
                    }
                    self.lastAppliedOriginByWindow[wid] = actualHostedQuartz.origin
                    let dx = abs(actualHostedQuartz.origin.x - expectedHosted.origin.x)
                    let dy = abs(actualHostedQuartz.origin.y - expectedHosted.origin.y)
                    if dx > 1.0 || dy > 1.0 {
                        self.suppressAXObserver(for: 0.25)
                        if isAspectLocked {
                            let reconciledVP = CGRect(
                                x: actualHostedQuartz.origin.x - offsetX,
                                y: actualHostedQuartz.origin.y - offsetY,
                                width: expectedViewport.width,
                                height: expectedViewport.height
                            )
                            self.containerController?.wrapContainerAroundViewport(
                                quartzRect: reconciledVP,
                                cutoutQuartzRect: actualHostedQuartz
                            )
                        } else {
                            self.containerController?.wrapContainerAroundViewport(
                                quartzRect: actualHostedQuartz,
                                cutoutQuartzRect: nil
                            )
                        }
                    }
                    self.containerController?.orderContainerAbove(windowID: wid)
                }
            )
        )
    }

    func applyProgrammaticContainerFrame(_ targetContainerAppKitFrame: CGRect) {
        guard let controller = containerController else { return }
        controller.setDirectContainerFrame(targetContainerAppKitFrame)
        if let active = activeWindow, shouldUseTransparentViewportCutout {
            activateAndOrderHostedWindow(active, previousWindow: nil, forceResize: true)
        }
    }

    func realignActiveWindowAndFocus() {
        guard let active = activeWindow else { return }
        activateAndOrderHostedWindow(active, previousWindow: nil, forceResize: true)
    }

    // MARK: - Aspect Ratio Preservation (Remote Stream Compatibility)

    func toggleActiveWindowAspectRatioLock() {
        guard let wid = activeWindowID else { return }
        toggleAspectRatioLock(for: wid)
    }

    func toggleAspectRatioLock(for windowID: CGWindowID) {
        guard let (gIdx, wIdx) = findWindowIndices(windowID) else { return }
        var win = appGroups[gIdx].windows[wIdx]
        let nextLocked = !win.isAspectRatioLocked
        win.isAspectRatioLocked = nextLocked
        if nextLocked {
            win.preferredAspectRatio = RemoteStreamDetector.validAspectRatio(
                for: win.originalFrame.size,
                fallback: win.preferredAspectRatio
            )
        }
        appGroups[gIdx].windows[wIdx] = win

        // Persist per-app override unless the host bundle mixes a local launcher panel with remote stream windows.
        let lowerBID = win.bundleIdentifier?.lowercased()
        if lowerBID != RemoteStreamDetector.openUUBundleID && lowerBID != "com.netease.uuremote" {
            let overrideVal: Bool? = (nextLocked == win.isRemoteStreamWindow) ? nil : nextLocked
            autoCaptureStore.setAspectRatioLockOverride(
                overrideVal,
                bundleIdentifier: win.bundleIdentifier,
                appName: win.appName
            )
        }

        if activeWindowID == windowID && !isWindowPickerPresented {
            activateAndOrderHostedWindow(win, previousWindow: nil, forceResize: true)
        } else {
            containerController?.updateViewportPresentation()
        }

        showStatus(nextLocked ? "已开启原始比例锁定（防串流文字变形）" : "已切换为自由铺满视口")
    }

    func snapContainerToActiveWindowAspectRatio() {
        guard let wid = activeWindowID else { return }
        snapContainerToWindowAspectRatio(wid)
    }

    func snapContainerToWindowAspectRatio(_ windowID: CGWindowID) {
        guard let controller = containerController,
              let (gIdx, wIdx) = findWindowIndices(windowID) else {
            return
        }
        var win = appGroups[gIdx].windows[wIdx]
        if !win.isAspectRatioLocked {
            win.isAspectRatioLocked = true
            appGroups[gIdx].windows[wIdx] = win
        }

        if activeWindowID != windowID || isWindowPickerPresented {
            selectWindow(windowID, forceResize: false)
        }

        let currentVP = controller.viewportQuartzRect()
        let snappedVP = ScreenCoordinateConverter.snappedViewportRect(
            for: currentVP,
            aspectRatio: win.preferredAspectRatio,
            minViewportSize: controller.minimumViewportSize(),
            maxViewportSize: controller.maximumVisibleViewportSize()
        )
        suppressAXObserver(for: 0.45)
        controller.wrapContainerAroundViewport(quartzRect: snappedVP, cutoutQuartzRect: snappedVP)
        activateAndOrderHostedWindow(win, previousWindow: nil, forceResize: true)
        showStatus("容器已贴合窗口原始比例")
    }

    // MARK: - Logical Groups & Free Manual Grouping

    /// Combined list of currently managed + discovered external windows for live rule preview and smart rule suggestions.
    var allWindowMatchCandidates: [WindowMatchCandidate] {
        var result: [WindowMatchCandidate] = []
        var seen: Set<CGWindowID> = []

        for win in allManagedWindows {
            if seen.insert(win.id).inserted {
                result.append(
                    WindowMatchCandidate(
                        id: win.id,
                        appName: win.appName,
                        windowTitle: win.title,
                        bundleIdentifier: win.bundleIdentifier,
                        isRemoteStreamWindow: win.isRemoteStreamWindow,
                        isAlreadyManaged: true
                    )
                )
            }
        }
        for section in discoveredSections {
            for win in section.windows {
                if seen.insert(win.id).inserted {
                    result.append(
                        WindowMatchCandidate(
                            id: win.id,
                            appName: win.appName,
                            windowTitle: win.title,
                            bundleIdentifier: win.bundleIdentifier,
                            isRemoteStreamWindow: win.isRemoteStreamWindow,
                            isAlreadyManaged: false
                        )
                    )
                }
            }
        }
        return result
    }

    func hasManualGroupOverride(for windowID: CGWindowID) -> Bool {
        manualWindowGroupOverrides[windowID] != nil
    }

    func openNewLogicalGroupEditor(asFreeManualGroup: Bool = false, seedWindowIDs: [CGWindowID] = [], suggestedName: String = "") {
        guard isAccessibilityTrusted else {
            requestAccessibilityPermission()
            return
        }
        let initialConditions: [LogicalGroupCondition] = asFreeManualGroup
            ? []
            : [LogicalGroupCondition(field: .appName, op: .startsWith, pattern: "")]
        let draft = LogicalGroupDefinition(
            name: suggestedName,
            iconSymbol: LogicalGroupDefinition.autoIconSymbol,
            isEnabled: true,
            sourceScope: .all,
            combinator: .all,
            conditions: initialConditions,
            autoCaptureMatchedWindows: !asFreeManualGroup
        )
        activeLogicalGroupEditor = LogicalGroupEditorContext(
            draft: draft,
            isCreatingNew: true,
            sampleCandidate: nil,
            seedWindowIDs: seedWindowIDs
        )
        overlayTab = .logicalGroups
        isWindowPickerPresented = true
        containerController?.bringContainerToFront(activateApp: true)
        refreshDiscoveredWindows()
    }

    func openEditLogicalGroupEditor(groupID: String) {
        guard let existing = logicalGroupStore.group(forID: groupID) else { return }
        activeLogicalGroupEditor = LogicalGroupEditorContext(
            draft: existing,
            isCreatingNew: false,
            sampleCandidate: nil,
            seedWindowIDs: []
        )
        overlayTab = .logicalGroups
        isWindowPickerPresented = true
        containerController?.bringContainerToFront(activateApp: true)
        refreshDiscoveredWindows()
    }

    func openSmartLogicalGroupBuilder(fromManagedWindow window: ManagedWindow) {
        let candidate = WindowMatchCandidate(
            id: window.id,
            appName: window.appName,
            windowTitle: window.title,
            bundleIdentifier: window.bundleIdentifier,
            isRemoteStreamWindow: window.isRemoteStreamWindow,
            isAlreadyManaged: true
        )
        presentSmartBuilder(for: candidate, seedWindowIDs: [window.id])
    }

    func openSmartLogicalGroupBuilder(fromDiscoveredWindow window: DiscoveredWindow) {
        let candidate = WindowMatchCandidate(
            id: window.id,
            appName: window.appName,
            windowTitle: window.title,
            bundleIdentifier: window.bundleIdentifier,
            isRemoteStreamWindow: window.isRemoteStreamWindow,
            isAlreadyManaged: false
        )
        presentSmartBuilder(for: candidate, seedWindowIDs: [window.id])
    }

    func openSmartLogicalGroupBuilder(fromDiscoveredSection section: DiscoveredAppSection) {
        guard let sample = section.windows.first else { return }
        let candidate = WindowMatchCandidate(
            id: sample.id,
            appName: sample.appName,
            windowTitle: sample.title,
            bundleIdentifier: sample.bundleIdentifier,
            isRemoteStreamWindow: sample.isRemoteStreamWindow,
            isAlreadyManaged: false
        )
        presentSmartBuilder(for: candidate, seedWindowIDs: section.windows.map(\.id))
    }

    func openSmartLogicalGroupBuilder(fromAppGroup group: AppGroup) {
        if group.isLogicalGroup {
            openEditLogicalGroupEditor(groupID: group.id)
            return
        }
        guard let sample = group.windows.first else { return }
        let candidate = WindowMatchCandidate(
            id: sample.id,
            appName: sample.appName,
            windowTitle: sample.title,
            bundleIdentifier: sample.bundleIdentifier,
            isRemoteStreamWindow: sample.isRemoteStreamWindow,
            isAlreadyManaged: true
        )
        presentSmartBuilder(for: candidate, seedWindowIDs: group.windows.map(\.id))
    }

    private func presentSmartBuilder(for sample: WindowMatchCandidate, seedWindowIDs: [CGWindowID]) {
        guard isAccessibilityTrusted else {
            requestAccessibilityPermission()
            return
        }
        let suggestions = LogicalGroupStore.generateSmartSuggestions(
            from: sample,
            allCandidates: allWindowMatchCandidates
        )
        let preferred = suggestions.first
        let draft = LogicalGroupDefinition(
            name: preferred?.suggestedGroupName ?? sample.appName,
            iconSymbol: LogicalGroupDefinition.autoIconSymbol,
            isEnabled: true,
            sourceScope: preferred?.sourceScope ?? .all,
            combinator: preferred?.combinator ?? .all,
            conditions: preferred?.conditions ?? [],
            autoCaptureMatchedWindows: preferred?.autoCaptureMatchedWindows ?? true
        )
        activeLogicalGroupEditor = LogicalGroupEditorContext(
            draft: draft,
            isCreatingNew: true,
            sampleCandidate: sample,
            seedWindowIDs: seedWindowIDs
        )
        overlayTab = .logicalGroups
        isWindowPickerPresented = true
        containerController?.bringContainerToFront(activateApp: true)
        refreshDiscoveredWindows()
    }

    func cancelLogicalGroupEditor() {
        activeLogicalGroupEditor = nil
    }

    func saveLogicalGroupFromEditor(_ context: LogicalGroupEditorContext) {
        let saved = logicalGroupStore.upsertGroup(context.draft)
        let seedSet = Set(context.seedWindowIDs)

        if saved.isManualOnlyGroup {
            for wid in seedSet {
                manualWindowGroupOverrides[wid] = saved.id
            }
        } else {
            // Ensure explicitly seeded windows aren't pinned to a different group
            for wid in seedSet {
                if manualWindowGroupOverrides[wid] != nil {
                    manualWindowGroupOverrides.removeValue(forKey: wid)
                }
            }
        }

        activeLogicalGroupEditor = nil
        rebuildAppGroupsPreservingOrder()

        let shouldPullExternal = (saved.isEnabled && !saved.isManualOnlyGroup && saved.autoCaptureMatchedWindows) || !seedSet.isEmpty
        guard shouldPullExternal else {
            let countInGroup = appGroups.first(where: { $0.id == saved.id })?.windows.count ?? 0
            showStatus("已保存逻辑分组「\(saved.name)」（当前组内 \(countInGroup) 个窗口）")
            return
        }

        let excludedPIDs: Set<pid_t> = [selfPID]
        let excludedWIDs = managedWindowIDs
        Task.detached(priority: .userInitiated) {
            let sections = AccessibilityBridge.discoverWindows(
                excludingPIDs: excludedPIDs,
                excludingWindowIDs: excludedWIDs
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                var toCapture: [DiscoveredWindow] = []
                for section in sections {
                    for win in section.windows {
                        let matchesRule = saved.isEnabled &&
                            !saved.isManualOnlyGroup &&
                            saved.autoCaptureMatchedWindows &&
                            saved.matches(
                                appName: win.appName,
                                windowTitle: win.title,
                                bundleIdentifier: win.bundleIdentifier,
                                isRemoteStream: win.isRemoteStreamWindow
                            )
                        let isSeeded = seedSet.contains(win.id)
                        if matchesRule || isSeeded {
                            if saved.isManualOnlyGroup && isSeeded {
                                self.manualWindowGroupOverrides[win.id] = saved.id
                            }
                            toCapture.append(win)
                        }
                    }
                }

                if !toCapture.isEmpty {
                    for (idx, win) in toCapture.enumerated() {
                        let isLast = (idx == toCapture.count - 1)
                        self.captureWindow(win, activateImmediately: isLast, isManualUserCapture: false)
                    }
                    let totalInGroup = self.appGroups.first(where: { $0.id == saved.id })?.windows.count ?? toCapture.count
                    self.showStatus("分组「\(saved.name)」已生效，共聚合 \(totalInGroup) 个窗口")
                } else {
                    self.rebuildAppGroupsPreservingOrder()
                    if let grp = self.appGroups.first(where: { $0.id == saved.id }),
                       let firstWin = grp.windows.first {
                        self.selectWindow(firstWin.id)
                        self.showStatus("分组「\(saved.name)」已生效，共聚合 \(grp.windows.count) 个窗口")
                    } else {
                        self.discoveredSections = sections
                        self.showStatus("已保存分组「\(saved.name)」")
                    }
                }
            }
        }
    }

    func pullMatchingWindowsIntoLogicalGroup(_ groupID: String, openEditorIfNoneFound: Bool = false) {
        guard let def = logicalGroupStore.group(forID: groupID) else { return }
        if def.isManualOnlyGroup {
            if openEditorIfNoneFound {
                openWindowPicker()
            }
            showStatus("「\(def.name)」为自由分组，可右键任意窗口或从可收入列表移入")
            return
        }

        rebuildAppGroupsPreservingOrder()
        let excludedPIDs: Set<pid_t> = [selfPID]
        let excludedWIDs = managedWindowIDs
        Task.detached(priority: .userInitiated) {
            let sections = AccessibilityBridge.discoverWindows(
                excludingPIDs: excludedPIDs,
                excludingWindowIDs: excludedWIDs
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                var matched: [DiscoveredWindow] = []
                for section in sections {
                    for win in section.windows where def.matches(
                        appName: win.appName,
                        windowTitle: win.title,
                        bundleIdentifier: win.bundleIdentifier,
                        isRemoteStream: win.isRemoteStreamWindow
                    ) {
                        matched.append(win)
                    }
                }
                if !matched.isEmpty {
                    for (idx, win) in matched.enumerated() {
                        let isLast = (idx == matched.count - 1)
                        self.captureWindow(win, activateImmediately: isLast, isManualUserCapture: false)
                    }
                    self.showStatus("已向「\(def.name)」拉取 \(matched.count) 个匹配窗口")
                } else {
                    self.discoveredSections = sections
                    let currentCount = self.appGroups.first(where: { $0.id == groupID })?.windows.count ?? 0
                    if currentCount == 0 && openEditorIfNoneFound {
                        self.openEditLogicalGroupEditor(groupID: groupID)
                    }
                    self.showStatus("当前没有发现新的符合「\(def.name)」规则的外部窗口")
                }
            }
        }
    }

    func toggleLogicalGroupEnabled(_ groupID: String) {
        guard let existing = logicalGroupStore.group(forID: groupID) else { return }
        let next = !existing.isEnabled
        logicalGroupStore.setGroupEnabled(groupID, isEnabled: next)
        rebuildAppGroupsPreservingOrder()
        if next && existing.autoCaptureMatchedWindows && !existing.isManualOnlyGroup {
            pullMatchingWindowsIntoLogicalGroup(groupID)
        } else {
            showStatus(next ? "已启用逻辑分组「\(existing.name)」" : "已暂停逻辑分组「\(existing.name)」规则匹配")
        }
    }

    func toggleLogicalGroupAutoCapture(_ groupID: String) {
        guard let existing = logicalGroupStore.group(forID: groupID) else { return }
        let next = !existing.autoCaptureMatchedWindows
        logicalGroupStore.setAutoCapture(groupID, enabled: next)
        if next && existing.isEnabled && !existing.isManualOnlyGroup {
            pullMatchingWindowsIntoLogicalGroup(groupID)
        } else {
            showStatus(next ? "已开启「\(existing.name)」自动收入匹配窗口" : "已关闭「\(existing.name)」自动收入匹配窗口")
        }
    }

    func moveLogicalGroupPriority(groupID: String, delta: Int) {
        logicalGroupStore.moveGroup(id: groupID, delta: delta)
        rebuildAppGroupsPreservingOrder()
    }

    func deleteLogicalGroup(_ groupID: String) {
        let name = logicalGroupStore.group(forID: groupID)?.name ?? "逻辑分组"
        logicalGroupStore.removeGroup(id: groupID)
        for (wid, targetGID) in Array(manualWindowGroupOverrides) where targetGID == groupID {
            manualWindowGroupOverrides.removeValue(forKey: wid)
        }
        if activeLogicalGroupEditor?.draft.id == groupID {
            activeLogicalGroupEditor = nil
        }
        rebuildAppGroupsPreservingOrder()
        showStatus("已解散逻辑分组「\(name)」，组内窗口已自动回退默认应用分组")
    }

    func moveWindowToGroup(windowID: CGWindowID, targetGroupID: String) {
        manualWindowGroupOverrides[windowID] = targetGroupID
        rebuildAppGroupsPreservingOrder()
        if activeWindowID == windowID {
            selectedAppGroupID = targetGroupID
            lastSelectedWindowByGroup[targetGroupID] = windowID
        }
        let targetName = appGroups.first(where: { $0.id == targetGroupID })?.appName
            ?? logicalGroupStore.group(forID: targetGroupID)?.name
            ?? "目标分组"
        showStatus("已将窗口移入分组「\(targetName)」")
    }

    func captureDiscoveredWindowIntoGroup(_ discovered: DiscoveredWindow, targetGroupID: String) {
        manualWindowGroupOverrides[discovered.id] = targetGroupID
        captureWindow(discovered, activateImmediately: true, isManualUserCapture: true)
    }

    func moveAllWindowsOfGroup(_ sourceGroupID: String, toGroupID targetGroupID: String) {
        guard sourceGroupID != targetGroupID,
              let sourceGroup = appGroups.first(where: { $0.id == sourceGroupID }),
              !sourceGroup.windows.isEmpty else {
            return
        }
        for win in sourceGroup.windows {
            manualWindowGroupOverrides[win.id] = targetGroupID
        }
        rebuildAppGroupsPreservingOrder()
        let targetName = appGroups.first(where: { $0.id == targetGroupID })?.appName
            ?? logicalGroupStore.group(forID: targetGroupID)?.name
            ?? "目标分组"
        showStatus("已将 \(sourceGroup.windows.count) 个窗口合并入「\(targetName)」")
    }

    func clearManualGroupOverride(for windowID: CGWindowID) {
        guard manualWindowGroupOverrides.removeValue(forKey: windowID) != nil else { return }
        rebuildAppGroupsPreservingOrder()
        showStatus("已恢复窗口自动/默认分组")
    }

    private func resolveEffectiveGroupID(
        windowID: CGWindowID,
        defaultAppGroupID: String,
        appName: String,
        windowTitle: String,
        bundleIdentifier: String?,
        isRemoteStream: Bool
    ) -> String {
        if let manualGID = manualWindowGroupOverrides[windowID] {
            if manualGID == defaultAppGroupID ||
               logicalGroupStore.group(forID: manualGID) != nil ||
               appGroups.contains(where: { $0.id == manualGID }) {
                return manualGID
            }
            manualWindowGroupOverrides.removeValue(forKey: windowID)
        }
        if let matchedLogical = logicalGroupStore.firstMatchingGroup(
            appName: appName,
            windowTitle: windowTitle,
            bundleIdentifier: bundleIdentifier,
            isRemoteStream: isRemoteStream
        ) {
            return matchedLogical.id
        }
        return defaultAppGroupID
    }

    private func iconForLogicalGroup(_ def: LogicalGroupDefinition, memberWindows: [ManagedWindow]) -> (NSImage, String?) {
        if def.iconSymbol == LogicalGroupDefinition.autoIconSymbol {
            if let first = memberWindows.first,
               let runningApp = NSRunningApplication(processIdentifier: first.pid) {
                return (AccessibilityBridge.appIcon(for: runningApp), nil)
            }
            for section in discoveredSections {
                for win in section.windows where def.matches(
                    appName: win.appName,
                    windowTitle: win.title,
                    bundleIdentifier: win.bundleIdentifier,
                    isRemoteStream: win.isRemoteStreamWindow
                ) {
                    return (section.icon, nil)
                }
            }
            let fallback = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: def.name)
                ?? NSWorkspace.shared.icon(for: .applicationBundle)
            return (fallback, "square.stack.3d.up.fill")
        }
        let img = NSImage(systemSymbolName: def.iconSymbol, accessibilityDescription: def.name)
            ?? NSWorkspace.shared.icon(for: .applicationBundle)
        return (img, def.iconSymbol)
    }

    func rebuildAppGroupsPreservingOrder() {
        let previousGroupsByID = Dictionary(uniqueKeysWithValues: appGroups.map { ($0.id, $0) })
        let previousDefaultGroupOrder = appGroups.filter { !$0.isLogicalGroup }.map(\.id)
        var flatWindows = appGroups.flatMap(\.windows)

        // Two-pass check so manual overrides pointing to another non-logical group with windows remain valid
        let knownLogicalIDs = Set(logicalGroupStore.groups.map(\.id))
        let existingNonLogicalIDs = Set(previousDefaultGroupOrder)
        for idx in flatWindows.indices {
            let win = flatWindows[idx]
            let resolvedGID: String
            if let manualGID = manualWindowGroupOverrides[win.id],
               (manualGID == win.defaultAppGroupID || knownLogicalIDs.contains(manualGID) || existingNonLogicalIDs.contains(manualGID)) {
                resolvedGID = manualGID
            } else {
                manualWindowGroupOverrides.removeValue(forKey: win.id)
                if let matchedLogical = logicalGroupStore.firstMatchingGroup(
                    appName: win.appName,
                    windowTitle: win.title,
                    bundleIdentifier: win.bundleIdentifier,
                    isRemoteStream: win.isRemoteStreamWindow
                ) {
                    resolvedGID = matchedLogical.id
                } else {
                    resolvedGID = win.defaultAppGroupID
                }
            }
            flatWindows[idx].appGroupID = resolvedGID
        }

        var windowsByGroupID: [String: [ManagedWindow]] = [:]
        for win in flatWindows {
            windowsByGroupID[win.appGroupID, default: []].append(win)
        }

        var rebuilt: [AppGroup] = []
        var addedGroupIDs: Set<String> = []

        // 1. Saved Logical Groups in priority order
        for def in logicalGroupStore.groups {
            let members = windowsByGroupID[def.id] ?? []
            let (icon, customSym) = iconForLogicalGroup(def, memberWindows: members)
            let isRemote = def.sourceScope == .remoteOnly || (!members.isEmpty && members.allSatisfy(\.isRemoteStreamWindow))
            rebuilt.append(
                AppGroup(
                    id: def.id,
                    pid: members.first?.pid ?? 0,
                    bundleIdentifier: nil,
                    appName: def.name,
                    icon: icon,
                    isRemoteStreamApp: isRemote,
                    isLogicalGroup: true,
                    customIconSymbol: customSym,
                    windows: members
                )
            )
            addedGroupIDs.insert(def.id)
        }

        // 2. Remaining non-logical default app groups (preserving previous order, then newly uncovered default groups)
        var orderedDefaultIDs: [String] = []
        for gid in previousDefaultGroupOrder where !addedGroupIDs.contains(gid) {
            if let members = windowsByGroupID[gid], !members.isEmpty {
                orderedDefaultIDs.append(gid)
                addedGroupIDs.insert(gid)
            }
        }
        for win in flatWindows where !addedGroupIDs.contains(win.appGroupID) {
            orderedDefaultIDs.append(win.appGroupID)
            addedGroupIDs.insert(win.appGroupID)
        }

        for gid in orderedDefaultIDs {
            guard let members = windowsByGroupID[gid], let sample = members.first else { continue }
            let icon: NSImage
            if let prev = previousGroupsByID[gid], !prev.isLogicalGroup {
                icon = prev.icon
            } else if let runningApp = NSRunningApplication(processIdentifier: sample.pid) {
                icon = AccessibilityBridge.appIcon(for: runningApp)
            } else {
                icon = NSWorkspace.shared.icon(for: .applicationBundle)
            }
            rebuilt.append(
                AppGroup(
                    id: gid,
                    pid: sample.pid,
                    bundleIdentifier: sample.bundleIdentifier,
                    appName: sample.appName,
                    icon: icon,
                    isRemoteStreamApp: RemoteStreamDetector.isOpenUUDockProxy(bundleIdentifier: sample.bundleIdentifier),
                    isLogicalGroup: false,
                    customIconSymbol: nil,
                    windows: members
                )
            )
        }

        appGroups = rebuilt

        if let activeID = activeWindowID,
           let ownerGroup = appGroups.first(where: { $0.windows.contains(where: { $0.id == activeID }) }) {
            selectedAppGroupID = ownerGroup.id
            lastSelectedWindowByGroup[ownerGroup.id] = activeID
        } else if let selID = selectedAppGroupID,
                  appGroups.contains(where: { $0.id == selID && !$0.windows.isEmpty }) {
            // Keep existing valid selection
        } else {
            selectedAppGroupID = appGroups.first(where: { !$0.windows.isEmpty })?.id
        }
    }

    func containerWillMinimize() {
        isContainerMinimized = true
        guard let active = activeWindow else { return }
        let parkingOrigin = ScreenCoordinateConverter.safeParkingOrigin()
        suppressAXObserver(for: 0.35)
        axMutationQueue.async {
            AccessibilityBridge.parkWindow(active.axElement, at: parkingOrigin)
        }
    }

    func containerDidDeminiaturize() {
        isContainerMinimized = false
        if let active = activeWindow, !isWindowPickerPresented {
            activateAndOrderHostedWindow(active, previousWindow: nil, forceResize: true)
        }
    }

    // MARK: - Internal Helpers

    private func suppressAXObserver(for duration: TimeInterval) {
        let target = CFAbsoluteTimeGetCurrent() + duration
        if target > suppressAXMoveObserverUntil {
            suppressAXMoveObserverUntil = target
        }
    }

    private static func resolveViewportAroundAspectLockedWindow(
        desiredViewport: CGRect,
        desiredHosted: CGRect,
        actualHosted: CGRect
    ) -> CGRect {
        var resolved = desiredViewport
        let dx = actualHosted.origin.x - desiredHosted.origin.x
        let dy = actualHosted.origin.y - desiredHosted.origin.y
        if abs(dx) > 1.5 {
            resolved.origin.x += dx
        }
        if abs(dy) > 1.5 {
            resolved.origin.y += dy
        }
        if actualHosted.width > resolved.width + 1.5 {
            resolved.size.width = actualHosted.width
        }
        if actualHosted.height > resolved.height + 1.5 {
            resolved.size.height = actualHosted.height
        }
        return resolved
    }

    private func activateAndOrderHostedWindow(
        _ target: ManagedWindow,
        previousWindow: ManagedWindow?,
        forceResize: Bool = false,
        unminimizeTarget: Bool = false
    ) {
        guard let controller = containerController else { return }
        let viewportRect = controller.viewportQuartzRect()
        let isAspectLocked = target.isAspectRatioLocked
        let desiredHostedRect = isAspectLocked
            ? ScreenCoordinateConverter.aspectFitRect(in: viewportRect, aspectRatio: target.preferredAspectRatio)
            : viewportRect
        let parkingOrigin = ScreenCoordinateConverter.safeParkingOrigin()
        let cachedSize = forceResize ? nil : lastAppliedSizeByWindow[target.id]
        let myPID = selfPID

        isSwitchingWindow = true
        suppressAXObserver(for: 0.60)
        postSwitchBurialGuardUntil = CFAbsoluteTimeGetCurrent() + 0.75

        // When transitioning into an aspect-locked window, pre-frame the matte strips so parking previousWindow
        // never exposes desktop wallpaper in the letterbox/pillarbox margins during Z-order settlement.
        if isAspectLocked {
            controller.setViewportCutout(quartzRect: desiredHostedRect)
        }

        // Keep WindowGear visible at the front during transition; never jump to target.id's old buried Z-order.
        controller.keepContainerFrontNonActivating()

        axMutationQueue.async { [weak self] in
            // 1. Place & size the NEW target window into the viewport FIRST (while previousWindow still covers the hole)
            //    so the viewport never flashes empty desktop/background, and target never raises at its parked corner first!
            let actualRect = AccessibilityBridge.setFrame(
                target.axElement,
                frame: desiredHostedRect,
                skipSizeIfMatching: cachedSize,
                interactive: !unminimizeTarget && cachedSize != nil
            )

            // 2. Raise & activate target directly over previousWindow at the exact viewport coordinates
            AccessibilityBridge.raiseAndActivate(
                window: target.axElement,
                windowID: target.id,
                pid: target.pid,
                unminimizeFirst: unminimizeTarget
            )

            // 3. Only AFTER target is already covering the viewport, park previousWindow invisibly from underneath
            if let prev = previousWindow, prev.id != target.id {
                AccessibilityBridge.parkWindow(prev.axElement, at: parkingOrigin)
            }

            // 4. Wait up to ~240ms in short steps for WindowServer to confirm exact target.id is above other apps
            var reachedFront = AccessibilityBridge.isExactWindowAboveOtherApps(
                windowID: target.id,
                pid: target.pid,
                selfPID: myPID
            )
            if !reachedFront {
                let waitSteps: [TimeInterval] = [0.025, 0.040, 0.055, 0.060, 0.060]
                for (stepIdx, delay) in waitSteps.enumerated() {
                    Thread.sleep(forTimeInterval: delay)
                    if stepIdx == 1 {
                        AccessibilityBridge.raiseAndActivate(
                            window: target.axElement,
                            windowID: target.id,
                            pid: target.pid,
                            unminimizeFirst: false
                        )
                    }
                    if AccessibilityBridge.isExactWindowAboveOtherApps(
                        windowID: target.id,
                        pid: target.pid,
                        selfPID: myPID
                    ) {
                        reachedFront = true
                        break
                    }
                }
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.isSwitchingWindow = false
                self.lastAppliedSizeByWindow[target.id] = actualRect.size
                self.lastAppliedOriginByWindow[target.id] = actualRect.origin
                guard self.activeWindowID == target.id, self.shouldUseTransparentViewportCutout else { return }

                self.suppressAXObserver(for: 0.35)
                if isAspectLocked {
                    let currentVP = self.containerController?.viewportQuartzRect() ?? viewportRect
                    let currentDesiredHosted = ScreenCoordinateConverter.aspectFitRect(
                        in: currentVP,
                        aspectRatio: target.preferredAspectRatio
                    )
                    let resolvedVP = Self.resolveViewportAroundAspectLockedWindow(
                        desiredViewport: currentVP,
                        desiredHosted: currentDesiredHosted,
                        actualHosted: actualRect
                    )
                    self.containerController?.wrapContainerAroundViewport(
                        quartzRect: resolvedVP,
                        cutoutQuartzRect: actualRect
                    )
                } else {
                    self.containerController?.wrapContainerAroundViewport(
                        quartzRect: actualRect,
                        cutoutQuartzRect: nil
                    )
                }

                if reachedFront {
                    self.containerController?.orderContainerAbove(windowID: target.id)
                } else {
                    self.containerController?.keepContainerFrontNonActivating()
                }

                // Follow-up settle pass in case a heavy app completes its first-resize raise slightly later
                for settleDelayNs: UInt64 in [140_000_000, 320_000_000] {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: settleDelayNs)
                        guard let self,
                              !self.isSwitchingWindow,
                              self.activeWindowID == target.id,
                              self.shouldUseTransparentViewportCutout else {
                            return
                        }
                        if AccessibilityBridge.isExactWindowAboveOtherApps(
                            windowID: target.id,
                            pid: target.pid,
                            selfPID: myPID
                        ) {
                            self.containerController?.orderContainerAbove(windowID: target.id)
                        } else if CFAbsoluteTimeGetCurrent() < self.postSwitchBurialGuardUntil {
                            self.containerController?.keepContainerFrontNonActivating()
                        }
                    }
                }
            }
        }
    }

    private func setupActiveWindowObserver() {
        activeWindowObserver = ActiveWindowAXObserver { [weak self] event in
            guard let self else { return }
            switch event {
            case .movedOrResized(let wid, let newQuartzFrame):
                guard wid == self.activeWindowID,
                      self.shouldUseTransparentViewportCutout,
                      !self.isSwitchingWindow,
                      !self.isInteractiveContainerDraggingOrResizing,
                      CFAbsoluteTimeGetCurrent() > self.suppressAXMoveObserverUntil else {
                    return
                }
                // Ignore if window was somehow parked
                guard !ScreenCoordinateConverter.isEffectivelyOffScreen(newQuartzFrame) else { return }
                if let (gIdx, wIdx) = self.findWindowIndices(wid),
                   self.appGroups[gIdx].windows[wIdx].isAspectRatioLocked {
                    var activeWin = self.appGroups[gIdx].windows[wIdx]
                    let knownSize = self.lastAppliedSizeByWindow[wid]
                    let isPositionOnlyMove = knownSize.map {
                        abs(newQuartzFrame.width - $0.width) <= 2.5 && abs(newQuartzFrame.height - $0.height) <= 2.5
                    } ?? false

                    if isPositionOnlyMove, let controller = self.containerController {
                        let currentVP = controller.viewportQuartzRect()
                        let expectedFitted = ScreenCoordinateConverter.aspectFitRect(
                            in: currentVP,
                            aspectRatio: activeWin.preferredAspectRatio
                        )
                        let dx = newQuartzFrame.origin.x - expectedFitted.origin.x
                        let dy = newQuartzFrame.origin.y - expectedFitted.origin.y
                        let shiftedVP = CGRect(
                            x: currentVP.origin.x + dx,
                            y: currentVP.origin.y + dy,
                            width: currentVP.width,
                            height: currentVP.height
                        )
                        self.suppressAXObserver(for: 0.15)
                        controller.wrapContainerAroundViewport(quartzRect: shiftedVP, cutoutQuartzRect: newQuartzFrame)
                        controller.orderContainerAbove(windowID: wid)
                    } else if newQuartzFrame.width >= 100 && newQuartzFrame.height >= 100 {
                        // Remote stream window updated its own frame externally (e.g. OpenUU remote host resized):
                        // adopt the new remote stream aspect ratio and re-fit smoothly inside our current viewport.
                        let updatedAspect = RemoteStreamDetector.validAspectRatio(
                            for: newQuartzFrame.size,
                            fallback: activeWin.preferredAspectRatio
                        )
                        activeWin.preferredAspectRatio = updatedAspect
                        self.appGroups[gIdx].windows[wIdx] = activeWin

                        let now = CFAbsoluteTimeGetCurrent()
                        if now - (self.lastExternalAspectSyncAtByWindow[wid] ?? 0) > 0.8 {
                            self.lastExternalAspectSyncAtByWindow[wid] = now
                            self.activateAndOrderHostedWindow(activeWin, previousWindow: nil, forceResize: true)
                        } else {
                            self.lastAppliedSizeByWindow[wid] = newQuartzFrame.size
                            self.containerController?.wrapContainerAroundViewport(
                                quartzRect: newQuartzFrame,
                                cutoutQuartzRect: newQuartzFrame
                            )
                            self.containerController?.orderContainerAbove(windowID: wid)
                        }
                    }
                    return
                }

                self.lastAppliedSizeByWindow[wid] = newQuartzFrame.size
                self.lastAppliedOriginByWindow[wid] = newQuartzFrame.origin
                self.containerController?.wrapContainerAroundViewport(quartzRect: newQuartzFrame, cutoutQuartzRect: nil)
                self.containerController?.orderContainerAbove(windowID: wid)

            case .titleChanged(let wid, let newTitle):
                self.updateWindowTitle(wid, title: newTitle)

            case .destroyed(let wid):
                self.handleWindowDestroyed(wid)
            }
        }
    }

    private func setupGlobalMouseMonitor() {
        // Whenever the user clicks inside the hosted third-party window, macOS raises that window by 1 slot.
        // Calling order(.above, relativeTo: activeWindowID) keeps our borderless chrome panel at Z(activeWindow) + 1
        // (still below any child dialogs or other frontmost apps!).
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      !self.isSwitchingWindow,
                      !self.isContainerMinimized,
                      self.shouldUseTransparentViewportCutout,
                      let active = self.activeWindow else {
                    return
                }
                // During the 0.75s post-switch window, never bury the container if target hasn't finished rising yet
                if CFAbsoluteTimeGetCurrent() < self.postSwitchBurialGuardUntil &&
                   !AccessibilityBridge.isExactWindowAboveOtherApps(windowID: active.id, pid: active.pid, selfPID: self.selfPID) {
                    self.containerController?.keepContainerFrontNonActivating()
                } else {
                    self.containerController?.orderContainerAbove(windowID: active.id)
                }
            }
        }
    }

    private func updateWindowTitle(_ wid: CGWindowID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        for gIdx in appGroups.indices {
            if let wIdx = appGroups[gIdx].windows.firstIndex(where: { $0.id == wid }) {
                if appGroups[gIdx].windows[wIdx].title != trimmed {
                    appGroups[gIdx].windows[wIdx].title = trimmed
                }
                return
            }
        }
    }

    private func handleWindowDestroyed(_ wid: CGWindowID) {
        let wasActive = (wid == activeWindowID)
        manualWindowGroupOverrides.removeValue(forKey: wid)
        guard let (group, _) = removeManagedWindow(wid) else { return }
        lastAppliedSizeByWindow.removeValue(forKey: wid)
        lastAppliedOriginByWindow.removeValue(forKey: wid)
        lastExternalAspectSyncAtByWindow.removeValue(forKey: wid)
        RecoveryStore.saveSnapshot(allManagedWindows)

        if wasActive {
            if let next = chooseFallbackWindow(afterRemovingFrom: group.id) {
                selectWindow(next.id)
            } else {
                selectedAppGroupID = nil
                activeWindowID = nil
                activeWindowObserver?.stop()
                containerController?.updateViewportPresentation()
            }
        }
    }

    private func insertManagedWindow(_ window: ManagedWindow) {
        if let idx = appGroups.firstIndex(where: { $0.id == window.appGroupID }) {
            appGroups[idx].windows.append(window)
            if appGroups[idx].isLogicalGroup,
               let def = logicalGroupStore.group(forID: window.appGroupID) {
                let (icon, customSym) = iconForLogicalGroup(def, memberWindows: appGroups[idx].windows)
                appGroups[idx].icon = icon
                appGroups[idx].customIconSymbol = customSym
                appGroups[idx].isRemoteStreamApp = def.sourceScope == .remoteOnly || appGroups[idx].windows.allSatisfy(\.isRemoteStreamWindow)
            }
        } else if let def = logicalGroupStore.group(forID: window.appGroupID) {
            let (icon, customSym) = iconForLogicalGroup(def, memberWindows: [window])
            let newGroup = AppGroup(
                id: def.id,
                pid: window.pid,
                bundleIdentifier: nil,
                appName: def.name,
                icon: icon,
                isRemoteStreamApp: def.sourceScope == .remoteOnly || window.isRemoteStreamWindow,
                isLogicalGroup: true,
                customIconSymbol: customSym,
                windows: [window]
            )
            appGroups.append(newGroup)
        } else {
            let icon: NSImage
            if let runningApp = NSRunningApplication(processIdentifier: window.pid) {
                icon = AccessibilityBridge.appIcon(for: runningApp)
            } else {
                icon = NSWorkspace.shared.icon(for: .applicationBundle)
            }
            let newGroup = AppGroup(
                id: window.appGroupID,
                pid: window.pid,
                bundleIdentifier: window.bundleIdentifier,
                appName: window.appName,
                icon: icon,
                isRemoteStreamApp: RemoteStreamDetector.isOpenUUDockProxy(bundleIdentifier: window.bundleIdentifier),
                isLogicalGroup: false,
                customIconSymbol: nil,
                windows: [window]
            )
            appGroups.append(newGroup)
        }
    }

    private func findWindowIndices(_ windowID: CGWindowID) -> (Int, Int)? {
        for gIdx in appGroups.indices {
            if let wIdx = appGroups[gIdx].windows.firstIndex(where: { $0.id == windowID }) {
                return (gIdx, wIdx)
            }
        }
        return nil
    }

    private func findWindow(_ windowID: CGWindowID) -> (AppGroup, ManagedWindow)? {
        for group in appGroups {
            if let win = group.windows.first(where: { $0.id == windowID }) {
                return (group, win)
            }
        }
        return nil
    }

    private func removeManagedWindow(_ windowID: CGWindowID) -> (AppGroup, ManagedWindow)? {
        for gIdx in appGroups.indices {
            if let wIdx = appGroups[gIdx].windows.firstIndex(where: { $0.id == windowID }) {
                let groupSnapshot = appGroups[gIdx]
                let removed = appGroups[gIdx].windows.remove(at: wIdx)
                if appGroups[gIdx].windows.isEmpty {
                    lastSelectedWindowByGroup.removeValue(forKey: groupSnapshot.id)
                    if !appGroups[gIdx].isLogicalGroup {
                        appGroups.remove(at: gIdx)
                    } else if let def = logicalGroupStore.group(forID: groupSnapshot.id) {
                        let (icon, customSym) = iconForLogicalGroup(def, memberWindows: [])
                        appGroups[gIdx].icon = icon
                        appGroups[gIdx].customIconSymbol = customSym
                    }
                } else if lastSelectedWindowByGroup[groupSnapshot.id] == windowID {
                    lastSelectedWindowByGroup[groupSnapshot.id] = appGroups[gIdx].windows.last?.id
                }
                return (groupSnapshot, removed)
            }
        }
        return nil
    }

    private func chooseFallbackWindow(afterRemovingFrom groupID: String) -> ManagedWindow? {
        if let sameGroup = appGroups.first(where: { $0.id == groupID }),
           let nextInSame = sameGroup.windows.last {
            return nextInSame
        }
        if let firstGroup = appGroups.first(where: { !$0.windows.isEmpty }) {
            if let remembered = lastSelectedWindowByGroup[firstGroup.id],
               let match = firstGroup.windows.first(where: { $0.id == remembered }) {
                return match
            }
            return firstGroup.windows.first
        }
        return nil
    }

    private func showStatus(_ message: String) {
        statusMessage = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if self?.statusMessage == message {
                self?.statusMessage = nil
            }
        }
    }

    // MARK: - Workspace Process Observers & Health Polling

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        let terminateObs = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.handleProcessTerminated(pid: pid)
            }
        }

        let activateObs = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            Task { @MainActor [weak self] in
                self?.handleExternalApplicationActivated(app)
            }
        }

        workspaceObservers = [terminateObs, activateObs]
    }

    private func handleProcessTerminated(pid: pid_t) {
        let affectedIDs = allManagedWindows.filter { $0.pid == pid }.map(\.id)
        guard !affectedIDs.isEmpty else { return }

        var needsReselect = false
        var lastGroupID = ""
        for wid in affectedIDs {
            if wid == activeWindowID {
                needsReselect = true
            }
            manualWindowGroupOverrides.removeValue(forKey: wid)
            lastAppliedSizeByWindow.removeValue(forKey: wid)
            lastAppliedOriginByWindow.removeValue(forKey: wid)
            lastExternalAspectSyncAtByWindow.removeValue(forKey: wid)
            if let (group, _) = removeManagedWindow(wid) {
                lastGroupID = group.id
            }
        }
        RecoveryStore.saveSnapshot(allManagedWindows)

        if needsReselect {
            if let next = chooseFallbackWindow(afterRemovingFrom: lastGroupID) {
                selectWindow(next.id)
            } else {
                selectedAppGroupID = nil
                activeWindowID = nil
                activeWindowObserver?.stop()
                containerController?.updateViewportPresentation()
            }
        }
    }

    private func handleExternalApplicationActivated(_ app: NSRunningApplication) {
        guard !isSwitchingWindow,
              !isContainerMinimized,
              !isWindowPickerPresented,
              app.processIdentifier != selfPID,
              !appGroups.isEmpty else {
            return
        }

        let managedSet = managedWindowIDs
        let currentActiveID = activeWindowID

        Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let focused = AccessibilityBridge.focusedWindow(of: app),
                  managedSet.contains(focused.id) else {
                return
            }

            await MainActor.run { [weak self] in
                guard let self, !self.isSwitchingWindow, !self.isWindowPickerPresented else { return }
                if focused.id == currentActiveID {
                    self.containerController?.orderContainerAbove(windowID: focused.id)
                } else {
                    self.selectWindow(focused.id)
                }
            }
        }
    }

    private func startTimers() {
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let nowTrusted = AccessibilityBridge.isTrusted(prompt: false)
                if nowTrusted != self.isAccessibilityTrusted {
                    self.isAccessibilityTrusted = nowTrusted
                    self.containerController?.updateViewportPresentation()
                    if nowTrusted {
                        self.performStartupAutoCaptureIfNeeded()
                        self.showStatus("辅助功能权限已就绪，现在可以添加窗口了")
                    }
                }
            }
        }

        healthTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollManagedWindowsLivenessAndTitles()
                self?.pollLiveAutoCaptureWindowsIfEnabled()
            }
        }
    }

    private func pollLiveAutoCaptureWindowsIfEnabled() {
        let hasLiveAppRules = autoCaptureStore.alsoAutoCaptureNewWindowsWhileRunning && autoCaptureStore.hasAnyEnabledAutoCaptureRules
        let hasLiveLogicalGroups = logicalGroupStore.hasAnyAutoCaptureGroups
        guard isAccessibilityTrusted,
              !isContainerMinimized,
              (hasLiveAppRules || hasLiveLogicalGroups) else {
            return
        }

        let excludedPIDs: Set<pid_t> = [selfPID]
        let excludedWIDs = managedWindowIDs.union(manuallyReleasedWindowIDs)

        Task.detached(priority: .utility) {
            let sections = AccessibilityBridge.discoverWindows(
                excludingPIDs: excludedPIDs,
                excludingWindowIDs: excludedWIDs
            )
            guard !sections.isEmpty else { return }

            await MainActor.run { [weak self] in
                guard let self else { return }
                let liveAppRulesActive = self.autoCaptureStore.alsoAutoCaptureNewWindowsWhileRunning && self.autoCaptureStore.hasAnyEnabledAutoCaptureRules
                let liveLogicalActive = self.logicalGroupStore.hasAnyAutoCaptureGroups
                guard liveAppRulesActive || liveLogicalActive else { return }

                for section in sections {
                    let bundleID = section.windows.first?.bundleIdentifier
                    let appRuleMatches = liveAppRulesActive &&
                        self.autoCaptureStore.isAutoCaptureEnabled(bundleIdentifier: bundleID, appName: section.appName)

                    for win in section.windows {
                        guard !self.managedWindowIDs.contains(win.id),
                              !self.manuallyReleasedWindowIDs.contains(win.id) else {
                            continue
                        }
                        let logicalGroupMatches: Bool
                        if liveLogicalActive,
                           let matchedGroup = self.logicalGroupStore.firstMatchingGroup(
                               appName: win.appName,
                               windowTitle: win.title,
                               bundleIdentifier: win.bundleIdentifier,
                               isRemoteStream: win.isRemoteStreamWindow
                           ),
                           matchedGroup.autoCaptureMatchedWindows {
                            logicalGroupMatches = true
                        } else {
                            logicalGroupMatches = false
                        }

                        guard appRuleMatches || logicalGroupMatches else { continue }
                        let shouldActivate = (self.activeWindowID == nil && !self.isWindowPickerPresented)
                        self.captureWindow(win, activateImmediately: shouldActivate, isManualUserCapture: false)
                    }
                }
            }
        }
    }

    private func pollManagedWindowsLivenessAndTitles() {
        let snapshot = allManagedWindows
        guard !snapshot.isEmpty else { return }

        Task.detached(priority: .utility) {
            var deadIDs: [CGWindowID] = []
            var updatedTitles: [CGWindowID: String] = [:]

            for win in snapshot {
                if !AccessibilityBridge.isWindowAlive(win.axElement, expectedWindowID: win.id) {
                    deadIDs.append(win.id)
                    continue
                }
                if let liveTitle = AccessibilityBridge.copyString(win.axElement, attribute: kAXTitleAttribute as String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !liveTitle.isEmpty,
                   liveTitle != win.title {
                    updatedTitles[win.id] = liveTitle
                }
            }

            guard !deadIDs.isEmpty || !updatedTitles.isEmpty else { return }
            let deadIDsSnapshot = deadIDs
            let updatedTitlesSnapshot = updatedTitles

            await MainActor.run { [weak self] in
                guard let self else { return }

                for (wid, newTitle) in updatedTitlesSnapshot {
                    self.updateWindowTitle(wid, title: newTitle)
                }

                for wid in deadIDsSnapshot {
                    self.handleWindowDestroyed(wid)
                }
            }
        }
    }
}
