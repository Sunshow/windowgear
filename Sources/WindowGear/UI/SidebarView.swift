import AppKit
import SwiftUI

struct SidebarView: View {
    @ObservedObject var store: WorkspaceStore
    @State private var isHoveringTrafficLights = false

    private var theme: ThemePalette {
        store.theme
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeaderArea

            Divider()
                .overlay(theme.divider)

            if store.appGroups.isEmpty {
                emptyGroupsPlaceholder
                    .background(WindowDragHandleView(store: store))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(store.appGroups) { group in
                            appGroupRow(group)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                }
            }

            Spacer(minLength: 0)
                .frame(maxWidth: .infinity)
                .background(WindowDragHandleView(store: store))

            Divider()
                .overlay(theme.divider)

            bottomActionsArea
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.sidebarBackground)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(theme.chromeBorder)
                .frame(width: 1)
        }
        .environment(\.colorScheme, theme.colorScheme)
    }

    // MARK: - Header & Custom macOS Traffic Lights

    private var topHeaderArea: some View {
        VStack(spacing: 0) {
            ZStack {
                WindowDragHandleView(store: store)

                HStack(spacing: 6) {
                    trafficLightButtons
                        .padding(.leading, 11)

                    if !store.isSidebarCollapsed {
                        Text("WindowGear")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.primaryText.opacity(0.90))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .allowsHitTesting(false)

                        Spacer(minLength: 2)

                        Button {
                            store.isSidebarCollapsed.toggle()
                        } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.secondaryText)
                                .frame(width: 26, height: 26)
                                .background(theme.controlFill, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help("收起侧边栏")
                        .padding(.trailing, 8)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(height: 46)

            if store.isSidebarCollapsed {
                Button {
                    store.isSidebarCollapsed.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.secondaryText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(theme.controlFill, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("展开侧边栏")
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
    }

    private var trafficLightButtons: some View {
        HStack(spacing: 8) {
            trafficCircle(
                color: Color(red: 1.0, green: 0.37, blue: 0.34),
                symbol: "xmark",
                helpText: "关闭容器（恢复全部窗口）"
            ) {
                store.triggerCloseButton()
            }

            trafficCircle(
                color: Color(red: 0.99, green: 0.74, blue: 0.18),
                symbol: "minus",
                helpText: "隐藏/最小化容器（点程序坞图标恢复）"
            ) {
                store.triggerMinimizeButton()
            }

            trafficCircle(
                color: Color(red: 0.16, green: 0.78, blue: 0.25),
                symbol: "arrow.up.left.and.arrow.down.right",
                helpText: "最大化 / 还原容器"
            ) {
                store.triggerZoomButton()
            }
        }
        .onHover { hovering in
            isHoveringTrafficLights = hovering
        }
    }

    private func trafficCircle(
        color: Color,
        symbol: String,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(color)
                    .frame(width: 12.5, height: 12.5)
                if isHoveringTrafficLights {
                    Image(systemName: symbol)
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.72))
                }
            }
            .frame(width: 15, height: 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    // MARK: - App Groups

    private var emptyGroupsPlaceholder: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "square.stack.3d.up.slash")
                .font(.system(size: 20))
                .foregroundStyle(theme.tertiaryText)
            if !store.isSidebarCollapsed {
                Text("暂无纳管应用")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedText)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private func groupIconView(for group: AppGroup, size: CGFloat) -> some View {
        if let symbol = group.customIconSymbol {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.26)
                    .fill(theme.accentTintFill)
                    .frame(width: size, height: size)
                Image(systemName: symbol)
                    .font(.system(size: size * 0.50, weight: .semibold))
                    .foregroundStyle(theme.isDark ? Color.white.opacity(0.92) : Color.accentColor)
            }
        } else {
            Image(nsImage: group.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        }
    }

    private func sidebarContextActions(for group: AppGroup, isAppAutoEnabled: Bool) -> [FirstMouseClickSurface.ContextAction] {
        let otherGroups = store.appGroups.filter { $0.id != group.id }

        if group.isLogicalGroup {
            let def = store.logicalGroupStore.group(forID: group.id)
            var actions: [FirstMouseClickSurface.ContextAction] = [
                .init("编辑分组规则…") {
                    store.openEditLogicalGroupEditor(groupID: group.id)
                }
            ]
            if let def, !def.isManualOnlyGroup {
                actions.append(
                    .init("立即拉取匹配窗口") {
                        store.pullMatchingWindowsIntoLogicalGroup(group.id)
                    }
                )
                actions.append(
                    .init(def.autoCaptureMatchedWindows ? "✓ 自动收入匹配窗口（点击关闭）" : "开启自动收入匹配窗口") {
                        store.toggleLogicalGroupAutoCapture(group.id)
                    }
                )
            }
            if !group.windows.isEmpty && !otherGroups.isEmpty {
                let moveChildren = otherGroups.map { target in
                    FirstMouseClickSurface.ContextAction(target.appName) {
                        store.moveAllWindowsOfGroup(group.id, toGroupID: target.id)
                    }
                }
                actions.append(.submenu("将组内窗口移入 ▸", hasSeparatorBefore: true, children: moveChildren))
            }
            actions.append(
                .init("解散逻辑分组（窗口保留回退默认组）", hasSeparatorBefore: true) {
                    store.deleteLogicalGroup(group.id)
                }
            )
            if !group.windows.isEmpty {
                actions.append(
                    .init("释放该分组全部窗口", isDestructive: true) {
                        store.releaseAllWindowsOfGroup(group.id)
                    }
                )
            }
            return actions
        } else {
            var actions: [FirstMouseClickSurface.ContextAction] = [
                .init("智能建组并拉取同类窗口…") {
                    store.openSmartLogicalGroupBuilder(fromAppGroup: group)
                }
            ]
            var moveChildren: [FirstMouseClickSurface.ContextAction] = otherGroups.map { target in
                FirstMouseClickSurface.ContextAction(target.appName) {
                    store.moveAllWindowsOfGroup(group.id, toGroupID: target.id)
                }
            }
            moveChildren.append(
                .init("+ 新建自由分组并移入…", hasSeparatorBefore: !otherGroups.isEmpty) {
                    store.openNewLogicalGroupEditor(
                        asFreeManualGroup: true,
                        seedWindowIDs: group.windows.map(\.id),
                        suggestedName: group.appName
                    )
                }
            )
            actions.append(.submenu("合并 / 移入分组 ▸", children: moveChildren))
            actions.append(
                .init(
                    isAppAutoEnabled ? "✓ 启动自动收入此应用（点击关闭）" : "开启启动自动收入此应用",
                    hasSeparatorBefore: true
                ) {
                    store.toggleAutoCapture(for: group)
                }
            )
            actions.append(
                .init("收入该应用其余窗口") {
                    store.captureRemainingWindowsOfGroup(group.id)
                }
            )
            actions.append(
                .init("释放该应用全部窗口", isDestructive: true) {
                    store.releaseAllWindowsOfGroup(group.id)
                }
            )
            return actions
        }
    }

    private func appGroupRow(_ group: AppGroup) -> some View {
        let isSelected = (store.selectedAppGroupID == group.id) && !store.isWindowPickerPresented
        let logicalDef = group.isLogicalGroup ? store.logicalGroupStore.group(forID: group.id) : nil
        let isAutoEnabled: Bool = {
            if let logicalDef {
                return !logicalDef.isManualOnlyGroup && logicalDef.autoCaptureMatchedWindows
            }
            return store.autoCaptureStore.isAutoCaptureEnabled(
                bundleIdentifier: group.bundleIdentifier,
                appName: group.appName
            )
        }()

        return Group {
            if store.isSidebarCollapsed {
                ZStack(alignment: .topTrailing) {
                    groupIconView(for: group, size: 30)
                        .padding(8)

                    Text("\(group.windows.count)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(theme.onAccentText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(isSelected ? Color.accentColor : theme.collapsedBadgeFill, in: Capsule())
                        .offset(x: 2, y: 2)
                }
                .overlay(alignment: .bottomTrailing) {
                    if isAutoEnabled {
                        Image(systemName: "bolt.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.successAccent)
                            .offset(x: -3, y: -3)
                    } else if group.isLogicalGroup {
                        Image(systemName: "folder.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.infoAccent)
                            .offset(x: -3, y: -3)
                    }
                }
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 9)
                        .fill(theme.sidebarRowFill(isSelected: isSelected))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(theme.sidebarRowBorder(isSelected: isSelected), lineWidth: 1.2)
                )
            } else {
                HStack(spacing: 8) {
                    groupIconView(for: group, size: 24)

                    Text(group.appName)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? theme.primaryText : theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if group.isLogicalGroup {
                        Image(systemName: logicalDef?.isManualOnlyGroup == true ? "folder.fill" : "sparkles")
                            .font(.system(size: 9.5))
                            .foregroundStyle(theme.purpleAccent)
                            .help(logicalDef?.ruleSummaryDescription ?? "自定义逻辑分组")
                    } else if group.isRemoteStreamApp {
                        Text("远程")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.infoAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(theme.infoBadgeFill))
                            .help("远程串流应用（默认等比防变形）")
                    }

                    if isAutoEnabled {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(theme.successAccent)
                            .help("已开启自动收入")
                    }

                    Spacer(minLength: 4)

                    Text("\(group.windows.count)")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(isSelected ? theme.onAccentText : theme.secondaryText)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.accentColor : theme.neutralBadgeFill)
                        )
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(theme.sidebarRowFill(isSelected: isSelected))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(theme.sidebarRowBorder(isSelected: isSelected), lineWidth: 1)
                )
            }
        }
        .overlay(
            FirstMouseClickSurface(
                onClick: {
                    store.selectAppGroup(group.id)
                },
                contextActions: sidebarContextActions(for: group, isAppAutoEnabled: isAutoEnabled)
            )
        )
        .help(
            group.isLogicalGroup
                ? "\(group.appName)（\(logicalDef?.ruleSummaryDescription ?? "逻辑分组") · \(group.windows.count) 个窗口）"
                : (group.isRemoteStreamApp
                    ? "\(group.appName) · 远程串流（\(group.windows.count) 个窗口）"
                    : "\(group.appName)（\(group.windows.count) 个窗口）")
        )
    }

    // MARK: - Bottom Actions

    private var bottomActionsArea: some View {
        let isPickerActive = store.isWindowPickerPresented && store.overlayTab == .windowPicker
        let isLogicalActive = store.isWindowPickerPresented && store.overlayTab == .logicalGroups
        let isRulesActive = store.isWindowPickerPresented && store.overlayTab == .autoCaptureRules

        return VStack(spacing: 7) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: isPickerActive ? "xmark.circle.fill" : "plus.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                    if !store.isSidebarCollapsed {
                        Text(isPickerActive ? "返回当前窗口" : "添加窗口")
                            .font(.system(size: 12, weight: .semibold))
                    }
                }
                .foregroundStyle(isPickerActive ? theme.primaryText : theme.onAccentText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7.5)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isPickerActive ? theme.elevatedControlFill : Color.accentColor)
                )
                .overlay(
                    FirstMouseClickSurface {
                        if isPickerActive {
                            store.closeWindowPicker()
                        } else {
                            store.openWindowPicker()
                        }
                    }
                )
                .help("挑选要放入容器的窗口（快捷键 ⌃⌥⌘G 直接收入当前焦点窗口）")

                if !store.isSidebarCollapsed {
                    Image(systemName: "folder.badge.gearshape")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isLogicalActive ? Color.accentColor : theme.secondaryText)
                        .frame(width: 32, height: 31)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isLogicalActive ? theme.accentTintFill : theme.controlFill)
                        )
                        .overlay(
                            FirstMouseClickSurface {
                                if isLogicalActive {
                                    store.closeWindowPicker()
                                } else {
                                    store.openLogicalGroupsManager()
                                }
                            }
                        )
                        .help("新建或管理逻辑分组（规则/正则自动归组、自由分组）")

                    Image(systemName: "bolt.badge.automatic")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isRulesActive ? Color.accentColor : theme.secondaryText)
                        .frame(width: 32, height: 31)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isRulesActive ? theme.accentTintFill : theme.controlFill)
                        )
                        .overlay(
                            FirstMouseClickSurface {
                                if isRulesActive {
                                    store.closeWindowPicker()
                                } else {
                                    store.openAutoCaptureRulesManager()
                                }
                            }
                        )
                        .help("管理启动自动收入规则与不再提醒设置")
                }
            }

            if !store.allManagedWindows.isEmpty {
                Button {
                    store.releaseAllWindows(synchronously: false)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11))
                        if !store.isSidebarCollapsed {
                            Text("释放全部 (\(store.allManagedWindows.count))")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                    }
                    .foregroundStyle(theme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(theme.controlFill)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("将所有纳管窗口恢复到原有位置")
            }

            if store.updateService.status.hasAvailableUpdate {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.infoAccent)
                    if !store.isSidebarCollapsed {
                        Text("发现 v\(store.updateService.status.latestVersion) · 点击更新")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.infoAccent)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(theme.infoBadgeFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(theme.infoBorder, lineWidth: 1)
                        )
                )
                .overlay(
                    FirstMouseClickSurface {
                        store.openAboutAndUpdatePanel(triggerCheck: false)
                    }
                )
                .help("发现新版本 v\(store.updateService.status.latestVersion)，点击查看更新日志并一键升级")
            }

            if !store.isSidebarCollapsed {
                HStack(spacing: 5) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(store.isAccessibilityTrusted ? theme.successAccent : theme.warningAccent)
                            .frame(width: 6.5, height: 6.5)
                        Text(store.isAccessibilityTrusted ? "辅助功能已就绪" : "点击授权辅助功能")
                            .font(.system(size: 10))
                            .foregroundStyle(theme.mutedText)
                            .lineLimit(1)
                    }
                    .onTapGesture {
                        if !store.isAccessibilityTrusted {
                            store.requestAccessibilityPermission()
                        }
                    }

                    Spacer(minLength: 4)

                    Text("v\(store.updateService.status.currentVersion)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(theme.mutedText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4).fill(theme.controlFill))
                        .overlay(
                            FirstMouseClickSurface {
                                store.openAboutAndUpdatePanel(triggerCheck: false)
                            }
                        )
                        .help("关于 WindowGear 与检查更新")
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
    }
}
