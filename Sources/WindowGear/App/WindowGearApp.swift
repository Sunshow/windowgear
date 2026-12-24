import AppKit
import Combine
import SwiftUI

@main
enum WindowGearMain {
    static func main() {
        if let flagIdx = CommandLine.arguments.firstIndex(of: "--generate-readme-screenshots"),
           flagIdx + 1 < CommandLine.arguments.count {
            let outputDir = CommandLine.arguments[flagIdx + 1]
            MainActor.assumeIsolated {
                ReadmeScreenshotGenerator.generateAll(outputDirectory: outputDir)
            }
            return
        }

        let app = NSApplication.shared
        let delegate = WindowGearAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class WindowGearAppDelegate: NSObject, NSApplicationDelegate {
    private var store: WorkspaceStore!
    private var windowController: ContainerWindowController!
    private var hotKeyManager: GlobalHotKeyManager?
    private var statusItem: NSStatusItem?
    private var appMenuUpdateItem: NSMenuItem?
    private var statusMenuUpdateItem: NSMenuItem?
    private var appearanceMenuItems: [(mode: AppearanceMode, item: NSMenuItem)] = []
    private var updateMenuCancellable: AnyCancellable?
    private var appearanceMenuCancellable: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let appIcon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = appIcon
        }

        store = WorkspaceStore()
        windowController = ContainerWindowController(store: store)

        setupMainMenu()
        setupStatusBarItem()
        setupUpdateMenuBinding()
        setupGlobalHotKeys()

        windowController.showWindow(nil)
        windowController.bringContainerToFront(activateApp: true)
        store.performStartupChecks()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowController.ensureContainerVisible()
        if let active = store.activeWindow, !store.isWindowPickerPresented {
            store.selectWindow(active.id)
        } else {
            windowController.bringContainerToFront(activateApp: true)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        store.updateService?.stop()
        // Keep the default sudden-termination protection until the windows
        // are safe. AppKit can then skip closing the key panel synchronously,
        // which may block for seconds on WindowManagement after a drag.
        let pending = store.prepareForTermination(onReady: {
            ProcessInfo.processInfo.enableSuddenTermination()
        }) {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return pending ? .terminateLater : .terminateNow
    }

    private func setupUpdateMenuBinding() {
        updateMenuCancellable = store.updateService.$status
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                guard let self else { return }
                let label = status.menuItemTitle
                self.appMenuUpdateItem?.title = label
                self.statusMenuUpdateItem?.title = label
            }

        appearanceMenuCancellable = store.$appearanceMode
            .receive(on: RunLoop.main)
            .sink { [weak self] currentMode in
                guard let self else { return }
                for entry in self.appearanceMenuItems {
                    entry.item.state = (entry.mode == currentMode) ? .on : .off
                }
            }
    }

    private func makeAppearanceSubmenuItem() -> NSMenuItem {
        let parentItem = NSMenuItem(title: "外观模式", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "外观模式")
        for (index, mode) in AppearanceMode.allCases.enumerated() {
            let item = NSMenuItem(
                title: mode.menuTitle,
                action: #selector(menuSelectAppearanceMode(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = index
            item.state = (store.appearanceMode == mode) ? .on : .off
            submenu.addItem(item)
            appearanceMenuItems.append((mode, item))
        }
        parentItem.submenu = submenu
        return parentItem
    }

    // MARK: - Global Hotkeys

    private func setupGlobalHotKeys() {
        hotKeyManager = GlobalHotKeyManager { [weak self] action in
            guard let self else { return }
            switch action {
            case .captureFocusedWindow:
                self.store.captureFocusedExternalWindow()
            case .releaseActiveWindow:
                self.store.releaseActiveWindow()
            case .previousTab:
                self.store.selectAdjacentTab(delta: -1)
            case .nextTab:
                self.store.selectAdjacentTab(delta: 1)
            }
        }
    }

    // MARK: - Menu Bar Status Item

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: "WindowGear")
            button.toolTip = "WindowGear 窗口聚合容器"
        }

        let menu = NSMenu()
        menu.addItem(withTitle: "显示 WindowGear 容器", action: #selector(menuShowContainer), keyEquivalent: "")
        menu.addItem(withTitle: "添加窗口...", action: #selector(menuOpenWindowPicker), keyEquivalent: "")
        menu.addItem(withTitle: "逻辑分组管理...", action: #selector(menuOpenLogicalGroups), keyEquivalent: "")
        menu.addItem(withTitle: "自动收入规则设置...", action: #selector(menuOpenAutoCaptureRules), keyEquivalent: "")
        menu.addItem(makeAppearanceSubmenuItem())
        let statusUpdItem = NSMenuItem(title: "检查更新...", action: #selector(menuCheckForUpdates), keyEquivalent: "")
        menu.addItem(statusUpdItem)
        statusMenuUpdateItem = statusUpdItem
        menu.addItem(NSMenuItem.separator())

        let captureItem = NSMenuItem(
            title: "收入当前外部焦点窗口",
            action: #selector(menuCaptureFocused),
            keyEquivalent: "g"
        )
        captureItem.keyEquivalentModifierMask = [.control, .option, .command]
        menu.addItem(captureItem)

        let releaseItem = NSMenuItem(
            title: "移出当前容器激活窗口",
            action: #selector(menuReleaseActive),
            keyEquivalent: "r"
        )
        releaseItem.keyEquivalentModifierMask = [.control, .option, .command]
        menu.addItem(releaseItem)

        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "释放容器内全部窗口", action: #selector(menuReleaseAll), keyEquivalent: "")
        menu.addItem(withTitle: "紧急恢复所有屏幕外窗口", action: #selector(menuEmergencyRescue), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "释放全部并退出 WindowGear", action: #selector(menuQuit), keyEquivalent: "q")

        for menuItem in menu.items {
            menuItem.target = self
        }
        item.menu = menu
        statusItem = item
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        let aboutItem = NSMenuItem(title: "关于 WindowGear", action: #selector(menuOpenAboutPanel), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)

        let checkUpdItem = NSMenuItem(title: "检查更新...", action: #selector(menuCheckForUpdates), keyEquivalent: "")
        checkUpdItem.target = self
        appMenu.addItem(checkUpdItem)
        appMenuUpdateItem = checkUpdItem

        appMenu.addItem(makeAppearanceSubmenuItem())

        appMenu.addItem(NSMenuItem.separator())
        let releaseAndQuit = NSMenuItem(title: "释放全部窗口并退出", action: #selector(menuQuit), keyEquivalent: "q")
        releaseAndQuit.target = self
        appMenu.addItem(releaseAndQuit)
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        let winMenuItem = NSMenuItem()
        mainMenu.addItem(winMenuItem)
        let winMenu = NSMenu(title: "容器")
        let addWin = NSMenuItem(title: "添加窗口...", action: #selector(menuOpenWindowPicker), keyEquivalent: "n")
        addWin.target = self
        winMenu.addItem(addWin)

        let logicalGroupsItem = NSMenuItem(title: "逻辑分组管理...", action: #selector(menuOpenLogicalGroups), keyEquivalent: "g")
        logicalGroupsItem.keyEquivalentModifierMask = [.command, .shift]
        logicalGroupsItem.target = self
        winMenu.addItem(logicalGroupsItem)

        let autoRules = NSMenuItem(title: "自动收入规则设置...", action: #selector(menuOpenAutoCaptureRules), keyEquivalent: ",")
        autoRules.target = self
        winMenu.addItem(autoRules)

        let prevTab = NSMenuItem(title: "上一个窗口标签", action: #selector(menuPrevTab), keyEquivalent: "[")
        prevTab.keyEquivalentModifierMask = [.control, .option, .command]
        prevTab.target = self
        winMenu.addItem(prevTab)

        let nextTab = NSMenuItem(title: "下一个窗口标签", action: #selector(menuNextTab), keyEquivalent: "]")
        nextTab.keyEquivalentModifierMask = [.control, .option, .command]
        nextTab.target = self
        winMenu.addItem(nextTab)

        winMenu.addItem(NSMenuItem.separator())
        let toggleAspect = NSMenuItem(title: "锁定/解锁当前窗口原始比例", action: #selector(menuToggleAspectLock), keyEquivalent: "")
        toggleAspect.target = self
        winMenu.addItem(toggleAspect)

        let snapAspect = NSMenuItem(title: "容器贴合当前窗口原始比例", action: #selector(menuSnapContainerAspect), keyEquivalent: "")
        snapAspect.target = self
        winMenu.addItem(snapAspect)

        winMenu.addItem(NSMenuItem.separator())
        let releaseAll = NSMenuItem(title: "释放全部窗口", action: #selector(menuReleaseAll), keyEquivalent: "")
        releaseAll.target = self
        winMenu.addItem(releaseAll)

        let rescueAll = NSMenuItem(title: "紧急恢复屏幕外窗口", action: #selector(menuEmergencyRescue), keyEquivalent: "")
        rescueAll.target = self
        winMenu.addItem(rescueAll)

        winMenuItem.submenu = winMenu

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Menu Actions

    @objc private func menuShowContainer() {
        windowController.ensureContainerVisible()
        if let active = store.activeWindow, !store.isWindowPickerPresented {
            store.selectWindow(active.id)
        } else {
            windowController.bringContainerToFront(activateApp: true)
        }
    }

    @objc private func menuOpenWindowPicker() {
        windowController.ensureContainerVisible()
        store.openWindowPicker()
    }

    @objc private func menuOpenLogicalGroups() {
        windowController.ensureContainerVisible()
        store.openLogicalGroupsManager()
    }

    @objc private func menuOpenAutoCaptureRules() {
        windowController.ensureContainerVisible()
        store.openAutoCaptureRulesManager()
    }

    @objc private func menuOpenAboutPanel() {
        windowController.ensureContainerVisible()
        store.openAboutAndUpdatePanel(triggerCheck: false)
    }

    @objc private func menuSelectAppearanceMode(_ sender: NSMenuItem) {
        let allModes = AppearanceMode.allCases
        guard allModes.indices.contains(sender.tag) else { return }
        store.appearanceMode = allModes[sender.tag]
    }

    @objc private func menuCheckForUpdates() {
        windowController.ensureContainerVisible()
        store.openAboutAndUpdatePanel(triggerCheck: !store.updateService.status.hasAvailableUpdate)
    }

    @objc private func menuCaptureFocused() {
        store.captureFocusedExternalWindow()
    }

    @objc private func menuReleaseActive() {
        store.releaseActiveWindow()
    }

    @objc private func menuPrevTab() {
        store.selectAdjacentTab(delta: -1)
    }

    @objc private func menuNextTab() {
        store.selectAdjacentTab(delta: 1)
    }

    @objc private func menuToggleAspectLock() {
        store.toggleActiveWindowAspectRatioLock()
    }

    @objc private func menuSnapContainerAspect() {
        store.snapContainerToActiveWindowAspectRatio()
    }

    @objc private func menuReleaseAll() {
        store.releaseAllWindows()
    }

    @objc private func menuEmergencyRescue() {
        store.emergencyRescueAllOffScreenWindows()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}
