import AppKit
import SwiftUI

struct TabBarView: View {
    @ObservedObject var store: WorkspaceStore

    /// Sliding window start index within `selectedAppGroup.windows` when tabs overflow.
    @State private var visibleStartIndex: Int = 0

    private let minTabWidth: CGFloat = 144
    private let maxTabWidth: CGFloat = 205
    private let tabSpacing: CGFloat = 6
    private let reservedOverflowControlsWidth: CGFloat = 144

    private var theme: ThemePalette {
        store.theme
    }

    private var reservedDragAndToolbarWidth: CGFloat {
        guard store.activeWindow != nil && !store.isWindowPickerPresented else {
            return 216
        }
        return store.activeWindowHasAspectMatteBars ? 336 : 278
    }

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = proxy.size.width

            ZStack {
                // Empty space drag handle (moves container + hosted window in 1:1 lockstep)
                WindowDragHandleView(store: store)

                HStack(spacing: 6) {
                    if let group = store.selectedAppGroup, !group.windows.isEmpty {
                        tabStripContent(for: group, totalBarWidth: totalWidth)
                            .padding(.leading, 10)
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "macwindow.on.rectangle")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.tertiaryText)
                            Text("按住此处空白区域可整体拖动容器 · 拖外边框可整体缩放")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.mutedText)
                                .lineLimit(1)
                        }
                        .padding(.leading, 14)
                        .allowsHitTesting(false)
                    }

                    // Guaranteed minimum empty drag zone so even with 20+ tabs you can always drag the container easily
                    Spacer(minLength: 72)
                        .allowsHitTesting(false)

                    if let message = store.statusMessage {
                        Text(message)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.primaryText)
                            .lineLimit(1)
                            .frame(maxWidth: 220)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(theme.accentStrongTintFill))
                            .allowsHitTesting(false)
                    }

                    rightToolbarButtons
                        .padding(.trailing, 12)
                }
            }
            .onChange(of: store.selectedAppGroupID) { _, _ in
                ensureActiveTabVisible(totalBarWidth: totalWidth)
            }
            .onChange(of: store.activeWindowID) { _, _ in
                ensureActiveTabVisible(totalBarWidth: totalWidth)
            }
            .onChange(of: store.selectedAppGroup?.windows.count ?? 0) { _, _ in
                ensureActiveTabVisible(totalBarWidth: totalWidth)
            }
            .onChange(of: totalWidth) { _, newWidth in
                ensureActiveTabVisible(totalBarWidth: newWidth)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.tabBarBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.chromeBorder)
                .frame(height: 1)
        }
        .environment(\.colorScheme, theme.colorScheme)
    }

    // MARK: - Overflow Layout Calculation

    private func computeTabCapacity(totalCount: Int, totalBarWidth: CGFloat) -> Int {
        guard totalCount > 0 else { return 1 }
        let slotWidth = minTabWidth + tabSpacing
        let directAvailable = max(slotWidth, totalBarWidth - reservedDragAndToolbarWidth)

        // Check if all tabs fit comfortably without needing overflow dropdowns
        if CGFloat(totalCount) * slotWidth <= directAvailable {
            return totalCount
        }

        // Reserve room for left/right overflow buttons & dropdowns
        let overflowAvailable = max(slotWidth, directAvailable - reservedOverflowControlsWidth)
        return max(1, Int(floor(overflowAvailable / slotWidth)))
    }

    private func clampedStartIndex(for windows: [ManagedWindow], capacity: Int) -> Int {
        let maxStart = max(0, windows.count - capacity)
        return min(max(0, visibleStartIndex), maxStart)
    }

    private func ensureActiveTabVisible(totalBarWidth: CGFloat) {
        guard let group = store.selectedAppGroup, !group.windows.isEmpty else {
            visibleStartIndex = 0
            return
        }
        let windows = group.windows
        let capacity = computeTabCapacity(totalCount: windows.count, totalBarWidth: totalBarWidth)
        let maxStart = max(0, windows.count - capacity)

        var nextStart = min(max(0, visibleStartIndex), maxStart)
        if let activeID = store.activeWindowID,
           let activeIdx = windows.firstIndex(where: { $0.id == activeID }) {
            if activeIdx < nextStart {
                nextStart = activeIdx
            } else if activeIdx >= nextStart + capacity {
                nextStart = activeIdx - capacity + 1
            }
        }
        nextStart = min(max(0, nextStart), maxStart)
        if nextStart != visibleStartIndex {
            visibleStartIndex = nextStart
        }
    }

    // MARK: - Tab Strip + Left / Right Overflow Controls

    @ViewBuilder
    private func tabStripContent(for group: AppGroup, totalBarWidth: CGFloat) -> some View {
        let windows = group.windows
        let capacity = computeTabCapacity(totalCount: windows.count, totalBarWidth: totalBarWidth)
        let startIdx = clampedStartIndex(for: windows, capacity: capacity)
        let endIdx = min(windows.count, startIdx + capacity)

        let leftHiddenWindows = Array(windows[0..<startIdx])
        let visibleWindows = Array(windows[startIdx..<endIdx])
        let rightHiddenWindows = Array(windows[endIdx..<windows.count])
        let hasAnyOverflow = !leftHiddenWindows.isEmpty || !rightHiddenWindows.isEmpty

        HStack(spacing: tabSpacing) {
            if hasAnyOverflow {
                leftOverflowCluster(
                    leftHiddenWindows: leftHiddenWindows,
                    allWindows: windows,
                    canScrollLeft: startIdx > 0,
                    onStepLeft: {
                        visibleStartIndex = max(0, startIdx - 1)
                    }
                )
            }

            ForEach(visibleWindows) { window in
                windowTabItem(window)
            }

            if hasAnyOverflow {
                rightOverflowCluster(
                    rightHiddenWindows: rightHiddenWindows,
                    allWindows: windows,
                    canScrollRight: endIdx < windows.count,
                    onStepRight: {
                        let maxStart = max(0, windows.count - capacity)
                        visibleStartIndex = min(maxStart, startIdx + 1)
                    }
                )
            }
        }
    }

    @ViewBuilder
    private func leftOverflowCluster(
        leftHiddenWindows: [ManagedWindow],
        allWindows: [ManagedWindow],
        canScrollLeft: Bool,
        onStepLeft: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 4) {
            Button(action: onStepLeft) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(canScrollLeft ? theme.secondaryText : theme.disabledText)
                    .frame(width: 24, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(canScrollLeft ? theme.controlFill : theme.subtleRowFill)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canScrollLeft)
            .help("向左滚动标签")

            if !leftHiddenWindows.isEmpty {
                OverflowDropdownMenuButton(
                    label: "\(leftHiddenWindows.count)",
                    isLeftDirection: true,
                    overflowWindows: leftHiddenWindows,
                    allWindows: allWindows,
                    activeWindowID: store.activeWindowID,
                    theme: theme,
                    onSelectWindow: { wid in
                        store.selectWindow(wid)
                    }
                )
                .frame(height: 28)
                .fixedSize()
                .help("展开左侧收纳的 \(leftHiddenWindows.count) 个窗口标签")
            }
        }
    }

    @ViewBuilder
    private func rightOverflowCluster(
        rightHiddenWindows: [ManagedWindow],
        allWindows: [ManagedWindow],
        canScrollRight: Bool,
        onStepRight: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 4) {
            if !rightHiddenWindows.isEmpty {
                OverflowDropdownMenuButton(
                    label: "+\(rightHiddenWindows.count)",
                    isLeftDirection: false,
                    overflowWindows: rightHiddenWindows,
                    allWindows: allWindows,
                    activeWindowID: store.activeWindowID,
                    theme: theme,
                    onSelectWindow: { wid in
                        store.selectWindow(wid)
                    }
                )
                .frame(height: 28)
                .fixedSize()
                .help("展开右侧收纳的 \(rightHiddenWindows.count) 个窗口标签")
            }

            Button(action: onStepRight) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(canScrollRight ? theme.secondaryText : theme.disabledText)
                    .frame(width: 24, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(canScrollRight ? theme.controlFill : theme.subtleRowFill)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canScrollRight)
            .help("向右滚动标签")
        }
    }

    // MARK: - Right Toolbar

    private var rightToolbarButtons: some View {
        HStack(spacing: 6) {
            if let active = store.activeWindow, !store.isWindowPickerPresented {
                let aspectLocked = active.isAspectRatioLocked
                let aspectFg: Color = aspectLocked ? (theme.isDark ? Color.white : Color.accentColor) : theme.secondaryText
                let aspectBg: Color = aspectLocked ? theme.accentStrongTintFill : theme.controlFill
                let aspectBorder: Color = aspectLocked ? Color.accentColor.opacity(0.75) : Color.clear

                Button {
                    store.toggleActiveWindowAspectRatioLock()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "aspectratio")
                            .font(.system(size: 11, weight: .semibold))
                        Text("等比")
                            .font(.system(size: 11, weight: aspectLocked ? .semibold : .medium))
                    }
                    .foregroundStyle(aspectFg)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(aspectBg))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(aspectBorder, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(
                    active.isAspectRatioLocked
                        ? "已锁定原始宽高比（防止远程串流画面文字变形，点击切换为自由铺满）"
                        : "锁定窗口原始宽高比（防止远程串流/视频画面拉伸变形）"
                )

                if store.activeWindowHasAspectMatteBars {
                    Button {
                        store.snapContainerToActiveWindowAspectRatio()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("贴合")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(theme.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(theme.controlFill))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("调整容器外框贴合当前窗口比例，消除四周留边")
                }

                Button {
                    store.realignActiveWindowAndFocus()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "scope")
                            .font(.system(size: 11, weight: .medium))
                        Text("对齐")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(theme.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(theme.controlFill))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("重新将当前选中窗口贴合到容器视口")
            }

            Button {
                store.toggleWindowPicker()
            } label: {
                Image(systemName: store.isWindowPickerPresented ? "chevron.down" : "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.primaryText)
                    .frame(width: 27, height: 27)
                    .background(RoundedRectangle(cornerRadius: 6).fill(theme.elevatedControlFill))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("添加窗口进容器")
        }
    }

    // MARK: - Single Tab Item (Guaranteed Readable Min/Max Width)

    private func tabContextActions(for window: ManagedWindow) -> [FirstMouseClickSurface.ContextAction] {
        var actions: [FirstMouseClickSurface.ContextAction] = [
            .init("智能建组（拉取同类窗口）…") {
                store.openSmartLogicalGroupBuilder(fromManagedWindow: window)
            }
        ]

        let otherGroups = store.appGroups.filter { $0.id != window.appGroupID }
        var moveChildren: [FirstMouseClickSurface.ContextAction] = otherGroups.map { target in
            FirstMouseClickSurface.ContextAction(target.appName) {
                store.moveWindowToGroup(windowID: window.id, targetGroupID: target.id)
            }
        }
        moveChildren.append(
            .init("+ 新建自由分组并移入…", hasSeparatorBefore: !otherGroups.isEmpty) {
                store.openNewLogicalGroupEditor(
                    asFreeManualGroup: true,
                    seedWindowIDs: [window.id],
                    suggestedName: window.appName
                )
            }
        )
        if store.hasManualGroupOverride(for: window.id) {
            moveChildren.append(
                .init("恢复自动 / 默认应用分组", hasSeparatorBefore: true) {
                    store.clearManualGroupOverride(for: window.id)
                }
            )
        }
        actions.append(.submenu("移动到分组 ▸", children: moveChildren))

        actions.append(
            .init(
                window.isAspectRatioLocked ? "✓ 锁定原始比例（防串流变形）" : "锁定原始比例（防串流变形）",
                hasSeparatorBefore: true
            ) {
                store.toggleAspectRatioLock(for: window.id)
            }
        )
        if window.isAspectRatioLocked {
            actions.append(.init("容器贴合此窗口比例（消除留边）") {
                store.snapContainerToWindowAspectRatio(window.id)
            })
        }
        actions.append(contentsOf: [
            .init("移出容器（恢复原位）", hasSeparatorBefore: true) {
                store.releaseWindow(window.id, activateReleased: true)
            },
            .init("重新对齐到容器") {
                store.selectWindow(window.id, forceResize: true)
            },
            .init("关闭原应用窗口", isDestructive: true) {
                store.closeUnderlyingApplicationWindow(window.id)
            }
        ])
        return actions
    }

    private func windowTabItem(_ window: ManagedWindow) -> some View {
        let isActive = (store.activeWindowID == window.id) && !store.isWindowPickerPresented

        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isActive ? Color.accentColor : theme.tertiaryText.opacity(0.68))
                    .frame(width: 6.5, height: 6.5)

                Text(window.title)
                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? theme.primaryText : theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if window.isAspectRatioLocked {
                    Image(systemName: "aspectratio")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.infoAccent.opacity(isActive ? 0.95 : 0.72))
                }
            }
            .padding(.leading, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                FirstMouseClickSurface(
                    onClick: {
                        store.selectWindow(window.id)
                    },
                    contextActions: tabContextActions(for: window)
                )
            )

            Image(systemName: "arrow.up.right.square")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isActive ? theme.secondaryText : theme.tertiaryText)
                .frame(width: 22, height: 22)
                .overlay(
                    FirstMouseClickSurface(
                        onClick: {
                            store.releaseWindow(window.id, activateReleased: false)
                        }
                    )
                )
                .padding(.trailing, 6)
                .help("移出容器并恢复原位置（不关闭原窗口）")
        }
        .frame(minWidth: minTabWidth, maxWidth: maxTabWidth)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(theme.tabItemFill(isActive: isActive))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(theme.tabItemBorder(isActive: isActive), lineWidth: 1)
        )
        .help(window.title)
    }
}

// MARK: - AppKit Instant First-Click Overflow Dropdown Button

private struct OverflowDropdownMenuButton: NSViewRepresentable {
    let label: String
    let isLeftDirection: Bool
    let overflowWindows: [ManagedWindow]
    let allWindows: [ManagedWindow]
    let activeWindowID: CGWindowID?
    let theme: ThemePalette
    let onSelectWindow: (CGWindowID) -> Void

    func makeNSView(context: Context) -> OverflowPillNSView {
        let view = OverflowPillNSView()
        applyState(to: view)
        return view
    }

    func updateNSView(_ nsView: OverflowPillNSView, context: Context) {
        applyState(to: nsView)
    }

    private func applyState(to view: OverflowPillNSView) {
        view.label = label
        view.isLeftDirection = isLeftDirection
        view.overflowWindows = overflowWindows
        view.allWindows = allWindows
        view.activeWindowID = activeWindowID
        view.theme = theme
        view.onSelectWindow = onSelectWindow
        view.needsDisplay = true
        view.invalidateIntrinsicContentSize()
    }

    final class OverflowPillNSView: NSView {
        var label: String = ""
        var isLeftDirection: Bool = false
        var overflowWindows: [ManagedWindow] = []
        var allWindows: [ManagedWindow] = []
        var activeWindowID: CGWindowID?
        var theme: ThemePalette = .dark
        var onSelectWindow: ((CGWindowID) -> Void)?

        private var isHovered = false
        private var trackingRef: NSTrackingArea?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override var intrinsicContentSize: NSSize {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            ]
            let textW = (label as NSString).size(withAttributes: attrs).width
            return NSSize(width: ceil(textW) + 28, height: 28)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingRef {
                removeTrackingArea(existing)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingRef = area
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            needsDisplay = true
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let bgColor = theme.nsOverflowPillBackground(isHovered: isHovered)
            let borderColor = NSColor.controlAccentColor.withAlphaComponent(isHovered ? 0.85 : 0.55)

            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            bgColor.setFill()
            path.fill()
            borderColor.setStroke()
            path.lineWidth = 1
            path.stroke()

            let displayString = "\(label) ▾"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: theme.nsOverflowPillForeground
            ]
            let strSize = (displayString as NSString).size(withAttributes: attrs)
            let drawPt = NSPoint(
                x: round((bounds.width - strSize.width) / 2),
                y: round((bounds.height - strSize.height) / 2)
            )
            (displayString as NSString).draw(at: drawPt, withAttributes: attrs)
        }

        override func mouseDown(with event: NSEvent) {
            let menu = NSMenu()
            menu.appearance = self.effectiveAppearance

            let headerTitle = isLeftDirection
                ? "左侧收纳的窗口 (\(overflowWindows.count))"
                : "右侧收纳的窗口 (\(overflowWindows.count))"
            let headerItem = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
            headerItem.isEnabled = false
            menu.addItem(headerItem)

            for win in overflowWindows {
                let item = NSMenuItem(
                    title: truncatedTitle(win.title),
                    action: #selector(handleMenuSelection(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.tag = Int(win.id)
                if win.id == activeWindowID {
                    item.state = .on
                }
                menu.addItem(item)
            }

            if allWindows.count > overflowWindows.count {
                menu.addItem(NSMenuItem.separator())
                let allSubmenuItem = NSMenuItem(title: "当前应用全部标签 (\(allWindows.count))", action: nil, keyEquivalent: "")
                let allSubmenu = NSMenu()
                allSubmenu.appearance = self.effectiveAppearance
                for (idx, win) in allWindows.enumerated() {
                    let subItem = NSMenuItem(
                        title: "\(idx + 1). \(truncatedTitle(win.title))",
                        action: #selector(handleMenuSelection(_:)),
                        keyEquivalent: ""
                    )
                    subItem.target = self
                    subItem.tag = Int(win.id)
                    if win.id == activeWindowID {
                        subItem.state = .on
                    }
                    allSubmenu.addItem(subItem)
                }
                allSubmenuItem.submenu = allSubmenu
                menu.addItem(allSubmenuItem)
            }

            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
        }

        private func truncatedTitle(_ raw: String) -> String {
            if raw.count <= 58 { return raw }
            return String(raw.prefix(56)) + "…"
        }

        @objc private func handleMenuSelection(_ sender: NSMenuItem) {
            let wid = CGWindowID(sender.tag)
            onSelectWindow?(wid)
        }
    }
}
