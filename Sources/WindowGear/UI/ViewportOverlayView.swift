import AppKit
import SwiftUI

/// Rendered ONLY when Accessibility is untrusted, no windows are managed yet, or the Picker / Rules panel is open.
struct ViewportOverlayView: View {
    @ObservedObject var store: WorkspaceStore
    @State private var searchQuery: String = ""

    private var filteredSections: [DiscoveredAppSection] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return store.discoveredSections }
        return store.discoveredSections.compactMap { section in
            if section.appName.localizedCaseInsensitiveContains(trimmed) {
                return section
            }
            let matchingWindows = section.windows.filter {
                $0.title.localizedCaseInsensitiveContains(trimmed)
            }
            guard !matchingWindows.isEmpty else { return nil }
            return DiscoveredAppSection(
                id: section.id,
                pid: section.pid,
                appName: section.appName,
                icon: section.icon,
                isRemoteStreamApp: section.isRemoteStreamApp,
                windows: matchingWindows
            )
        }
    }

    var body: some View {
        ZStack {
            Color(nsColor: NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.12, alpha: 0.98))

            if !store.isAccessibilityTrusted && store.overlayTab != .aboutAndUpdate {
                permissionOnboardingCard
            } else {
                mainOverlayPanel
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Accessibility Permission Guide

    private var permissionOnboardingCard: some View {
        VStack(spacing: 18) {
            Image(systemName: "hand.raised.shield.fill")
                .font(.system(size: 42))
                .foregroundStyle(Color.orange)

            Text("需要授予「辅助功能」权限")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)

            Text("WindowGear 通过 macOS 官方 Accessibility API 读取窗口列表、同步容器内窗口位置并在退出时恢复窗口原位。\n无需关闭 SIP，也不会截取你的屏幕内容。")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .frame(maxWidth: 480)

            Button {
                store.requestAccessibilityPermission()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape.fill")
                    Text("打开系统「辅助功能」设置")
                        .fontWeight(.semibold)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            Text("在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 WindowGear 后，此界面会自动解锁。")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.48))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
        .padding(32)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.white.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                )
        )
    }

    // MARK: - Tabbed Overlay Panel (Window Picker | Auto-Capture Rules)

    private var mainOverlayPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Top bar with mode switcher
            HStack(alignment: .center, spacing: 12) {
                HStack(spacing: 4) {
                    tabSwitchPill(.windowPicker, icon: "macwindow.badge.plus", badge: nil)
                    tabSwitchPill(
                        .logicalGroups,
                        icon: "folder.badge.gearshape",
                        badge: store.logicalGroupStore.groups.isEmpty ? nil : "\(store.logicalGroupStore.groups.count)"
                    )
                    tabSwitchPill(
                        .autoCaptureRules,
                        icon: "bolt.badge.automatic",
                        badge: store.autoCaptureStore.rules.isEmpty ? nil : "\(store.autoCaptureStore.rules.count)"
                    )
                    tabSwitchPill(
                        .aboutAndUpdate,
                        icon: store.updateService.status.hasAvailableUpdate ? "arrow.down.circle.fill" : "info.circle",
                        badge: store.updateService.status.hasAvailableUpdate ? "NEW" : nil
                    )
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.06)))

                Spacer()

                if store.overlayTab == .windowPicker {
                    Button {
                        store.refreshDiscoveredWindows()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise")
                            Text("刷新列表")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.09)))
                    }
                    .buttonStyle(.plain)
                }

                if store.activeWindow != nil {
                    Button {
                        store.closeWindowPicker()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "xmark")
                            Text("返回窗口")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.15)))
                    }
                    .buttonStyle(.plain)
                }
            }

            switch store.overlayTab {
            case .windowPicker:
                windowPickerBody
            case .logicalGroups:
                LogicalGroupsManagerView(store: store)
            case .autoCaptureRules:
                autoCaptureRulesBody
            case .aboutAndUpdate:
                AboutAndUpdateView(store: store)
            }
        }
        .padding(24)
    }

    private func tabSwitchPill(_ tab: ViewportOverlayTab, icon: String, badge: String?) -> some View {
        let isSelected = store.overlayTab == tab
        return Button {
            if tab != .logicalGroups {
                store.activeLogicalGroupEditor = nil
            }
            store.overlayTab = tab
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(tab.rawValue)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                if let badge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .bold))
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(isSelected ? Color.white.opacity(0.25) : Color.white.opacity(0.12)))
                }
            }
            .foregroundStyle(isSelected ? .white : .white.opacity(0.65))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 1: Window Picker

    private var windowPickerBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("点击任意窗口即可放入当前容器；也可以在任意软件中按 ⌃⌥⌘G 直接把当前焦点窗口收入容器，⌃⌥⌘R 移出容器。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.58))

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.white.opacity(0.45))
                TextField("搜索应用名或窗口标题（如 IDEA、Chrome、DataGrip、Terminal）...", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                    )
            )

            if filteredSections.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: store.isScanningWindows ? "hourglass" : "macwindow")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.35))
                    Text(store.isScanningWindows ? "正在扫描当前打开的应用窗口..." : "没有发现尚未纳管的标准窗口")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(filteredSections) { section in
                            discoveredSectionCard(section)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func discoveredSectionCard(_ section: DiscoveredAppSection) -> some View {
        let sampleBundleID = section.windows.first?.bundleIdentifier
        let isAutoEnabled = store.autoCaptureStore.isAutoCaptureEnabled(
            bundleIdentifier: sampleBundleID,
            appName: section.appName
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(nsImage: section.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)

                Text(section.appName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)

                if section.isRemoteStreamApp {
                    Text("远程串流")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.cyan)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.cyan.opacity(0.16)))
                }

                Text("\(section.windows.count) 个窗口")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))

                if isAutoEnabled {
                    HStack(spacing: 3) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9))
                        Text("启动自动收入")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(Color.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.green.opacity(0.15)))
                }

                Spacer()

                Button {
                    store.openSmartLogicalGroupBuilder(fromDiscoveredSection: section)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5))
                        Text("智能建组…")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.86))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.white.opacity(0.08))
                    )
                }
                .buttonStyle(.plain)
                .help("基于此应用智能推导分组规则并自动拉取所有同类窗口（支持合并不同远端的同名应用）")

                if section.windows.count > 1 {
                    Button {
                        store.captureAllWindows(in: section)
                    } label: {
                        Text("全部收入 (\(section.windows.count))")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.accentColor.opacity(0.16))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 5) {
                ForEach(section.windows) { win in
                    HStack(spacing: 8) {
                        Button {
                            store.captureWindow(win, activateImmediately: true)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "macwindow")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.55))

                                Text(win.title)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.white.opacity(0.90))
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                if win.isMinimized {
                                    Text("已最小化")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.orange)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(Color.orange.opacity(0.15)))
                                }

                                if win.isRemoteStreamWindow {
                                    Text("等比防变形")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Color.cyan)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(Color.cyan.opacity(0.15)))
                                }

                                Spacer()

                                Text("\(Int(win.frame.width))×\(Int(win.frame.height))")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.38))

                                HStack(spacing: 3) {
                                    Image(systemName: "plus.square.on.square")
                                        .font(.system(size: 11))
                                    Text("收入容器")
                                        .font(.system(size: 11.5, weight: .medium))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.85)))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            store.openSmartLogicalGroupBuilder(fromDiscoveredWindow: win)
                        } label: {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.78))
                                .frame(width: 28, height: 24)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .help("以此窗口为样本智能建组 / 归入指定分组")
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color.white.opacity(0.04))
                    )
                }
            }
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    // MARK: - Tab 2: Auto-Capture Rules Management

    private var autoCaptureRulesBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Live auto-capture global option
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("运行期间新打开的窗口也自动收入")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("开启后，除了启动 WindowGear 时自动聚合，运行期间「已开启自动收入」的应用新打开的标准窗口也会自动归入容器（手动移出的窗口不会被重复吸回）。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.58))
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { store.autoCaptureStore.alsoAutoCaptureNewWindowsWhileRunning },
                    set: { store.autoCaptureStore.alsoAutoCaptureNewWindowsWhileRunning = $0 }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 11)
                    .fill(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11)
                            .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
                    )
            )

            Text("按应用自动收入与「不再提醒」记录")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.top, 2)

            if store.autoCaptureStore.rules.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "bolt.badge.automatic")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.32))
                    Text("暂无应用规则记录")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                    Text("当你手动收入某个应用的窗口时，右上角会弹出是否开启「启动自动收入」以及「不再提醒（仅针对该应用）」的选项，记录会展示在这里方便随时修改。")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.45))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 8) {
                        ForEach(store.autoCaptureStore.rules) { rule in
                            ruleRow(rule)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func ruleRow(_ rule: AppAutoCaptureRule) -> some View {
        HStack(spacing: 12) {
            Image(nsImage: iconForRule(rule))
                .resizable()
                .interpolation(.high)
                .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(rule.appName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    if RemoteStreamDetector.isOpenUUDockProxy(bundleIdentifier: rule.bundleIdentifier) {
                        Text("远程")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.cyan)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.cyan.opacity(0.16)))
                    }
                }
                Text(rule.bundleIdentifier ?? rule.id)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.42))
            }

            Spacer()

            // Toggle Auto-Capture on Launch
            Button {
                store.autoCaptureStore.setAutoCapture(
                    enabled: !rule.autoCaptureOnLaunch,
                    bundleIdentifier: rule.bundleIdentifier,
                    appName: rule.appName
                )
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: rule.autoCaptureOnLaunch ? "bolt.fill" : "bolt.slash")
                        .font(.system(size: 11))
                    Text(rule.autoCaptureOnLaunch ? "启动自动收入：已开启" : "启动自动收入：已关闭")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(rule.autoCaptureOnLaunch ? Color.green : .white.opacity(0.65))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(rule.autoCaptureOnLaunch ? Color.green.opacity(0.16) : Color.white.opacity(0.07))
                )
            }
            .buttonStyle(.plain)

            // Toggle "Don't ask again" when auto-capture is off
            if !rule.autoCaptureOnLaunch {
                Button {
                    store.autoCaptureStore.setDontAskAgain(
                        !rule.dontAskAgain,
                        bundleIdentifier: rule.bundleIdentifier,
                        appName: rule.appName
                    )
                } label: {
                    Text(rule.dontAskAgain ? "已设不再提醒（点击恢复）" : "每次收入时提醒")
                        .font(.system(size: 11.5))
                        .foregroundStyle(rule.dontAskAgain ? Color.orange : .white.opacity(0.70))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(rule.dontAskAgain ? Color.orange.opacity(0.14) : Color.white.opacity(0.07))
                        )
                }
                .buttonStyle(.plain)
            }

            // Delete rule
            Button {
                store.autoCaptureStore.removeRule(id: rule.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.50))
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("删除此应用的规则记录（恢复默认询问状态）")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private func iconForRule(_ rule: AppAutoCaptureRule) -> NSImage {
        if let bundleID = rule.bundleIdentifier,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: appURL.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }
}
