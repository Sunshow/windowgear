import AppKit
import ApplicationServices
import SwiftUI

/// Generates high-DPI (`@2x`) documentation screenshots directly from WindowGear's real SwiftUI views
/// using 100% synthetic demo data — zero ScreenCaptureKit/screencapture calls, zero local window queries,
/// and zero access to user configuration files.
@MainActor
enum ReadmeScreenshotGenerator {
    private static let windowSize = CGSize(width: 1140, height: 760)
    private static let canvasPadding: CGFloat = 26
    private static let retainedStub = PreviewContainerStub(viewportRect: CGRect(x: 0, y: 0, width: 940, height: 710))

    private final class PreviewContainerStub: ContainerWindowControlling {
        let viewportRect: CGRect
        init(viewportRect: CGRect) { self.viewportRect = viewportRect }
        func minimumViewportSize() -> CGSize { CGSize(width: 520, height: 430) }
        func maximumVisibleViewportSize() -> CGSize { CGSize(width: 1920, height: 1080) }
        func clampContainerAppKitFrameToScreenTop(_ proposedFrame: CGRect) -> CGRect { proposedFrame }
        func viewportQuartzRect() -> CGRect { viewportRect }
        func viewportQuartzRect(forContainerAppKitFrame containerFrame: CGRect) -> CGRect { viewportRect }
        func setViewportCutout(quartzRect: CGRect?) {}
        func wrapContainerAroundViewport(quartzRect: CGRect, cutoutQuartzRect: CGRect?) {}
        func setDirectContainerFrame(_ appKitFrame: CGRect) {}
        func updateViewportPresentation() {}
        func updateAutoCapturePromptPresentation() {}
        func keepContainerFrontNonActivating() {}
        func orderContainerAbove(windowID: CGWindowID) {}
        func bringContainerToFront(activateApp: Bool) {}
        func ensureContainerVisible() {}
        func minimizeContainer() {}
        func toggleZoomContainer() {}
        func requestCloseContainer() {}
    }

    static func generateAll(outputDirectory: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)

        if let repoIcon = NSImage(contentsOfFile: "Resources/AppIcon-1024.png") {
            app.applicationIconImage = repoIcon
        }

        let outURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        renderAndSave(
            view: makeHeroWorkspaceScene(),
            to: outURL.appendingPathComponent("overview-workspace.png")
        )
        renderAndSave(
            view: makeWindowPickerScene(),
            to: outURL.appendingPathComponent("window-picker.png")
        )
        renderAndSave(
            view: makeSmartSuggestionBuilderScene(),
            to: outURL.appendingPathComponent("smart-logical-groups.png")
        )
        renderAndSave(
            view: makeRegexLogicalGroupEditorScene(),
            to: outURL.appendingPathComponent("regex-logical-groups.png")
        )

        print("Generated 4 sanitized README screenshots in \(outURL.path)")
    }

    // MARK: - Synthetic Vector App Icons

    private static func makeSquircleIcon(symbol: String, topHex: UInt32, bottomHex: UInt32) -> NSImage {
        let size = NSSize(width: 64, height: 64)
        let img = NSImage(size: size)
        img.lockFocus()

        let rect = NSRect(x: 4, y: 4, width: 56, height: 56)
        let path = NSBezierPath(roundedRect: rect, xRadius: 13, yRadius: 13)
        let cTop = nsColor(hex: topHex)
        let cBot = nsColor(hex: bottomHex)
        let gradient = NSGradient(starting: cTop, ending: cBot)
        gradient?.draw(in: path, angle: -90)

        NSColor.white.withAlphaComponent(0.22).setStroke()
        path.lineWidth = 1.2
        path.stroke()

        if let symImg = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 26, weight: .semibold)
                .applying(.init(hierarchicalColor: .white))
            let configured = symImg.withSymbolConfiguration(cfg) ?? symImg
            let sSize = configured.size
            let drawRect = NSRect(
                x: (size.width - sSize.width) / 2,
                y: (size.height - sSize.height) / 2,
                width: sSize.width,
                height: sSize.height
            )
            configured.draw(in: drawRect)
        }

        img.unlockFocus()
        return img
    }

    private static func nsColor(hex: UInt32) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: 1.0)
    }

    private static var dummyAXElement: AXUIElement {
        AXUIElementCreateSystemWide()
    }

    // MARK: - Synthetic Demo Datasets (Zero Local Data)

    private static func buildDemoEntities() -> (
        groups: [AppGroup],
        discovered: [DiscoveredAppSection],
        logicalDefs: [LogicalGroupDefinition],
        rules: [AppAutoCaptureRule]
    ) {
        let iconAntigravity = makeSquircleIcon(symbol: "sparkles", topHex: 0x3B82F6, bottomHex: 0x1D4ED8)
        let iconIDEA = makeSquircleIcon(symbol: "curlybraces.square.fill", topHex: 0xF97316, bottomHex: 0xDB2777)
        let iconBrowser = makeSquircleIcon(symbol: "globe", topHex: 0x10B981, bottomHex: 0x047857)
        let iconTerminal = makeSquircleIcon(symbol: "terminal.fill", topHex: 0x334155, bottomHex: 0x0F172A)
        let iconDB = makeSquircleIcon(symbol: "cylinder.split.1x2.fill", topHex: 0x8B5CF6, bottomHex: 0x6D28D9)

        let logicalRemoteAG = LogicalGroupDefinition(
            id: "group:remote-antigravity",
            name: "Antigravity (远程)",
            iconSymbol: LogicalGroupDefinition.autoIconSymbol,
            isEnabled: true,
            sourceScope: .remoteOnly,
            combinator: .all,
            conditions: [LogicalGroupCondition(field: .appName, op: .startsWith, pattern: "Antigravity")],
            autoCaptureMatchedWindows: true
        )

        let logicalOrderProject = LogicalGroupDefinition(
            id: "group:order-project",
            name: "Order 核心服务",
            iconSymbol: "shippingbox.fill",
            isEnabled: true,
            sourceScope: .all,
            combinator: .any,
            conditions: [LogicalGroupCondition(field: .windowTitle, op: .regex, pattern: "(order-service|checkout-api)")],
            autoCaptureMatchedWindows: true
        )

        let win1 = ManagedWindow(
            id: 101,
            pid: 1001,
            defaultAppGroupID: "ren.onekb.openuu.dockproxy.HOST_A__com.google.antigravity",
            appGroupID: logicalRemoteAG.id,
            bundleIdentifier: "ren.onekb.openuu.dockproxy.HOST_A__com.google.antigravity",
            appName: "Antigravity",
            title: "api-gateway — RouterMiddleware.swift",
            originalFrame: CGRect(x: 120, y: 80, width: 2369, height: 1305),
            isRemoteStreamWindow: true,
            isAspectRatioLocked: true,
            preferredAspectRatio: 2369.0 / 1305.0,
            axElement: dummyAXElement,
            capturedAt: Date()
        )
        let win2 = ManagedWindow(
            id: 102,
            pid: 1002,
            defaultAppGroupID: "ren.onekb.openuu.dockproxy.HOST_B__com.google.antigravity",
            appGroupID: logicalRemoteAG.id,
            bundleIdentifier: "ren.onekb.openuu.dockproxy.HOST_B__com.google.antigravity",
            appName: "Antigravity",
            title: " billing-worker — InvoiceScheduler.go",
            originalFrame: CGRect(x: 140, y: 90, width: 2056, height: 1290),
            isRemoteStreamWindow: true,
            isAspectRatioLocked: true,
            preferredAspectRatio: 2056.0 / 1290.0,
            axElement: dummyAXElement,
            capturedAt: Date()
        )
        let win3 = ManagedWindow(
            id: 201,
            pid: 2001,
            defaultAppGroupID: "com.jetbrains.intellij",
            appGroupID: logicalOrderProject.id,
            bundleIdentifier: "com.jetbrains.intellij",
            appName: "IntelliJ IDEA",
            title: "order-service — OrderController.kt",
            originalFrame: CGRect(x: 160, y: 100, width: 1440, height: 900),
            isRemoteStreamWindow: false,
            isAspectRatioLocked: false,
            preferredAspectRatio: 1.6,
            axElement: dummyAXElement,
            capturedAt: Date()
        )
        let win4 = ManagedWindow(
            id: 202,
            pid: 3001,
            defaultAppGroupID: "com.googlecode.iterm2",
            appGroupID: logicalOrderProject.id,
            bundleIdentifier: "com.googlecode.iterm2",
            appName: "iTerm2",
            title: "checkout-api — zsh (docker compose logs)",
            originalFrame: CGRect(x: 200, y: 140, width: 1200, height: 760),
            isRemoteStreamWindow: false,
            isAspectRatioLocked: false,
            preferredAspectRatio: 1.58,
            axElement: dummyAXElement,
            capturedAt: Date()
        )
        let win5 = ManagedWindow(
            id: 301,
            pid: 4001,
            defaultAppGroupID: "com.google.Chrome",
            appGroupID: "com.google.Chrome",
            bundleIdentifier: "com.google.Chrome",
            appName: "Google Chrome",
            title: "Architecture RFC #42 — Pull Requests",
            originalFrame: CGRect(x: 180, y: 110, width: 1440, height: 900),
            isRemoteStreamWindow: false,
            isAspectRatioLocked: false,
            preferredAspectRatio: 1.6,
            axElement: dummyAXElement,
            capturedAt: Date()
        )
        let win6 = ManagedWindow(
            id: 401,
            pid: 5001,
            defaultAppGroupID: "com.jetbrains.datagrip",
            appGroupID: "com.jetbrains.datagrip",
            bundleIdentifier: "com.jetbrains.datagrip",
            appName: "DataGrip",
            title: "postgres@staging — query_console_1.sql",
            originalFrame: CGRect(x: 210, y: 120, width: 1360, height: 860),
            isRemoteStreamWindow: false,
            isAspectRatioLocked: false,
            preferredAspectRatio: 1.58,
            axElement: dummyAXElement,
            capturedAt: Date()
        )

        let groups: [AppGroup] = [
            AppGroup(
                id: logicalRemoteAG.id,
                pid: 1001,
                bundleIdentifier: nil,
                appName: logicalRemoteAG.name,
                icon: iconAntigravity,
                isRemoteStreamApp: true,
                isLogicalGroup: true,
                customIconSymbol: nil,
                windows: [win1, win2]
            ),
            AppGroup(
                id: logicalOrderProject.id,
                pid: 2001,
                bundleIdentifier: nil,
                appName: logicalOrderProject.name,
                icon: iconIDEA,
                isRemoteStreamApp: false,
                isLogicalGroup: true,
                customIconSymbol: "shippingbox.fill",
                windows: [win3, win4]
            ),
            AppGroup(
                id: "com.google.Chrome",
                pid: 4001,
                bundleIdentifier: "com.google.Chrome",
                appName: "Google Chrome",
                icon: iconBrowser,
                isRemoteStreamApp: false,
                isLogicalGroup: false,
                customIconSymbol: nil,
                windows: [win5]
            ),
            AppGroup(
                id: "com.jetbrains.datagrip",
                pid: 5001,
                bundleIdentifier: "com.jetbrains.datagrip",
                appName: "DataGrip",
                icon: iconDB,
                isRemoteStreamApp: false,
                isLogicalGroup: false,
                customIconSymbol: nil,
                windows: [win6]
            )
        ]

        let discovered: [DiscoveredAppSection] = [
            DiscoveredAppSection(
                id: "ren.onekb.openuu.dockproxy.HOST_A__com.google.antigravity",
                pid: 1001,
                appName: "Antigravity",
                icon: iconAntigravity,
                isRemoteStreamApp: true,
                windows: [
                    DiscoveredWindow(
                        id: 501,
                        pid: 1001,
                        appGroupID: "ren.onekb.openuu.dockproxy.HOST_A__com.google.antigravity",
                        bundleIdentifier: "ren.onekb.openuu.dockproxy.HOST_A__com.google.antigravity",
                        appName: "Antigravity",
                        title: "api-gateway — RouterMiddleware.swift",
                        frame: CGRect(x: 120, y: 60, width: 2369, height: 1305),
                        isMinimized: false,
                        isRemoteStreamWindow: true,
                        axElement: dummyAXElement
                    )
                ]
            ),
            DiscoveredAppSection(
                id: "ren.onekb.openuu.dockproxy.HOST_B__com.google.antigravity",
                pid: 1002,
                appName: "Antigravity",
                icon: iconAntigravity,
                isRemoteStreamApp: true,
                windows: [
                    DiscoveredWindow(
                        id: 502,
                        pid: 1002,
                        appGroupID: "ren.onekb.openuu.dockproxy.HOST_B__com.google.antigravity",
                        bundleIdentifier: "ren.onekb.openuu.dockproxy.HOST_B__com.google.antigravity",
                        appName: "Antigravity",
                        title: "billing-worker — InvoiceScheduler.go",
                        frame: CGRect(x: 160, y: 80, width: 2056, height: 1290),
                        isMinimized: false,
                        isRemoteStreamWindow: true,
                        axElement: dummyAXElement
                    )
                ]
            ),
            DiscoveredAppSection(
                id: "com.jetbrains.intellij",
                pid: 2001,
                appName: "IntelliJ IDEA",
                icon: iconIDEA,
                isRemoteStreamApp: false,
                windows: [
                    DiscoveredWindow(
                        id: 503,
                        pid: 2001,
                        appGroupID: "com.jetbrains.intellij",
                        bundleIdentifier: "com.jetbrains.intellij",
                        appName: "IntelliJ IDEA",
                        title: "order-service — OrderController.kt",
                        frame: CGRect(x: 180, y: 100, width: 1520, height: 940),
                        isMinimized: false,
                        isRemoteStreamWindow: false,
                        axElement: dummyAXElement
                    ),
                    DiscoveredWindow(
                        id: 504,
                        pid: 2001,
                        appGroupID: "com.jetbrains.intellij",
                        bundleIdentifier: "com.jetbrains.intellij",
                        appName: "IntelliJ IDEA",
                        title: "shared-sdk — TokenVerifier.kt",
                        frame: CGRect(x: 220, y: 120, width: 1440, height: 900),
                        isMinimized: false,
                        isRemoteStreamWindow: false,
                        axElement: dummyAXElement
                    )
                ]
            ),
            DiscoveredAppSection(
                id: "com.googlecode.iterm2",
                pid: 3001,
                appName: "iTerm2",
                icon: iconTerminal,
                isRemoteStreamApp: false,
                windows: [
                    DiscoveredWindow(
                        id: 505,
                        pid: 3001,
                        appGroupID: "com.googlecode.iterm2",
                        bundleIdentifier: "com.googlecode.iterm2",
                        appName: "iTerm2",
                        title: "zsh — ~/workspace/order-service",
                        frame: CGRect(x: 240, y: 140, width: 1180, height: 740),
                        isMinimized: false,
                        isRemoteStreamWindow: false,
                        axElement: dummyAXElement
                    )
                ]
            )
        ]

        let rules: [AppAutoCaptureRule] = [
            AppAutoCaptureRule(
                id: "com.jetbrains.intellij",
                bundleIdentifier: "com.jetbrains.intellij",
                appName: "IntelliJ IDEA",
                autoCaptureOnLaunch: true,
                dontAskAgain: true,
                updatedAt: Date()
            ),
            AppAutoCaptureRule(
                id: "com.jetbrains.datagrip",
                bundleIdentifier: "com.jetbrains.datagrip",
                appName: "DataGrip",
                autoCaptureOnLaunch: true,
                dontAskAgain: true,
                updatedAt: Date()
            )
        ]

        return (groups, discovered, [logicalRemoteAG, logicalOrderProject], rules)
    }

    // MARK: - Scene 1: Main Workspace + Aspect-Fitted Remote IDE Viewport

    private static func makeHeroWorkspaceScene() -> some View {
        let data = buildDemoEntities()
        let store = WorkspaceStore(
            previewAppGroups: data.groups,
            previewDiscoveredSections: [],
            previewLogicalGroups: data.logicalDefs,
            previewAutoCaptureRules: data.rules,
            selectedAppGroupID: "group:remote-antigravity",
            activeWindowID: 101,
            isWindowPickerPresented: false,
            overlayTab: .windowPicker,
            statusMessage: "已等比收入：Antigravity - api-gateway"
        )
        store.containerController = retainedStub

        return framedScreenshotCanvas {
            HStack(spacing: 0) {
                SidebarView(store: store)
                    .frame(width: 196, height: windowSize.height)

                VStack(spacing: 0) {
                    TabBarView(store: store)
                        .frame(height: 46)

                    HStack(spacing: 0) {
                        // Aspect-fitted remote stream viewport with top & bottom dark matte bars
                        VStack(spacing: 0) {
                            matteStrip(bottomBorder: true)
                                .frame(height: 36)

                            SyntheticHostedIDEMockView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            matteStrip(bottomBorder: false)
                                .frame(height: 36)
                        }

                        // Right 4pt container rail
                        Rectangle()
                            .fill(Color(nsColor: NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 0.99)))
                            .frame(width: 4)
                            .overlay(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1)
                            }
                    }

                    // Bottom 4pt container rail
                    Rectangle()
                        .fill(Color(nsColor: NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 0.99)))
                        .frame(height: 4)
                        .overlay(alignment: .top) {
                            Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1)
                        }
                }
            }
        }
    }

    private static func matteStrip(bottomBorder: Bool) -> some View {
        Rectangle()
            .fill(Color(nsColor: NSColor(calibratedRed: 0.075, green: 0.082, blue: 0.098, alpha: 0.99)))
            .overlay(alignment: bottomBorder ? .bottom : .top) {
                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 1)
            }
    }

    // MARK: - Scene 2: Window Picker & Remote Stream Detection

    private static func makeWindowPickerScene() -> some View {
        let data = buildDemoEntities()
        let store = WorkspaceStore(
            previewAppGroups: Array(data.groups.suffix(2)),
            previewDiscoveredSections: data.discovered,
            previewLogicalGroups: [data.logicalDefs[1]],
            previewAutoCaptureRules: data.rules,
            selectedAppGroupID: "com.google.Chrome",
            activeWindowID: 301,
            isWindowPickerPresented: true,
            overlayTab: .windowPicker
        )

        return framedScreenshotCanvas {
            HStack(spacing: 0) {
                SidebarView(store: store)
                    .frame(width: 196, height: windowSize.height)

                VStack(spacing: 0) {
                    TabBarView(store: store)
                        .frame(height: 46)
                    ViewportOverlayView(store: store)
                }
            }
        }
    }

    // MARK: - Scene 3A: One-Click Smart Suggestion Builder (From Sample Window)

    private static func makeSmartSuggestionBuilderScene() -> some View {
        let data = buildDemoEntities()
        let sample = WindowMatchCandidate(
            id: 501,
            appName: "Antigravity",
            windowTitle: "api-gateway — RouterMiddleware.swift",
            bundleIdentifier: "ren.onekb.openuu.dockproxy.HOST_A__com.google.antigravity",
            isRemoteStreamWindow: true,
            isAlreadyManaged: false
        )
        let smartDraft = LogicalGroupDefinition(
            name: "Antigravity (远程)",
            iconSymbol: LogicalGroupDefinition.autoIconSymbol,
            isEnabled: true,
            sourceScope: .remoteOnly,
            combinator: .all,
            conditions: [LogicalGroupCondition(field: .appName, op: .equals, pattern: "Antigravity")],
            autoCaptureMatchedWindows: true
        )
        let smartCtx = LogicalGroupEditorContext(
            draft: smartDraft,
            isCreatingNew: true,
            sampleCandidate: sample,
            seedWindowIDs: [501]
        )
        let store = WorkspaceStore(
            previewAppGroups: Array(data.groups.suffix(2)),
            previewDiscoveredSections: data.discovered,
            previewLogicalGroups: [data.logicalDefs[1]],
            previewAutoCaptureRules: data.rules,
            selectedAppGroupID: "com.google.Chrome",
            activeWindowID: 301,
            isWindowPickerPresented: true,
            overlayTab: .logicalGroups,
            editorContext: smartCtx
        )

        return framedScreenshotCanvas {
            HStack(spacing: 0) {
                SidebarView(store: store)
                    .frame(width: 196, height: windowSize.height)

                VStack(spacing: 0) {
                    TabBarView(store: store)
                        .frame(height: 46)
                    ViewportOverlayView(store: store)
                }
            }
        }
    }

    // MARK: - Scene 3B: Direct Rule & Regex Logical Group Editor

    private static func makeRegexLogicalGroupEditorScene() -> some View {
        let data = buildDemoEntities()
        let draft = LogicalGroupDefinition(
            name: "Order 核心服务",
            iconSymbol: "shippingbox.fill",
            isEnabled: true,
            sourceScope: .all,
            combinator: .any,
            conditions: [
                LogicalGroupCondition(field: .appName, op: .startsWith, pattern: "Antigravity"),
                LogicalGroupCondition(field: .windowTitle, op: .regex, pattern: "(order-service|api-gateway)")
            ],
            autoCaptureMatchedWindows: true
        )
        let editorCtx = LogicalGroupEditorContext(
            draft: draft,
            isCreatingNew: true,
            sampleCandidate: nil,
            seedWindowIDs: []
        )

        let store = WorkspaceStore(
            previewAppGroups: Array(data.groups.suffix(2)),
            previewDiscoveredSections: data.discovered,
            previewLogicalGroups: [data.logicalDefs[1]],
            previewAutoCaptureRules: data.rules,
            selectedAppGroupID: "com.google.Chrome",
            activeWindowID: 301,
            isWindowPickerPresented: true,
            overlayTab: .logicalGroups,
            editorContext: editorCtx
        )

        return framedScreenshotCanvas {
            HStack(spacing: 0) {
                SidebarView(store: store)
                    .frame(width: 196, height: windowSize.height)

                VStack(spacing: 0) {
                    TabBarView(store: store)
                        .frame(height: 46)
                    ViewportOverlayView(store: store)
                }
            }
        }
    }

    // MARK: - Backdrop Frame & Offscreen Bitmap Renderer

    private static func framedScreenshotCanvas<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.09, green: 0.11, blue: 0.16),
                    Color(red: 0.05, green: 0.06, blue: 0.09)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            content()
                .frame(width: windowSize.width, height: windowSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.55), radius: 22, x: 0, y: 12)
        }
        .frame(
            width: windowSize.width + canvasPadding * 2,
            height: windowSize.height + canvasPadding * 2
        )
        .environment(\.colorScheme, .dark)
    }

    private static func renderAndSave<V: View>(view: V, to outputURL: URL) {
        let totalSize = CGSize(
            width: windowSize.width + canvasPadding * 2,
            height: windowSize.height + canvasPadding * 2
        )

        let offscreenWindow = NSWindow(
            contentRect: CGRect(origin: .zero, size: totalSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        offscreenWindow.isOpaque = false
        offscreenWindow.backgroundColor = .clear
        offscreenWindow.appearance = NSAppearance(named: .darkAqua)

        let hostingView = NSHostingView(rootView: view)
        hostingView.frame = CGRect(origin: .zero, size: totalSize)
        hostingView.appearance = NSAppearance(named: .darkAqua)
        offscreenWindow.contentView = hostingView

        hostingView.needsLayout = true
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hostingView.layoutSubtreeIfNeeded()

        let scale: Int = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(totalSize.width) * scale,
            pixelsHigh: Int(totalSize.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return
        }
        rep.size = totalSize

        hostingView.cacheDisplay(in: hostingView.bounds, to: rep)
        if let pngData = rep.representation(using: .png, properties: [.compressionFactor: 0.9]) {
            try? pngData.write(to: outputURL, options: .atomic)
        }
        offscreenWindow.orderOut(nil)
    }
}

// MARK: - Synthetic Hosted IDE Viewport Mockup (100% Fictional Code Content)

private struct SyntheticHostedIDEMockView: View {
    private let codeLines: [(Int, String, Color)] = [
        (1, "import Foundation", Color(red: 0.78, green: 0.56, blue: 0.96)),
        (2, "import NetworkCore", Color(red: 0.78, green: 0.56, blue: 0.96)),
        (3, "", .white),
        (4, "/// Routes incoming API gateway requests with zero-copy frame forwarding.", Color.white.opacity(0.45)),
        (5, "public struct RouterMiddleware: Sendable {", Color(red: 0.42, green: 0.76, blue: 0.98)),
        (6, "    private let upstreamPool: ConnectionPool", .white.opacity(0.88)),
        (7, "    private let rateLimiter: TokenBucketLimiter", .white.opacity(0.88)),
        (8, "", .white),
        (9, "    public func handle(_ request: GatewayRequest) async throws -> GatewayResponse {", Color(red: 0.42, green: 0.76, blue: 0.98)),
        (10, "        try await rateLimiter.acquire(key: request.tenantID)", .white.opacity(0.90)),
        (11, "        let traceSpan = Telemetry.beginSpan(\"gateway.forward\")", Color(red: 0.58, green: 0.88, blue: 0.65)),
        (12, "        defer { traceSpan.finish() }", .white.opacity(0.88)),
        (13, "", .white),
        (14, "        let endpoint = try upstreamPool.selectHealthyNode(for: request.route)", .white.opacity(0.90)),
        (15, "        return try await endpoint.forward(request, timeout: .seconds(5))", Color(red: 0.96, green: 0.76, blue: 0.45)),
        (16, "    }", .white.opacity(0.88)),
        (17, "}", .white.opacity(0.88))
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Mock Remote Window Header Bar
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.cyan)
                    Text("api-gateway — RouterMiddleware.swift")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                Text("OpenUU Remote · 1:1 Aspect Locked")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.cyan.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.cyan.opacity(0.14)))
            }
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(Color(red: 0.11, green: 0.13, blue: 0.17))

            Divider().overlay(Color.white.opacity(0.08))

            HStack(spacing: 0) {
                // Left Explorer Tree
                VStack(alignment: .leading, spacing: 7) {
                    Text("EXPLORER")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.40))
                        .padding(.bottom, 2)

                    explorerItem("folder.fill", "Sources/Gateway", tint: .cyan, selected: false)
                    explorerItem("swift", "  RouterMiddleware.swift", tint: .orange, selected: true)
                    explorerItem("swift", "  ConnectionPool.swift", tint: .orange, selected: false)
                    explorerItem("swift", "  TokenBucketLimiter.swift", tint: .orange, selected: false)
                    explorerItem("folder.fill", "Tests/GatewayTests", tint: .cyan, selected: false)
                    explorerItem("checkmark.seal.fill", "  RouterTests.swift", tint: .green, selected: false)
                    explorerItem("doc.text", "Package.swift", tint: .gray, selected: false)
                    Spacer()
                }
                .padding(12)
                .frame(width: 196, alignment: .leading)
                .background(Color(red: 0.095, green: 0.105, blue: 0.135))

                Divider().overlay(Color.white.opacity(0.07))

                // Code Editor + Terminal Split
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(codeLines, id: \.0) { num, code, color in
                            HStack(spacing: 12) {
                                Text("\(num)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.26))
                                    .frame(width: 24, alignment: .trailing)
                                Text(code)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(color)
                                Spacer()
                            }
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(Color(red: 0.08, green: 0.09, blue: 0.12))

                    Divider().overlay(Color.white.opacity(0.08))

                    // Integrated Terminal
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("TERMINAL")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white.opacity(0.55))
                            Text("zsh")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Color.green.opacity(0.85))
                            Spacer()
                        }
                        Text("$ swift test --parallel")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.82))
                        Text("✔ Test Suite 'GatewayTests' passed (18 tests, 0 failures in 0.19s)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Color.green.opacity(0.90))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(height: 82)
                    .background(Color(red: 0.065, green: 0.075, blue: 0.095))
                }
            }
        }
    }

    private func explorerItem(_ icon: String, _ label: String, tint: Color, selected: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(tint.opacity(0.9))
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(selected ? .white : .white.opacity(0.68))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(selected ? Color.accentColor.opacity(0.25) : Color.clear)
        )
    }
}
