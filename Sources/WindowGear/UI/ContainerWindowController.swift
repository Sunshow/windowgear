import AppKit
import SwiftUI

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }
}

private final class FrameRailView: NSView {
    weak var store: WorkspaceStore?
    var isBottomRail: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = store?.theme ?? ThemePalette.forAppearance(effectiveAppearance)
        palette.nsSidebarAndRailBackground.setFill()
        bounds.fill()

        palette.nsRailSeam.setFill()
        if isBottomRail {
            // Top 1px inner viewport seam & bottom 1px visible outer edge
            CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
            CGRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        } else {
            // Left 1px inner viewport seam & right 1px visible outer edge
            CGRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
            CGRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        }
    }
}

/// Opaque theme-aware letterbox/pillarbox framing strip around an aspect-ratio-locked hosted window (such as OpenUU remote streaming).
/// Blocks desktop/background window bleed-through, intercepts stray clicks, supports 1:1 lockstep dragging,
/// double-click to snap container to aspect ratio, and right-click quick actions.
private final class ViewportMatteView: NSView {
    enum InnerEdge {
        case top
        case bottom
        case left
        case right
    }

    weak var store: WorkspaceStore?
    let innerEdge: InnerEdge

    init(innerEdge: InnerEdge) {
        self.innerEdge = innerEdge
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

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

    override func draw(_ dirtyRect: NSRect) {
        let palette = store?.theme ?? ThemePalette.forAppearance(effectiveAppearance)
        palette.nsMatteBackground.setFill()
        bounds.fill()

        guard bounds.width >= 1, bounds.height >= 1 else { return }
        palette.nsMatteSeam.setFill()
        switch innerEdge {
        case .bottom:
            CGRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        case .top:
            CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        case .right:
            CGRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        case .left:
            CGRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            presentContextMenu(with: event)
            return
        }
        guard let win = window, let store else { return }

        if event.clickCount == 2 {
            store.snapContainerToActiveWindowAspectRatio()
            return
        }

        let startMouse = NSEvent.mouseLocation
        let startFrame = win.frame
        var didDrag = false

        win.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { trackedEvent, stop in
            guard let trackedEvent else {
                stop.pointee = true
                return
            }

            switch trackedEvent.type {
            case .leftMouseDragged:
                let currentMouse = NSEvent.mouseLocation
                let dx = currentMouse.x - startMouse.x
                let dy = currentMouse.y - startMouse.y
                if !didDrag {
                    if hypot(dx, dy) < 1.5 {
                        return
                    }
                    didDrag = true
                    store.beginInteractiveContainerTransform()
                }
                var proposed = startFrame
                proposed.origin.x = round(startFrame.origin.x + dx)
                proposed.origin.y = round(startFrame.origin.y + dy)
                store.updateInteractiveContainerMove(proposedContainerAppKitFrame: proposed)

            case .leftMouseUp:
                if didDrag {
                    store.endInteractiveContainerTransform()
                }
                stop.pointee = true

            default:
                break
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        presentContextMenu(with: event)
    }

    private func presentContextMenu(with event: NSEvent) {
        guard store != nil else { return }
        let menu = NSMenu()
        menu.appearance = self.effectiveAppearance

        let snapItem = NSMenuItem(
            title: "容器贴合此窗口比例（消除留边）",
            action: #selector(handleSnapAspect),
            keyEquivalent: ""
        )
        snapItem.target = self
        menu.addItem(snapItem)

        let unlockItem = NSMenuItem(
            title: "关闭等比锁定（自由铺满视口）",
            action: #selector(handleUnlockAspect),
            keyEquivalent: ""
        )
        unlockItem.target = self
        menu.addItem(unlockItem)

        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func handleSnapAspect() {
        store?.snapContainerToActiveWindowAspectRatio()
    }

    @objc private func handleUnlockAspect() {
        store?.toggleActiveWindowAspectRatioLock()
    }
}

/// Straddles the visible outer border of WindowGear (`5pt` invisible exterior halo + `3pt` on the visible edge = `8pt` total),
/// matching macOS native NSWindow edge resize ergonomics so the resize cursor appears right at the outer border.
private final class ResizeBorderOverlayView: NSView {
    struct EdgeMask: OptionSet {
        let rawValue: Int
        static let left   = EdgeMask(rawValue: 1 << 0)
        static let right  = EdgeMask(rawValue: 1 << 1)
        static let top    = EdgeMask(rawValue: 1 << 2)
        static let bottom = EdgeMask(rawValue: 1 << 3)
    }

    weak var store: WorkspaceStore?
    var outerHalo: CGFloat = 5
    var minContainerSize = CGSize(width: 730, height: 490)

    /// Total resize hit thickness from the panel's outer bounds (`5pt` exterior halo + `3pt` on the visible border).
    private var hitBandThickness: CGFloat { outerHalo + 3 }
    private var cornerSpan: CGFloat { outerHalo + 14 }
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Paint alpha = 1/255 ONLY in the outer `outerHalo` ring outside the visible chrome so macOS WindowServer
        // delivers hover/drag events 5pt outside the visible border while keeping the center viewport 100% 0-alpha!
        let haloColor = NSColor(white: 0.0, alpha: 0.005)
        haloColor.setFill()

        let w = bounds.width
        let h = bounds.height
        let o = outerHalo
        guard w > 2 * o, h > 2 * o else { return }

        // Bottom, Top, Left, Right exterior halo strips
        CGRect(x: 0, y: 0, width: w, height: o).fill()
        CGRect(x: 0, y: h - o, width: w, height: o).fill()
        CGRect(x: 0, y: o, width: o, height: h - 2 * o).fill()
        CGRect(x: w - o, y: o, width: o, height: h - 2 * o).fill()

        // Crisp 1px outer frame line around the visible chrome perimeter (`insetBy(o, o)`)
        let palette = store?.theme ?? ThemePalette.forAppearance(effectiveAppearance)
        let visibleFrame = bounds.insetBy(dx: o + 0.5, dy: o + 0.5)
        let borderPath = NSBezierPath(rect: visibleFrame)
        borderPath.lineWidth = 1.0
        palette.nsOuterPerimeterBorder.setStroke()
        borderPath.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    private func detectEdges(at localPoint: NSPoint) -> EdgeMask {
        let expanded = bounds.insetBy(dx: -1, dy: -1)
        guard expanded.contains(localPoint) else { return [] }

        // Protect custom traffic lights region at top-left inside visible chrome
        let trafficMinX = outerHalo + 8
        let trafficMaxX = outerHalo + 76
        let trafficMinY = bounds.height - outerHalo - 42
        let trafficMaxY = bounds.height - outerHalo - 4
        if localPoint.x >= trafficMinX && localPoint.x <= trafficMaxX &&
           localPoint.y >= trafficMinY && localPoint.y <= trafficMaxY {
            return []
        }

        let band = hitBandThickness
        let nearLeft = localPoint.x <= band
        let nearRight = localPoint.x >= bounds.width - band
        let nearBottom = localPoint.y <= band
        let nearTop = localPoint.y >= bounds.height - band

        guard nearLeft || nearRight || nearBottom || nearTop else {
            return []
        }

        let cSpan = cornerSpan
        if localPoint.x >= bounds.width - cSpan && localPoint.y <= cSpan {
            return [.right, .bottom]
        }
        if localPoint.x <= cSpan && localPoint.y <= cSpan {
            return [.left, .bottom]
        }
        if localPoint.x >= bounds.width - cSpan && localPoint.y >= bounds.height - cSpan {
            return [.right, .top]
        }
        if localPoint.x <= cSpan && localPoint.y >= bounds.height - cSpan {
            return [.left, .top]
        }

        var mask: EdgeMask = []
        if nearLeft { mask.insert(.left) }
        if nearRight { mask.insert(.right) }
        if nearBottom { mask.insert(.bottom) }
        if nearTop { mask.insert(.top) }
        return mask
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return detectEdges(at: local).isEmpty ? nil : self
    }

    private func updateCursor(for event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let edges = detectEdges(at: local)
        if edges.isEmpty {
            NSCursor.arrow.set()
        } else {
            cursor(for: edges).set()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        updateCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursor(for: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    private func cursor(for edges: EdgeMask) -> NSCursor {
        #if compiler(>=6.0)
        if #available(macOS 15.0, *) {
            if edges == [.left, .top] {
                return NSCursor.frameResize(position: .topLeft, directions: .all)
            } else if edges == [.right, .top] {
                return NSCursor.frameResize(position: .topRight, directions: .all)
            } else if edges == [.left, .bottom] {
                return NSCursor.frameResize(position: .bottomLeft, directions: .all)
            } else if edges == [.right, .bottom] {
                return NSCursor.frameResize(position: .bottomRight, directions: .all)
            } else if edges.contains(.left) {
                return NSCursor.frameResize(position: .left, directions: .all)
            } else if edges.contains(.right) {
                return NSCursor.frameResize(position: .right, directions: .all)
            } else if edges.contains(.top) {
                return NSCursor.frameResize(position: .top, directions: .all)
            } else if edges.contains(.bottom) {
                return NSCursor.frameResize(position: .bottom, directions: .all)
            }
        }
        #endif
        if edges.contains(.left) || edges.contains(.right) {
            return .resizeLeftRight
        }
        return .resizeUpDown
    }

    override func mouseDown(with event: NSEvent) {
        guard let win = window, let store else { return }
        let local = convert(event.locationInWindow, from: nil)
        let edges = detectEdges(at: local)
        guard !edges.isEmpty else { return }

        let activeCursor = cursor(for: edges)
        activeCursor.set()
        let startMouse = NSEvent.mouseLocation
        let startFrame = win.frame
        store.beginInteractiveContainerTransform()

        win.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { [weak self] tracked, stop in
            guard let self, let tracked else {
                stop.pointee = true
                return
            }

            switch tracked.type {
            case .leftMouseDragged:
                activeCursor.set()
                let cur = NSEvent.mouseLocation
                let dx = cur.x - startMouse.x
                let dy = cur.y - startMouse.y

                var rect = startFrame

                if edges.contains(.right) {
                    rect.size.width = max(self.minContainerSize.width, round(startFrame.width + dx))
                }
                if edges.contains(.left) {
                    let proposedWidth = max(self.minContainerSize.width, round(startFrame.width - dx))
                    rect.origin.x = startFrame.maxX - proposedWidth
                    rect.size.width = proposedWidth
                }
                if edges.contains(.top) {
                    rect.size.height = max(self.minContainerSize.height, round(startFrame.height + dy))
                }
                if edges.contains(.bottom) {
                    let proposedHeight = max(self.minContainerSize.height, round(startFrame.height - dy))
                    rect.origin.y = startFrame.maxY - proposedHeight
                    rect.size.height = proposedHeight
                }

                store.updateInteractiveContainerResize(proposedContainerAppKitFrame: rect)

            case .leftMouseUp:
                store.endInteractiveContainerTransform()
                let endLocal = self.convert(tracked.locationInWindow, from: nil)
                let endEdges = self.detectEdges(at: endLocal)
                if endEdges.isEmpty {
                    NSCursor.arrow.set()
                } else {
                    self.cursor(for: endEdges).set()
                }
                stop.pointee = true

            default:
                break
            }
        }
    }
}

/// Root container view whose center viewport rectangle contains ZERO views and ZERO layers (pure 0-alpha)
/// whenever a hosted third-party window is active.
private final class RootPassthroughView: NSView {
    var isViewportCutoutActive: Bool = false
    var viewportRectInView: CGRect = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        if isViewportCutoutActive && viewportRectInView.contains(localPoint) {
            return nil
        }
        return super.hitTest(point)
    }
}

private final class ContainerNSPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class ContainerWindowController: NSWindowController, NSWindowDelegate, ContainerWindowControlling {
    private let store: WorkspaceStore

    private let outerResizeHalo: CGFloat = 5
    private let expandedSidebarWidth: CGFloat = 196
    private let collapsedSidebarWidth: CGFloat = 72
    private let topBarHeight: CGFloat = 46
    private let borderThickness: CGFloat = 4

    private let rootView = RootPassthroughView(frame: .zero)
    private let sidebarHostingView: FirstMouseHostingView<SidebarView>
    private let tabBarHostingView: FirstMouseHostingView<TabBarView>
    private let viewportOverlayHostingView: FirstMouseHostingView<ViewportOverlayView>
    private let bottomRailView = FrameRailView(frame: .zero)
    private let rightRailView = FrameRailView(frame: .zero)
    private let topMatteView = ViewportMatteView(innerEdge: .bottom)
    private let bottomMatteView = ViewportMatteView(innerEdge: .top)
    private let leftMatteView = ViewportMatteView(innerEdge: .right)
    private let rightMatteView = ViewportMatteView(innerEdge: .left)
    private let resizeOverlayView = ResizeBorderOverlayView(frame: .zero)

    /// Exact Quartz rectangle of the hosted window inside the viewport when aspect-ratio locking leaves matte margins.
    private var activeCutoutQuartzRect: CGRect?
    private var savedPreZoomFrame: CGRect?
    private var isContainerHiddenMinimized: Bool = false
    private var promptPanel: ContainerNSPanel?
    private let promptPanelSize = CGSize(width: 440, height: 112)

    init(store: WorkspaceStore) {
        self.store = store
        self.sidebarHostingView = FirstMouseHostingView(rootView: SidebarView(store: store))
        self.tabBarHostingView = FirstMouseHostingView(rootView: TabBarView(store: store))
        self.viewportOverlayHostingView = FirstMouseHostingView(rootView: ViewportOverlayView(store: store))
        self.bottomRailView.isBottomRail = true
        self.rightRailView.isBottomRail = false
        self.resizeOverlayView.outerHalo = outerResizeHalo

        let initialRect = Self.defaultInitialWindowRect(halo: outerResizeHalo)
        let panel = ContainerNSPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "WindowGear"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.acceptsMouseMovedEvents = true
        panel.isReleasedWhenClosed = false
        panel.level = .normal
        panel.minSize = NSSize(width: 730, height: 490)
        panel.collectionBehavior = [.managed, .fullScreenNone]

        super.init(window: panel)
        panel.delegate = self
        bottomRailView.store = store
        rightRailView.store = store
        resizeOverlayView.store = store
        topMatteView.store = store
        bottomMatteView.store = store
        leftMatteView.store = store
        rightMatteView.store = store

        setupViewHierarchy(in: panel)
        store.containerController = self
        updateAppearance()
        updateViewportPresentation()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func defaultInitialWindowRect(halo: CGFloat) -> CGRect {
        let visible = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? CGRect(x: 80, y: 80, width: 1280, height: 820)
        let w = min(max(round(visible.width * 0.82), 960), 1520) + 2 * halo
        let h = min(max(round(visible.height * 0.84), 640), 1000) + 2 * halo
        let x = round(visible.midX - w / 2)
        let y = round(visible.midY - h / 2)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func setupViewHierarchy(in win: NSWindow) {
        rootView.frame = CGRect(origin: .zero, size: win.frame.size)
        rootView.autoresizingMask = [.width, .height]

        rootView.addSubview(sidebarHostingView)
        rootView.addSubview(tabBarHostingView)
        rootView.addSubview(bottomRailView)
        rootView.addSubview(rightRailView)
        rootView.addSubview(topMatteView)
        rootView.addSubview(bottomMatteView)
        rootView.addSubview(leftMatteView)
        rootView.addSubview(rightMatteView)
        rootView.addSubview(viewportOverlayHostingView)
        rootView.addSubview(resizeOverlayView)

        win.contentView = rootView
        layoutChromeSubviews()
    }

    private var currentSidebarWidth: CGFloat {
        store.isSidebarCollapsed ? collapsedSidebarWidth : expandedSidebarWidth
    }

    private func computeViewportRectInView(for bounds: CGRect) -> CGRect {
        let o = outerResizeHalo
        let sbW = currentSidebarWidth
        let width = max(0, bounds.width - 2 * o - sbW - borderThickness)
        let height = max(0, bounds.height - 2 * o - topBarHeight - borderThickness)
        return CGRect(x: o + sbW, y: o + borderThickness, width: width, height: height)
    }

    private func resolvedCutoutRectInView(within vp: CGRect) -> CGRect {
        guard store.shouldUseTransparentViewportCutout,
              let win = window else {
            return vp
        }

        let targetQuartz: CGRect?
        if let explicit = activeCutoutQuartzRect {
            targetQuartz = explicit
        } else if let active = store.activeWindow, active.isAspectRatioLocked {
            let vpQuartz = viewportQuartzRect(forContainerAppKitFrame: win.frame)
            targetQuartz = ScreenCoordinateConverter.aspectFitRect(
                in: vpQuartz,
                aspectRatio: active.preferredAspectRatio
            )
        } else {
            targetQuartz = nil
        }

        guard let quartz = targetQuartz else {
            return vp
        }

        let appKitRect = ScreenCoordinateConverter.quartzToAppKit(quartz)
        let localRect = CGRect(
            x: round(appKitRect.origin.x - win.frame.origin.x),
            y: round(appKitRect.origin.y - win.frame.origin.y),
            width: round(appKitRect.width),
            height: round(appKitRect.height)
        )
        let intersected = localRect.intersection(vp)
        if intersected.isNull || intersected.width < 10 || intersected.height < 10 {
            return vp
        }
        return intersected
    }

    private func layoutChromeSubviews() {
        let b = rootView.bounds
        let o = outerResizeHalo
        let visibleW = max(0, b.width - 2 * o)
        let visibleH = max(0, b.height - 2 * o)
        let sbW = currentSidebarWidth
        let vp = computeViewportRectInView(for: b)
        let useCutout = store.shouldUseTransparentViewportCutout
        let cutout = resolvedCutoutRectInView(within: vp)

        sidebarHostingView.frame = CGRect(x: o, y: o, width: sbW, height: visibleH)
        tabBarHostingView.frame = CGRect(
            x: o + sbW,
            y: max(o, b.height - o - topBarHeight),
            width: max(0, visibleW - sbW),
            height: topBarHeight
        )
        bottomRailView.frame = CGRect(
            x: o + sbW,
            y: o,
            width: max(0, visibleW - sbW),
            height: borderThickness
        )
        rightRailView.frame = CGRect(
            x: max(o, b.width - o - borderThickness),
            y: o + borderThickness,
            width: borderThickness,
            height: max(0, visibleH - topBarHeight - borderThickness)
        )

        let topMatteH = max(0, vp.maxY - cutout.maxY)
        let bottomMatteH = max(0, cutout.minY - vp.minY)
        let leftMatteW = max(0, cutout.minX - vp.minX)
        let rightMatteW = max(0, vp.maxX - cutout.maxX)

        topMatteView.frame = CGRect(x: vp.minX, y: cutout.maxY, width: vp.width, height: topMatteH)
        bottomMatteView.frame = CGRect(x: vp.minX, y: vp.minY, width: vp.width, height: bottomMatteH)
        leftMatteView.frame = CGRect(x: vp.minX, y: cutout.minY, width: leftMatteW, height: cutout.height)
        rightMatteView.frame = CGRect(x: cutout.maxX, y: cutout.minY, width: rightMatteW, height: cutout.height)

        topMatteView.isHidden = !useCutout || topMatteH < 0.5
        bottomMatteView.isHidden = !useCutout || bottomMatteH < 0.5
        leftMatteView.isHidden = !useCutout || leftMatteW < 0.5
        rightMatteView.isHidden = !useCutout || rightMatteW < 0.5

        topMatteView.needsDisplay = true
        bottomMatteView.needsDisplay = true
        leftMatteView.needsDisplay = true
        rightMatteView.needsDisplay = true

        viewportOverlayHostingView.frame = vp
        resizeOverlayView.frame = b
        resizeOverlayView.needsDisplay = true
        rootView.viewportRectInView = useCutout ? cutout : vp
    }

    // MARK: - ContainerWindowControlling

    func minimumViewportSize() -> CGSize {
        let minWin = window?.minSize ?? NSSize(width: 730, height: 490)
        let sbW = currentSidebarWidth
        return CGSize(
            width: max(160, minWin.width - 2 * outerResizeHalo - sbW - borderThickness),
            height: max(120, minWin.height - 2 * outerResizeHalo - topBarHeight - borderThickness)
        )
    }

    func maximumVisibleViewportSize() -> CGSize {
        let rawVisible = window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let sbW = currentSidebarWidth
        return CGSize(
            width: max(320, rawVisible.width - sbW - borderThickness),
            height: max(240, rawVisible.height - topBarHeight - borderThickness)
        )
    }

    func clampContainerAppKitFrameToScreenTop(_ proposedFrame: CGRect) -> CGRect {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return proposedFrame }
        let midX = proposedFrame.midX
        let overlappingScreens = screens.filter { midX >= $0.frame.minX && midX <= $0.frame.maxX }
        guard let highestScreen = (overlappingScreens.isEmpty ? screens : overlappingScreens).max(by: { $0.visibleFrame.maxY < $1.visibleFrame.maxY }) else {
            return proposedFrame
        }
        let maxAllowedContainerTop = highestScreen.visibleFrame.maxY + outerResizeHalo
        if proposedFrame.maxY > maxAllowedContainerTop {
            var clamped = proposedFrame
            clamped.origin.y = round(maxAllowedContainerTop - proposedFrame.height)
            return clamped
        }
        return proposedFrame
    }

    func viewportQuartzRect() -> CGRect {
        guard let win = window else { return .zero }
        return viewportQuartzRect(forContainerAppKitFrame: win.frame)
    }

    func viewportQuartzRect(forContainerAppKitFrame containerFrame: CGRect) -> CGRect {
        let o = outerResizeHalo
        let sbW = currentSidebarWidth
        let vpAppKit = CGRect(
            x: containerFrame.origin.x + o + sbW,
            y: containerFrame.origin.y + o + borderThickness,
            width: max(100, containerFrame.width - 2 * o - sbW - borderThickness),
            height: max(100, containerFrame.height - 2 * o - topBarHeight - borderThickness)
        )
        return ScreenCoordinateConverter.appKitToQuartz(vpAppKit)
    }

    func setViewportCutout(quartzRect: CGRect?) {
        activeCutoutQuartzRect = quartzRect
        layoutChromeSubviews()
    }

    func wrapContainerAroundViewport(quartzRect: CGRect, cutoutQuartzRect: CGRect?) {
        let cutoutChanged = (activeCutoutQuartzRect != cutoutQuartzRect)
        activeCutoutQuartzRect = cutoutQuartzRect

        let o = outerResizeHalo
        let sbW = currentSidebarWidth
        let containerQuartz = CGRect(
            x: quartzRect.origin.x - sbW - o,
            y: quartzRect.origin.y - topBarHeight - o,
            width: quartzRect.width + sbW + borderThickness + 2 * o,
            height: quartzRect.height + topBarHeight + borderThickness + 2 * o
        )
        let containerAppKit = ScreenCoordinateConverter.quartzToAppKit(containerQuartz)
        let didSetFrame = setDirectContainerFrameInternal(containerAppKit)
        if !didSetFrame && cutoutChanged {
            layoutChromeSubviews()
        }
    }

    func setDirectContainerFrame(_ appKitFrame: CGRect) {
        _ = setDirectContainerFrameInternal(appKitFrame)
    }

    @discardableResult
    private func setDirectContainerFrameInternal(_ appKitFrame: CGRect) -> Bool {
        guard let win = window else { return false }
        if abs(win.frame.origin.x - appKitFrame.origin.x) > 0.5 ||
           abs(win.frame.origin.y - appKitFrame.origin.y) > 0.5 ||
           abs(win.frame.width - appKitFrame.width) > 0.5 ||
           abs(win.frame.height - appKitFrame.height) > 0.5 {
            win.setFrame(appKitFrame, display: true)
            layoutChromeSubviews()
            positionPromptPanelIfNeeded()
            return true
        }
        return false
    }

    func updateAppearance() {
        let targetAppearance = store.appearanceMode.nsAppearance
        window?.appearance = targetAppearance
        promptPanel?.appearance = targetAppearance
        sidebarHostingView.appearance = targetAppearance
        tabBarHostingView.appearance = targetAppearance
        viewportOverlayHostingView.appearance = targetAppearance
        bottomRailView.needsDisplay = true
        rightRailView.needsDisplay = true
        topMatteView.needsDisplay = true
        bottomMatteView.needsDisplay = true
        leftMatteView.needsDisplay = true
        rightMatteView.needsDisplay = true
        resizeOverlayView.needsDisplay = true
    }

    func updateViewportPresentation() {
        let useCutout = store.shouldUseTransparentViewportCutout
        if !useCutout {
            activeCutoutQuartzRect = nil
        }
        rootView.isViewportCutoutActive = useCutout
        viewportOverlayHostingView.isHidden = useCutout
        layoutChromeSubviews()
    }

    func updateAutoCapturePromptPresentation() {
        guard let win = window else { return }
        if store.pendingAutoCapturePrompt != nil && !isContainerHiddenMinimized {
            let pPanel = ensurePromptPanel()
            positionPromptPanelIfNeeded()
            if pPanel.parent == nil {
                win.addChildWindow(pPanel, ordered: .above)
            }
            pPanel.orderFront(nil)
        } else if let pPanel = promptPanel {
            if pPanel.parent != nil {
                win.removeChildWindow(pPanel)
            }
            pPanel.orderOut(nil)
        }
    }

    private func ensurePromptPanel() -> ContainerNSPanel {
        if let existing = promptPanel {
            return existing
        }
        let panel = ContainerNSPanel(
            contentRect: CGRect(origin: .zero, size: promptPanelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = store.appearanceMode.nsAppearance
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.contentView = FirstMouseHostingView(rootView: AutoCapturePromptView(store: store))
        promptPanel = panel
        return panel
    }

    private func positionPromptPanelIfNeeded() {
        guard let win = window, let pPanel = promptPanel else { return }
        let x = win.frame.maxX - outerResizeHalo - borderThickness - promptPanelSize.width - 16
        let y = win.frame.maxY - outerResizeHalo - topBarHeight - promptPanelSize.height - 12
        let targetFrame = CGRect(x: round(x), y: round(y), width: promptPanelSize.width, height: promptPanelSize.height)
        if pPanel.frame != targetFrame {
            pPanel.setFrame(targetFrame, display: true)
        }
    }

    func keepContainerFrontNonActivating() {
        guard let win = window, !isContainerHiddenMinimized else { return }
        win.orderFrontRegardless()
    }

    func orderContainerAbove(windowID: CGWindowID) {
        guard let win = window, !isContainerHiddenMinimized else { return }
        win.order(.above, relativeTo: Int(windowID))
    }

    func bringContainerToFront(activateApp: Bool) {
        guard let win = window else { return }
        if isContainerHiddenMinimized {
            isContainerHiddenMinimized = false
            win.orderFront(nil)
            store.containerDidDeminiaturize()
            updateAutoCapturePromptPresentation()
        }
        if activateApp {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
        } else {
            win.orderFrontRegardless()
        }
    }

    func ensureContainerVisible() {
        guard let win = window else { return }
        if isContainerHiddenMinimized {
            isContainerHiddenMinimized = false
            win.orderFront(nil)
            store.containerDidDeminiaturize()
            updateAutoCapturePromptPresentation()
        } else if !win.isVisible {
            win.orderFront(nil)
            updateAutoCapturePromptPresentation()
        }
    }

    func minimizeContainer() {
        guard let win = window, !isContainerHiddenMinimized else { return }
        isContainerHiddenMinimized = true
        if let pPanel = promptPanel {
            if pPanel.parent != nil {
                win.removeChildWindow(pPanel)
            }
            pPanel.orderOut(nil)
        }
        store.containerWillMinimize()
        win.orderOut(nil)
    }

    func toggleZoomContainer() {
        guard let win = window else { return }
        let rawVisible = win.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? Self.defaultInitialWindowRect(halo: outerResizeHalo)
        let zoomTarget = rawVisible.insetBy(dx: -outerResizeHalo, dy: -outerResizeHalo)

        if let saved = savedPreZoomFrame,
           abs(win.frame.width - zoomTarget.width) < 16,
           abs(win.frame.height - zoomTarget.height) < 16 {
            savedPreZoomFrame = nil
            store.applyProgrammaticContainerFrame(saved)
        } else {
            savedPreZoomFrame = win.frame
            store.applyProgrammaticContainerFrame(zoomTarget)
        }
    }

    func requestCloseContainer() {
        guard let win = window else { return }
        let count = store.allManagedWindows.count
        guard count > 0 else {
            NSApp.terminate(nil)
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)

        let alert = NSAlert()
        alert.messageText = "关闭 WindowGear 容器"
        alert.informativeText = "当前容器内有 \(count) 个纳管窗口。退出前会将所有窗口恢复到原来的桌面位置与尺寸。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "释放全部窗口并退出")
        alert.addButton(withTitle: "仅隐藏容器")
        alert.addButton(withTitle: "取消")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            store.releaseAllWindows(synchronously: true)
            NSApp.terminate(nil)
        case .alertSecondButtonReturn:
            minimizeContainer()
        default:
            if let active = store.activeWindow, !store.isWindowPickerPresented {
                store.selectWindow(active.id)
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        layoutChromeSubviews()
    }
}
