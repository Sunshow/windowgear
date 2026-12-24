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
    func beginPanelMove() -> PanelMove?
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
    func beginPanelMove() -> PanelMove? { nil }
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
    @Published private(set) var activeWindowID: CGWindowID? {
        didSet {
            if activeWindowID == nil {
                cancelWindowInteraction()
                pendingParking.removeAll()
                lastPresentedWindowID = nil
            }
        }
    }
    @Published var isSidebarCollapsed: Bool = false {
        didSet {
            guard oldValue != isSidebarCollapsed else { return }
            containerController?.updateViewportPresentation()
            if let active = activeWindow, !isWindowPickerPresented {
                activateAndOrderHostedWindow(active, forceResize: true)
            }
        }
    }
    @Published var isWindowPickerPresented: Bool = false {
        didSet {
            if isWindowPickerPresented { cancelWindowInteraction() }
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
    private struct HostedTransform {
        let window: ManagedWindow
        let initialDisplay: CGRect?
        var needsPlacement: Bool
        var movedAcrossDisplays = false
        var lastMove: CGRect?
        var panelMove: PanelMove?
    }
    private var hostedTransform: HostedTransform?
    /// Cooldown timestamp preventing resize ping-pong when a remote stream window updates its own resolution externally.
    private var lastExternalAspectSyncAtByWindow: [CGWindowID: CFAbsoluteTime] = [:]
    /// Windows explicitly released by the user in this session (won't be re-sucked by live auto-capture).
    private var manuallyReleasedWindowIDs: Set<CGWindowID> = []
    private var hasPerformedStartupAutoCapture: Bool = false
    private var autoCaptureCancellable: AnyCancellable?
    private var logicalGroupCancellable: AnyCancellable?
    private var updateServiceCancellable: AnyCancellable?

    private let windowDriver: any HostedWindowDriving
    private var interaction: WindowInteraction?
    /// Keep track of every outgoing tab, including intermediate selections that never finished raising.
    private var pendingParking: Set<CGWindowID> = []
    private var lastPresentedWindowID: CGWindowID?
    // Serialize writes to the same window. A parked or unresponsive tab must
    // never block the active tab's next move.
    private var mutationQueues: [CGWindowID: DispatchQueue] = [:]
    private var unrestored: [CGWindowID: ManagedWindow] = [:]
    private var pendingRecovery: [PersistedManagedWindowRecord] = []
    private var outstandingRestores = 0
    private var isTerminating = false
    private var quitReply: (() -> Void)?
    private var quitTimer: Timer?
    private var activeWindowObserver: ActiveWindowAXObserver?

    private var permissionTimer: Timer?
    private var healthTimer: Timer?
    private var isCheckingWindows = false
    private var isCheckingLiveCapture = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var globalMouseMonitor: Any?

    private var isSwitchingWindow: Bool = false
    private var isInteractiveContainerDraggingOrResizing: Bool = false
    private var suppressAXMoveObserverUntil: CFAbsoluteTime = 0
    private var isContainerMinimized: Bool = false

    init() {
        self.windowDriver = SystemHostedWindowDriver()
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
        let updater = UpdateService { NSApp.terminate(nil) }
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
        previewAppearanceMode: AppearanceMode = .dark,
        windowDriver: any HostedWindowDriving = SystemHostedWindowDriver()
    ) {
        let tempDefaults = UserDefaults(suiteName: "com.sunshow.windowgear.preview.\(UUID().uuidString)") ?? .standard
        self.windowDriver = windowDriver
        self.lastPresentedWindowID = activeWindowID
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
            currentVersion: "0.2.3",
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
        !isTerminating && isAccessibilityTrusted && !isContainerMinimized && !isWindowPickerPresented && activeWindow != nil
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
        if trusted { performStartupAutoCaptureIfNeeded() }
    }

    func performStartupAutoCaptureIfNeeded() {
        guard !isTerminating, !isInMemoryPreview else { return }
        guard isAccessibilityTrusted, !hasPerformedStartupAutoCapture else {
            refreshDiscoveredWindows()
            return
        }
        hasPerformedStartupAutoCapture = true
        let rescued = RecoveryStore.rescueStrandedWindows(selfPID: selfPID)
        pendingRecovery = RecoveryStore.loadSnapshot()
        if rescued > 0 {
            showStatus("已恢复上次退出时未能还原的 \(rescued) 个窗口")
        }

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
            activateAndOrderHostedWindow(active, forceResize: false)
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
        guard isAccessibilityTrusted, !isTerminating, !isInMemoryPreview else { return }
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
        guard !isTerminating else { return }
        manuallyReleasedWindowIDs.remove(discovered.id)

        guard !managedWindowIDs.contains(discovered.id) else {
            if activateImmediately {
                selectWindow(discovered.id)
            }
            return
        }

        containerController?.ensureContainerVisible()

        // A window may be recaptured while its previous restore is still in
        // flight. Never replace its original frame with a parking coordinate.
        let restoring = unrestored.removeValue(forKey: discovered.id)
        let previous = pendingRecovery.first {
            $0.windowID == discovered.id && $0.pid == discovered.pid && $0.bundleIdentifier == discovered.bundleIdentifier
        }
        pendingRecovery.removeAll { $0.windowID == discovered.id }
        let original = restoring?.pid == discovered.pid ? restoring?.originalFrame : previous?.originalFrame
        let safeOriginalFrame = ScreenCoordinateConverter.clampToVisibleScreen(original ?? discovered.frame)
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
        saveRecoverySnapshot()

        if activateImmediately {
            isWindowPickerPresented = false
            activeLogicalGroupEditor = nil
            selectWindow(managed.id, forceResize: true)
            if isManualUserCapture {
                let prefix = lockAspect ? "已等比收入" : "已收入"
                showStatus("\(prefix)：\(managed.appName) - \(managed.title)")
            }
        } else {
            let parkingOrigin = ScreenCoordinateConverter.safeParkingOrigin()
            suppressAXObserver(for: 0.25)
            // Already minimized tabs can stay asleep until they are actually selected.
            if !discovered.isMinimized {
                mutationQueue(for: managed.id).async {
                    AccessibilityBridge.parkWindow(managed.axElement, at: parkingOrigin)
                }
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

        // The picker already has this data. Re-scanning every application once
        // per captured tab contends with the placement AX requests in batch captures.
        if let index = discoveredSections.firstIndex(where: { $0.id == discovered.appGroupID }) {
            let section = discoveredSections[index]
            let remaining = section.windows.filter { $0.id != discovered.id }
            if remaining.isEmpty {
                discoveredSections.remove(at: index)
            } else {
                discoveredSections[index] = DiscoveredAppSection(
                    id: section.id, pid: section.pid, appName: section.appName, icon: section.icon,
                    isRemoteStreamApp: section.isRemoteStreamApp, windows: remaining
                )
            }
        }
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

    func selectWindow(_ windowID: CGWindowID, forceResize: Bool = false) {
        guard !isTerminating, let (group, targetWindow) = findWindow(windowID) else { return }
        if let previous = activeWindow, previous.id != windowID {
            pendingParking.insert(previous.id)
        }
        pendingParking.remove(windowID)

        if isWindowPickerPresented {
            isWindowPickerPresented = false
        }

        selectedAppGroupID = group.id
        activeWindowID = targetWindow.id
        lastSelectedWindowByGroup[group.id] = targetWindow.id
        containerController?.updateViewportPresentation()
        activeWindowObserver?.observe(window: targetWindow)

        activateAndOrderHostedWindow(targetWindow, forceResize: forceResize)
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
        let nextSelection = chooseFallbackWindow(afterRemovingFrom: group.id)
        suppressAXObserver(for: 0.3)
        restoreWindows([removedWindow], activateReleased: activateReleased)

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
        suppressAXObserver(for: 0.35)
        restoreWindows(windowsToRestore)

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

    func releaseAllWindows() {
        let windows = allManagedWindows
        guard !windows.isEmpty else { return }
        manuallyReleasedWindowIDs.formUnion(windows.map(\.id))
        manualWindowGroupOverrides.removeAll()
        appGroups.removeAll()
        lastSelectedWindowByGroup.removeAll()
        lastAppliedSizeByWindow.removeAll()
        lastAppliedOriginByWindow.removeAll()
        lastExternalAspectSyncAtByWindow.removeAll()
        selectedAppGroupID = nil
        activeWindowID = nil
        activeWindowObserver?.stop()
        rebuildAppGroupsPreservingOrder()
        containerController?.updateViewportPresentation()
        restoreWindows(windows)
        refreshDiscoveredWindows()
        showStatus("正在将 \(windows.count) 个窗口恢复到原布局")
    }

    private func mutationQueue(for id: CGWindowID) -> DispatchQueue {
        if let queue = mutationQueues[id] { return queue }
        let queue = DispatchQueue(label: "com.sunshow.windowgear.ax.\(id)", qos: .userInteractive)
        mutationQueues[id] = queue
        return queue
    }

    private func saveRecoverySnapshot() {
        guard !isInMemoryPreview, !isTerminating else { return }
        RecoveryStore.saveSnapshot(allManagedWindows + Array(unrestored.values), preserving: pendingRecovery)
    }

    private func restoreWindows(_ windows: [ManagedWindow], activateReleased: Bool = false) {
        for window in windows {
            let frame = ScreenCoordinateConverter.clampToVisibleScreen(window.originalFrame)
            unrestored[window.id] = window
            outstandingRestores += 1
            mutationQueue(for: window.id).async { [weak self, windowDriver] in
                let restored = windowDriver.restore(window, to: frame)
                if restored && activateReleased {
                    AccessibilityBridge.raiseAndActivate(window: window.axElement, windowID: window.id, pid: window.pid)
                }
                // AppKit can be in its modal termination loop while we restore.
                RunLoop.main.perform(inModes: [.common, .modalPanel]) { [weak self] in
                    MainActor.assumeIsolated {
                        self?.restoreFinished(window, restored: restored)
                    }
                }
            }
        }
    }

    private func restoreFinished(_ window: ManagedWindow, restored: Bool) {
        if unrestored[window.id]?.capturedAt == window.capturedAt {
            if restored { unrestored.removeValue(forKey: window.id) }
            mutationQueues.removeValue(forKey: window.id)
        }
        outstandingRestores -= 1
        guard outstandingRestores == 0 else { return }
        if isTerminating {
            finishTermination()
        } else {
            saveRecoverySnapshot()
            if !unrestored.isEmpty { showStatus("有窗口未响应，已保留恢复记录") }
        }
    }

    /// Call onReady exactly once, after restores finish or the remaining
    /// recovery records are saved. Only a deferred termination needs a reply.
    func prepareForTermination(
        timeout: TimeInterval = 0.75,
        onReady: @escaping () -> Void = {},
        reply: @escaping () -> Void
    ) -> Bool {
        guard !isTerminating else { return quitReply != nil }
        isTerminating = true
        permissionTimer?.invalidate()
        healthTimer?.invalidate()
        cancelWindowInteraction()
        activeWindowObserver?.stop()
        if let monitor = globalMouseMonitor { NSEvent.removeMonitor(monitor) }
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }

        restoreWindows(allManagedWindows)
        guard outstandingRestores > 0 else {
            onReady()
            return false
        }
        quitReply = {
            onReady()
            reply()
        }
        let timer = Timer(timeInterval: timeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishTermination() }
        }
        quitTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        return true
    }

    private func finishTermination() {
        guard let reply = quitReply else { return }
        quitReply = nil
        quitTimer?.invalidate()
        quitTimer = nil
        if !isInMemoryPreview { RecoveryStore.saveSnapshot(Array(unrestored.values), preserving: pendingRecovery) }
        reply()
    }

    func closeUnderlyingApplicationWindow(_ windowID: CGWindowID) {
        guard let (group, target) = removeManagedWindow(windowID) else { return }
        manualWindowGroupOverrides.removeValue(forKey: windowID)
        lastAppliedSizeByWindow.removeValue(forKey: windowID)
        lastAppliedOriginByWindow.removeValue(forKey: windowID)
        lastExternalAspectSyncAtByWindow.removeValue(forKey: windowID)
        saveRecoverySnapshot()

        let nextSelection = chooseFallbackWindow(afterRemovingFrom: group.id)
        suppressAXObserver(for: 0.35)
        let safeRect = ScreenCoordinateConverter.clampToVisibleScreen(target.originalFrame)
        mutationQueue(for: target.id).async {
            AccessibilityBridge.restoreFrame(target.axElement, frame: safeRect)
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
        releaseAllWindows()
        Task.detached(priority: .userInitiated) {
            let rescued = RecoveryStore.rescueStrandedWindows(selfPID: pid, rescueAllOffScreen: true)
            await MainActor.run { [weak self] in
                self?.showStatus("紧急恢复完成，共救回 \(rescued) 个屏幕边缘/屏幕外窗口")
                self?.refreshDiscoveredWindows()
            }
        }
    }

    // MARK: - Lockstep Interactive Container Drag & Resize

    private func cancelWindowInteraction() {
        interaction?.cancel()
        if !isTerminating { commitTrackedPanelMove() }
        interaction = nil
        isSwitchingWindow = false
        isInteractiveContainerDraggingOrResizing = false
        lastInteractiveContainerFrame = nil
        hostedTransform = nil
    }

    private func commitTrackedPanelMove() {
        guard let transform = hostedTransform, let panel = transform.panelMove, let frame = transform.lastMove else { return }
        // The pointer may have returned to the original AppKit frame, in which
        // case setFrameOrigin alone is a no-op even though the panel moved.
        _ = panel.positionPanel(frame)
        containerController?.setDirectContainerFrame(frame)
    }

    private func startWindowInteraction() -> WindowInteraction {
        cancelWindowInteraction()
        let next = WindowInteraction(queue: mutationQueue(for: activeWindowID ?? kCGNullWindowID))
        interaction = next
        return next
    }

    func beginInteractiveContainerTransform() {
        guard !isTerminating else { return }
        let interruptedSwitch = lastPresentedWindowID != activeWindowID || !pendingParking.isEmpty
        let gesture = startWindowInteraction()
        isInteractiveContainerDraggingOrResizing = true
        guard shouldUseTransparentViewportCutout, let active = activeWindow else { return }
        let screens = ScreenCoordinateConverter.allScreensInQuartz()
        let initial = containerController?.viewportQuartzRect() ?? .zero
        let center = CGPoint(x: initial.midX, y: initial.midY)
        hostedTransform = HostedTransform(
            window: active, initialDisplay: screens.count > 1 ? screens.first { $0.contains(center) } : nil,
            needsPlacement: interruptedSwitch
        )

        // Don't put a focus request ahead of the first move for an already visible host.
        if windowDriver.frontmostPID != active.pid {
            windowDriver.activate(active)
            containerController?.keepContainerFrontNonActivating()
            gesture.perform { [windowDriver] in
                if gesture.mayRaise { windowDriver.raise(active, focus: false) }
            }
        }
    }

    func updateInteractiveContainerMove(proposedContainerAppKitFrame: CGRect) {
        guard let controller = containerController else { return }
        let clamped = controller.clampContainerAppKitFrameToScreenTop(proposedContainerAppKitFrame)
        updateInteractiveContainerFrame(clamped, resizing: false)
    }

    func updateInteractiveContainerResize(proposedContainerAppKitFrame: CGRect) {
        updateInteractiveContainerFrame(proposedContainerAppKitFrame, resizing: true)
    }

    private func updateInteractiveContainerFrame(_ frame: CGRect, resizing: Bool) {
        guard isInteractiveContainerDraggingOrResizing,
              let gesture = interaction, let controller = containerController else { return }
        if let prev = lastInteractiveContainerFrame,
           abs(prev.origin.x - frame.origin.x) <= 0.25, abs(prev.origin.y - frame.origin.y) <= 0.25,
           abs(prev.width - frame.width) <= 0.5, abs(prev.height - frame.height) <= 0.5 {
            return
        }
        lastInteractiveContainerFrame = frame

        guard let active = hostedTransform?.window else {
            controller.setDirectContainerFrame(frame)
            return
        }

        let viewport = controller.viewportQuartzRect(forContainerAppKitFrame: frame)
        var hosted = active.hostedFrame(in: viewport)
        var panelFrame = frame
        let change: HostedFrameChange
        if resizing {
            hostedTransform?.needsPlacement = true
            let keepOrigin = lastAppliedOriginByWindow[active.id] == hosted.origin
            if !keepOrigin { lastAppliedOriginByWindow[active.id] = nil }
            change = .resize(keepOrigin: keepOrigin)
        } else {
            change = .move
            let origin = ScreenCoordinateConverter.constrainedHostedOrigin(hosted)
            panelFrame = frame.offsetBy(dx: origin.x - hosted.minX, dy: hosted.minY - origin.y)
            hosted.origin = origin
            if hostedTransform?.lastMove == nil {
                hostedTransform?.panelMove = controller.beginPanelMove()
            }
            hostedTransform?.lastMove = panelFrame
            if let display = hostedTransform?.initialDisplay, !display.contains(hosted) {
                hostedTransform?.movedAcrossDisplays = true
            }
        }

        if !resizing, let panel = hostedTransform?.panelMove {
            gesture.scheduleFrame { [weak self, windowDriver, panelFrame, hosted] in
                windowDriver.apply(hosted, to: active, change: .move)
                panel.waitForOrigin(hosted.origin, of: active.id, gesture: gesture)
                guard gesture.isTracking else { return }
                gesture.whileTracking { [weak self] in
                    guard let self, self.hostedTransform?.panelMove != nil else { return }
                    if !panel.positionPanel(panelFrame) {
                        self.hostedTransform?.panelMove = nil
                        self.containerController?.setDirectContainerFrame(panelFrame)
                    }
                }
            }
            return
        }

        // AppKit fallback for resized panels, attached children or unavailable APIs.
        gesture.scheduleFrame { [windowDriver, hosted] in
            windowDriver.apply(hosted, to: active, change: change)
        }
        if resizing {
            controller.wrapContainerAroundViewport(
                quartzRect: viewport, cutoutQuartzRect: active.isAspectRatioLocked ? hosted : nil
            )
        } else {
            controller.setDirectContainerFrame(panelFrame)
        }
    }

    func endInteractiveContainerTransform() {
        guard isInteractiveContainerDraggingOrResizing, let gesture = interaction else { return }
        gesture.endTracking()
        isInteractiveContainerDraggingOrResizing = false
        lastInteractiveContainerFrame = nil
        defer { hostedTransform = nil }
        guard let transform = hostedTransform, let controller = containerController else { return }
        commitTrackedPanelMove()
        let active = transform.window
        let viewport = transform.lastMove.map { controller.viewportQuartzRect(forContainerAppKitFrame: $0) }
            ?? controller.viewportQuartzRect()
        isSwitchingWindow = true
        if transform.needsPlacement || transform.lastMove == nil {
            verifyPlacement(of: active, viewport: viewport, interaction: gesture)
            return
        }

        // The mouse-up target is authoritative. Both AppKit and the other app
        // can deliver a move from a previous display after reporting success.
        let final = active.hostedFrame(in: viewport)
        gesture.inspect { [weak self, windowDriver] in
            let actual = windowDriver.placement(of: active)
            if actual?.matches(final) != true {
                gesture.perform {
                    if gesture.mayRaise { windowDriver.apply(final, to: active, change: .move) }
                }
            }
            gesture.onMain { [weak self] in
                guard let self else { return }
                self.isSwitchingWindow = false
                self.lastAppliedOriginByWindow[active.id] = final.origin
                self.suppressAXObserver(for: 0.08)
                if transform.movedAcrossDisplays, let panel = transform.lastMove {
                    self.checkDisplayTransition(of: active, panel: panel, viewport: viewport, gesture: gesture)
                }
            }
        }
        checkDragOrder(of: active, at: final, gesture: gesture)
    }

    /// A display change may replay old positions on either side of the cutout.
    /// Space out checks from the previous completion, so a busy window cannot
    /// accumulate a backlog. An external click or new gesture ends the checks.
    private func checkDisplayTransition(
        of window: ManagedWindow, panel: CGRect, viewport: CGRect, gesture: WindowInteraction, attempt: Int = 0
    ) {
        guard gesture.mayRaise else { return }
        let delays = [0.08, 0.32, 0.72, 0.65]
        let final = window.hostedFrame(in: viewport)
        suppressAXObserver(for: delays[attempt] + 0.15)
        gesture.inspect(after: delays[attempt]) { [weak self, windowDriver] in
            guard gesture.mayRaise else { return }
            let moved = windowDriver.placement(of: window)?.matches(final) != true
            gesture.onMain { [weak self] in
                guard let self, gesture.mayRaise, let controller = self.containerController else { return }
                let panelMoved = controller.viewportQuartzRect().origin != viewport.origin
                if moved {
                    gesture.perform {
                        if gesture.mayRaise { windowDriver.apply(final, to: window, change: .move) }
                    }
                }
                if panelMoved { controller.setDirectContainerFrame(panel) }
                if attempt < 2 || (attempt + 1 < delays.count && (moved || panelMoved)) {
                    self.checkDisplayTransition(of: window, panel: panel, viewport: viewport,
                                                gesture: gesture, attempt: attempt + 1)
                } else {
                    self.checkDragOrder(of: window, at: final, gesture: gesture)
                }
            }
        }
    }

    private func checkDragOrder(of window: ManagedWindow, at frame: CGRect, gesture: WindowInteraction) {
        // Give the compositor time to commit the last position. No ordering
        // work runs on the mouse-up path or survives a new gesture or click.
        gesture.perform(after: 0.04) { [weak self] in
            gesture.onMain { [weak self] in
                guard let self, gesture.mayRaise else { return }
                if self.windowDriver.isExposed(window, at: frame, ignoring: []) {
                    // The host can be visible while covering the panel's controls.
                    // Reassert the panel's order without activating either app.
                    self.containerController?.keepContainerFrontNonActivating()
                    return
                }
                self.windowDriver.activate(window)
                gesture.perform { [weak self, windowDriver = self.windowDriver] in
                    guard gesture.mayRaise else { return }
                    windowDriver.raise(window, focus: true)
                    gesture.onMain { [weak self] in
                        if gesture.mayRaise { self?.containerController?.keepContainerFrontNonActivating() }
                    }
                }
            }
        }
    }

    func applyProgrammaticContainerFrame(_ targetContainerAppKitFrame: CGRect) {
        guard let controller = containerController else { return }
        controller.setDirectContainerFrame(targetContainerAppKitFrame)
        if let active = activeWindow, shouldUseTransparentViewportCutout {
            activateAndOrderHostedWindow(active, forceResize: true)
        }
    }

    func realignActiveWindowAndFocus() {
        guard let active = activeWindow else { return }
        activateAndOrderHostedWindow(active, forceResize: true)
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
            activateAndOrderHostedWindow(win, forceResize: true)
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
        activateAndOrderHostedWindow(win, forceResize: true)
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
        cancelWindowInteraction()
        if let activeWindowID { pendingParking.insert(activeWindowID) }
        let windows = allManagedWindows.filter { pendingParking.contains($0.id) }
        pendingParking.removeAll()
        let parkingOrigin = ScreenCoordinateConverter.safeParkingOrigin()
        for window in windows {
            mutationQueue(for: window.id).async { [windowDriver] in
                windowDriver.apply(CGRect(origin: parkingOrigin, size: .zero), to: window, change: .move)
            }
        }
    }

    func containerDidDeminiaturize() {
        isContainerMinimized = false
        containerController?.updateViewportPresentation()
        if let active = activeWindow, !isWindowPickerPresented {
            activateAndOrderHostedWindow(active, forceResize: true)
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

    private func activateAndOrderHostedWindow(_ target: ManagedWindow, forceResize: Bool = false) {
        guard shouldUseTransparentViewportCutout, activeWindowID == target.id,
              let controller = containerController else { return }
        let replacingPendingSelection = isSwitchingWindow
        let operation = startWindowInteraction()
        let viewport = controller.viewportQuartzRect()
        isSwitchingWindow = true

        // Also clear the previous tab's explicit matte when switching to a free-size window.
        controller.setViewportCutout(quartzRect: target.isAspectRatioLocked ? target.hostedFrame(in: viewport) : nil)
        if !replacingPendingSelection { controller.keepContainerFrontNonActivating() }
        placeAndRaise(target, viewport: viewport, interaction: operation,
                      knownSize: forceResize ? nil : lastAppliedSizeByWindow[target.id],
                      delay: replacingPendingSelection ? 1.0 / 60 : 0)
    }

    private func placeAndRaise(
        _ target: ManagedWindow, viewport: CGRect, interaction: WindowInteraction,
        knownSize: CGSize?, retry: Bool = false, delay: TimeInterval = 0
    ) {
        let desired = target.hostedFrame(in: viewport)
        // If rapid switching supersedes a pending selection, skip intermediate
        // tabs before sending expensive unminimize, focus and resize requests.
        interaction.perform(after: delay) { [weak self, windowDriver] in
            windowDriver.apply(desired, to: target, change: .present(knownSize: knownSize))
            if interaction.mayRaise { windowDriver.raise(target, focus: true) }
            interaction.onMain { [weak self] in
                guard let self else { return }
                if interaction.mayRaise {
                    self.windowDriver.activate(target)
                    // Activation can also raise other windows belonging to this process.
                    interaction.perform {
                        if interaction.mayRaise { windowDriver.raise(target, focus: false) }
                    }
                }
                self.verifyPlacement(of: target, viewport: viewport, interaction: interaction, attempt: retry ? 2 : 0)
            }
        }
    }

    /// WindowServer can lag behind AX, especially while unminimizing. Allow a short
    /// settle, then retry once without the size cache. No sleeps on the AX queue.
    private func verifyPlacement(
        of target: ManagedWindow, viewport: CGRect, interaction: WindowInteraction, attempt: Int = 0
    ) {
        let desired = target.hostedFrame(in: viewport)
        // A window can report the requested AX frame before the Dock finishes
        // unminimizing it. Keep the old surface until hit testing catches up.
        let delays: [TimeInterval] = [1.0 / 60, 0.045, 0.08, 0.18, 0.32, 0.55]
        // Outgoing tabs intentionally cover the viewport until the replacement
        // is in place. The follow-up check includes them after parking.
        let outgoing = pendingParking
        interaction.inspect(after: delays[attempt]) { [weak self, windowDriver] in
            let placement = windowDriver.placement(of: target)
            interaction.onMain { [weak self] in
                guard let self, self.activeWindowID == target.id, self.shouldUseTransparentViewportCutout else { return }
                if let placement, placement.canDisplay(in: desired),
                   !interaction.mayRaise || ((placement.matches(desired) || attempt >= 2) &&
                        windowDriver.isExposed(target, at: placement.frame, ignoring: outgoing)) {
                    self.finishPresentation(of: target, viewport: viewport, actual: placement.frame, interaction: interaction)
                    if attempt < 2 && interaction.mayRaise {
                        self.checkSettledPlacement(of: target, interaction: interaction)
                    }
                } else if !interaction.mayRaise {
                    self.isSwitchingWindow = false
                } else if attempt == 1 {
                    self.placeAndRaise(target, viewport: viewport, interaction: interaction, knownSize: nil, retry: true)
                } else if attempt + 1 < delays.count &&
                            (attempt < 3 || placement == nil || placement?.canDisplay(in: desired) == true) {
                    self.verifyPlacement(of: target, viewport: viewport, interaction: interaction, attempt: attempt + 1)
                } else {
                    self.handlePresentationFailure(target)
                }
            }
        }
    }

    private func finishPresentation(
        of target: ManagedWindow, viewport: CGRect, actual: CGRect, interaction: WindowInteraction
    ) {
        guard let controller = containerController else { return }
        isSwitchingWindow = false
        lastPresentedWindowID = target.id
        lastAppliedSizeByWindow[target.id] = actual.size
        lastAppliedOriginByWindow[target.id] = actual.origin
        suppressAXObserver(for: 0.15)
        if target.isAspectRatioLocked {
            let resolved = Self.resolveViewportAroundAspectLockedWindow(
                desiredViewport: viewport, desiredHosted: target.hostedFrame(in: viewport), actualHosted: actual
            )
            controller.wrapContainerAroundViewport(quartzRect: resolved, cutoutQuartzRect: actual)
        } else {
            controller.wrapContainerAroundViewport(quartzRect: actual, cutoutQuartzRect: nil)
        }
        if interaction.mayRaise { controller.keepContainerFrontNonActivating() }

        // Only retire outgoing windows after the replacement is actually visible.
        // If interrupted, the next successful presentation inherits the outstanding set.
        pendingParking.formIntersection(managedWindowIDs)
        pendingParking.remove(target.id)
        let outgoing = allManagedWindows.filter { pendingParking.contains($0.id) }
        if !outgoing.isEmpty {
            let parked = CGRect(origin: ScreenCoordinateConverter.safeParkingOrigin(), size: .zero)
            for window in outgoing {
                mutationQueue(for: window.id).async { [weak self, windowDriver] in
                    guard interaction.isCurrent else { return }
                    windowDriver.apply(parked, to: window, change: .move)
                    interaction.onMain { [weak self] in
                        self?.pendingParking.remove(window.id)
                    }
                }
            }
        }
    }

    /// A late unminimize or application activation can change the WindowServer
    /// position or order after a successful read. Allow one repair per interaction.
    private func checkSettledPlacement(of target: ManagedWindow, interaction: WindowInteraction) {
        interaction.inspect(after: 0.28) { [weak self, windowDriver] in
            guard interaction.mayRaise else { return }
            let placement = windowDriver.placement(of: target)
            interaction.onMain { [weak self] in
                guard let self, interaction.mayRaise, self.activeWindowID == target.id,
                      self.shouldUseTransparentViewportCutout, !self.isSwitchingWindow,
                      !self.isInteractiveContainerDraggingOrResizing, NSEvent.pressedMouseButtons == 0,
                      let viewport = self.containerController?.viewportQuartzRect() else { return }
                if let placement, placement.canDisplay(in: target.hostedFrame(in: viewport)),
                   windowDriver.isExposed(target, at: placement.frame, ignoring: []) {
                    // A late host activation can cover the card inside the cutout.
                    if self.pendingAutoCapturePrompt != nil {
                        self.containerController?.keepContainerFrontNonActivating()
                    }
                    return
                }
                self.isSwitchingWindow = true
                self.placeAndRaise(target, viewport: viewport, interaction: interaction, knownSize: nil, retry: true)
            }
        }
    }

    private func handlePresentationFailure(_ target: ManagedWindow) {
        isSwitchingWindow = false
        if let previousID = lastPresentedWindowID, previousID != target.id, findWindow(previousID) != nil {
            selectWindow(previousID, forceResize: true)
        } else {
            // Keep the managed tab and its recovery record available for a retry.
            overlayTab = .windowPicker
            isWindowPickerPresented = true
            containerController?.keepContainerFrontNonActivating()
        }
        showStatus("暂时无法显示「\(target.title)」，请重新选择该标签")
    }

    private func setupActiveWindowObserver() {
        activeWindowObserver = ActiveWindowAXObserver(shouldReadFrame: { [weak self] wid in
            guard let self else { return false }
            return wid == self.activeWindowID && self.shouldUseTransparentViewportCutout &&
                !self.isSwitchingWindow && !self.isInteractiveContainerDraggingOrResizing &&
                CFAbsoluteTimeGetCurrent() > self.suppressAXMoveObserverUntil
        }) { [weak self] event in
            guard let self else { return }
            switch event {
            case .movedOrResized(let wid, let newQuartzFrame):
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
                        self.lastAppliedOriginByWindow[wid] = newQuartzFrame.origin
                        controller.wrapContainerAroundViewport(quartzRect: shiftedVP, cutoutQuartzRect: newQuartzFrame)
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
                            self.activateAndOrderHostedWindow(activeWin, forceResize: true)
                        } else {
                            self.lastAppliedSizeByWindow[wid] = newQuartzFrame.size
                            self.containerController?.wrapContainerAroundViewport(
                                quartzRect: newQuartzFrame,
                                cutoutQuartzRect: newQuartzFrame
                            )
                        }
                    }
                    return
                }

                self.lastAppliedSizeByWindow[wid] = newQuartzFrame.size
                self.lastAppliedOriginByWindow[wid] = newQuartzFrame.origin
                self.containerController?.wrapContainerAroundViewport(quartzRect: newQuartzFrame, cutoutQuartzRect: nil)

            case .titleChanged(let wid, let newTitle):
                self.updateWindowTitle(wid, title: newTitle)

            case .destroyed(let wid):
                self.handleWindowDestroyed(wid)
            }
        }
    }

    private func setupGlobalMouseMonitor() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .leftMouseDown || event.type == .rightMouseDown {
                    self?.interaction?.relinquishFocus()
                    self?.suppressAXMoveObserverUntil = 0
                    return
                }
                guard let self, !self.isSwitchingWindow, !self.isInteractiveContainerDraggingOrResizing,
                      self.shouldUseTransparentViewportCutout, let active = self.activeWindow,
                      self.windowDriver.frontmostPID == active.pid,
                      let viewport = self.containerController?.viewportQuartzRect(),
                      ScreenCoordinateConverter.quartzToAppKit(active.hostedFrame(in: viewport)).contains(NSEvent.mouseLocation)
                else { return }
                self.orderAboveVisibleHost(active)
            }
        }
    }

    private func orderAboveVisibleHost(_ window: ManagedWindow) {
        guard let controller = containerController,
              windowDriver.isExposed(window, at: window.hostedFrame(in: controller.viewportQuartzRect()), ignoring: [])
        else { return }
        controller.orderContainerAbove(windowID: window.id)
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
        saveRecoverySnapshot()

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
        pendingRecovery.removeAll { $0.pid == pid }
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
        saveRecoverySnapshot()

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
        if app.processIdentifier != selfPID, app.processIdentifier != activeWindow?.pid,
           windowDriver.frontmostPID == app.processIdentifier {
            interaction?.relinquishFocus()
        }
        guard !isSwitchingWindow, !isInteractiveContainerDraggingOrResizing,
              !isContainerMinimized, !isWindowPickerPresented, app.processIdentifier != selfPID,
              allManagedWindows.contains(where: { $0.pid == app.processIdentifier }) else { return }

        let source = interaction
        Task.detached(priority: .userInitiated) { [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let focused = AccessibilityBridge.focusedWindow(of: app) else { return }
            await MainActor.run { [weak self] in
                guard let self, self.interaction === source, !self.isSwitchingWindow,
                      !self.isInteractiveContainerDraggingOrResizing, !self.isWindowPickerPresented,
                      !self.isContainerMinimized, self.managedWindowIDs.contains(focused.id),
                      self.windowDriver.frontmostPID == focused.pid else { return }
                if let active = self.activeWindow, active.id == focused.id {
                    self.orderAboveVisibleHost(active)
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
                    if !nowTrusted { self.cancelWindowInteraction() }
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
                guard let self, self.isAccessibilityTrusted,
                      !self.isInteractiveContainerDraggingOrResizing, !self.isSwitchingWindow else { return }
                self.pollManagedWindowsLivenessAndTitles()
                self.pollLiveAutoCaptureWindowsIfEnabled()
            }
        }
    }

    private func pollLiveAutoCaptureWindowsIfEnabled() {
        let hasLiveAppRules = autoCaptureStore.alsoAutoCaptureNewWindowsWhileRunning && autoCaptureStore.hasAnyEnabledAutoCaptureRules
        let hasLiveLogicalGroups = logicalGroupStore.hasAnyAutoCaptureGroups
        guard !isCheckingLiveCapture, !isContainerMinimized,
              (hasLiveAppRules || hasLiveLogicalGroups) else { return }
        isCheckingLiveCapture = true

        let excludedPIDs: Set<pid_t> = [selfPID]
        let excludedWIDs = managedWindowIDs.union(manuallyReleasedWindowIDs)

        Task.detached(priority: .utility) {
            let sections = AccessibilityBridge.discoverWindows(
                excludingPIDs: excludedPIDs,
                excludingWindowIDs: excludedWIDs
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isCheckingLiveCapture = false
                guard !sections.isEmpty, !self.isContainerMinimized, !self.isInteractiveContainerDraggingOrResizing,
                      !self.isSwitchingWindow, self.isAccessibilityTrusted else { return }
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
        guard !snapshot.isEmpty, !isCheckingWindows else { return }
        isCheckingWindows = true
        Task.detached(priority: .utility) { [weak self] in
            let results = snapshot.map { ($0, AccessibilityBridge.windowStatus($0)) }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isCheckingWindows = false
                guard !self.isInteractiveContainerDraggingOrResizing, !self.isSwitchingWindow else { return }
                for (window, status) in results {
                    guard let current = self.findWindow(window.id)?.1, current.capturedAt == window.capturedAt else { continue }
                    switch status {
                    case .closed:
                        self.handleWindowDestroyed(window.id)
                    case .title(let title) where current.title == window.title && title != current.title:
                        self.updateWindowTitle(window.id, title: title)
                    default:
                        break
                    }
                }
            }
        }
    }
}
