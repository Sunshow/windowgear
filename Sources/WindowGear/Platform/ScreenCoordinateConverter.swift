import AppKit

enum ScreenCoordinateConverter {
    struct ScreenPair: Sendable {
        let frame: CGRect
        let visibleFrame: CGRect
    }

    private struct DisplayMetricsSnapshot: Sendable {
        let primaryHeight: CGFloat
        let appKitScreens: [ScreenPair]
        let quartzFrames: [CGRect]
        let quartzVisibleFrames: [CGRect]
    }

    private final class DisplayMetricsCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: DisplayMetricsSnapshot?
        private var didInstallObserver = false

        func snapshot() -> DisplayMetricsSnapshot {
            lock.lock()
            if let existing = cached {
                lock.unlock()
                return existing
            }
            let needsObserver = !didInstallObserver
            didInstallObserver = true
            lock.unlock()

            if needsObserver {
                NotificationCenter.default.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification,
                    object: nil,
                    queue: nil
                ) { [weak self] _ in
                    self?.invalidate()
                }
            }

            return refresh()
        }

        func invalidate() {
            lock.lock()
            cached = nil
            lock.unlock()
        }

        @discardableResult
        func refresh() -> DisplayMetricsSnapshot {
            let built: DisplayMetricsSnapshot
            if Thread.isMainThread {
                built = Self.captureFromNSScreen()
            } else {
                built = DispatchQueue.main.sync {
                    Self.captureFromNSScreen()
                }
            }
            lock.lock()
            cached = built
            lock.unlock()
            return built
        }

        private static func captureFromNSScreen() -> DisplayMetricsSnapshot {
            let screens = NSScreen.screens
            let primaryH = screens.first?.frame.height ?? 900
            guard !screens.isEmpty else {
                let fallbackFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
                let fallbackVisibleAppKit = CGRect(x: 0, y: 0, width: 1440, height: 875)
                let fallbackVisibleQuartz = CGRect(x: 0, y: 25, width: 1440, height: 875)
                return DisplayMetricsSnapshot(
                    primaryHeight: primaryH,
                    appKitScreens: [ScreenPair(frame: fallbackFrame, visibleFrame: fallbackVisibleAppKit)],
                    quartzFrames: [fallbackFrame],
                    quartzVisibleFrames: [fallbackVisibleQuartz]
                )
            }

            var pairs: [ScreenPair] = []
            var qFrames: [CGRect] = []
            var qVisibles: [CGRect] = []
            pairs.reserveCapacity(screens.count)
            qFrames.reserveCapacity(screens.count)
            qVisibles.reserveCapacity(screens.count)

            for screen in screens {
                let f = screen.frame
                let vf = screen.visibleFrame
                pairs.append(ScreenPair(frame: f, visibleFrame: vf))
                qFrames.append(CGRect(x: f.origin.x, y: primaryH - f.maxY, width: f.width, height: f.height))
                qVisibles.append(CGRect(x: vf.origin.x, y: primaryH - vf.maxY, width: vf.width, height: vf.height))
            }

            return DisplayMetricsSnapshot(
                primaryHeight: primaryH,
                appKitScreens: pairs,
                quartzFrames: qFrames,
                quartzVisibleFrames: qVisibles
            )
        }
    }

    private static let metricsCache = DisplayMetricsCache()

    /// Explicitly resample display metrics outside the gesture path.
    static func refreshCachedScreens() {
        _ = metricsCache.refresh()
    }

    /// Cached AppKit display frame + visibleFrame pairs (avoids SkyLight IPC on every mouse-dragged tick).
    static func appKitScreenFramesAndVisibleFrames() -> [ScreenPair] {
        metricsCache.snapshot().appKitScreens
    }

    /// Height of the primary zero-origin screen (NSScreen.screens[0]), which anchors Quartz <-> AppKit Y-flip.
    static var primaryScreenHeight: CGFloat {
        metricsCache.snapshot().primaryHeight
    }

    /// Converts an AppKit screen rect (bottom-left origin) into Quartz / Accessibility coordinates (top-left origin).
    static func appKitToQuartz(_ rect: CGRect) -> CGRect {
        let primaryH = primaryScreenHeight
        return CGRect(
            x: rect.origin.x,
            y: primaryH - rect.maxY,
            width: rect.size.width,
            height: rect.size.height
        )
    }

    /// Converts a Quartz / Accessibility rect (top-left origin) into AppKit screen coordinates (bottom-left origin).
    static func quartzToAppKit(_ rect: CGRect) -> CGRect {
        let primaryH = primaryScreenHeight
        return CGRect(
            x: rect.origin.x,
            y: primaryH - rect.origin.y - rect.size.height,
            width: rect.size.width,
            height: rect.size.height
        )
    }

    /// Returns all active display bounds in Quartz coordinates.
    static func allScreensInQuartz() -> [CGRect] {
        metricsCache.snapshot().quartzFrames
    }

    /// Returns visible (Dock & Menu Bar excluded) display bounds in Quartz coordinates.
    static func allVisibleScreensInQuartz() -> [CGRect] {
        metricsCache.snapshot().quartzVisibleFrames
    }

    /// Returns true only when `quartzRect` is close enough to a display boundary that macOS WindowServer
    /// might clamp `kAXPositionAttribute` (top menu bar, bottom screen edge, or nearly off all screens horizontally).
    /// Interior positions need no further adjustment during dragging.
    static func mightHitWindowServerPositionClamp(_ quartzRect: CGRect) -> Bool {
        let visibleScreens = allVisibleScreensInQuartz()
        guard !visibleScreens.isEmpty else { return false }

        let topStrip = CGRect(
            x: quartzRect.origin.x,
            y: quartzRect.origin.y,
            width: max(1, quartzRect.width),
            height: 28
        )
        let requiredHorizontalOverlap = min(120, max(48, quartzRect.width * 0.35))

        for visible in visibleScreens {
            let safeZone = CGRect(
                x: visible.origin.x,
                y: visible.origin.y + 2,
                width: visible.width,
                height: max(1, visible.height - 30)
            )
            let inter = topStrip.intersection(safeZone)
            if !inter.isNull && inter.width >= requiredHorizontalOverlap && inter.height >= 24 {
                return false
            }
        }
        return true
    }

    /// The cursor can remain on the sidebar while the entire host moves off the
    /// right or bottom edge. Keep part of its title bar on the nearest display.
    static func constrainedHostedOrigin(_ frame: CGRect) -> CGPoint {
        guard mightHitWindowServerPositionClamp(frame) else { return frame.origin }
        var best = frame.origin
        var distance = CGFloat.infinity
        for screen in allVisibleScreensInQuartz() {
            let visibleWidth = min(64, frame.width, screen.width)
            let x = min(screen.maxX - visibleWidth, max(screen.minX + visibleWidth - frame.width, frame.minX))
            let y = min(screen.maxY - min(48, frame.height), max(screen.minY, frame.minY))
            let delta = hypot(x - frame.minX, y - frame.minY)
            if delta < distance {
                distance = delta
                best = CGPoint(x: x, y: y)
            }
        }
        return best
    }

    /// Pareto-maximal bottom-right corner across all displays (maximizing maxX + maxY).
    /// Leaving 1x1 pt inside this corner hides inactive windows instantaneously with 0 overlap on any adjacent display.
    static func safeParkingOrigin() -> CGPoint {
        let screens = allScreensInQuartz()
        let targetScreen = screens.max { ($0.maxX + $0.maxY) < ($1.maxX + $1.maxY) }
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: targetScreen.maxX - 1, y: targetScreen.maxY - 1)
    }

    /// Total visible area (in square points) of a Quartz rect across all connected displays.
    static func totalVisibleArea(of quartzRect: CGRect) -> CGFloat {
        allScreensInQuartz().reduce(0) { sum, screenRect in
            let intersection = quartzRect.intersection(screenRect)
            if intersection.isNull || intersection.isEmpty {
                return sum
            }
            return sum + (intersection.width * intersection.height)
        }
    }

    /// Detects whether a window is parked at a 1px corner or stranded mostly off-screen.
    static func isEffectivelyOffScreen(_ quartzRect: CGRect) -> Bool {
        totalVisibleArea(of: quartzRect) < 900
    }

    /// Ensures a restored window frame lands visibly on a currently connected display.
    static func clampToVisibleScreen(_ quartzRect: CGRect) -> CGRect {
        let visibleScreens = allVisibleScreensInQuartz()
        guard let fallbackScreen = visibleScreens.first else {
            return quartzRect
        }

        // If at least a 60x60 region is visible on screen, keep the user's exact original frame.
        if totalVisibleArea(of: quartzRect) >= 3600 {
            return quartzRect
        }

        let width = min(max(quartzRect.width, 480), fallbackScreen.width - 40)
        let height = min(max(quartzRect.height, 360), fallbackScreen.height - 40)
        let x = fallbackScreen.midX - width / 2
        let y = fallbackScreen.midY - height / 2
        return CGRect(x: round(x), y: round(y), width: round(width), height: round(height))
    }

    /// Computes a centered sub-rectangle inside `viewport` that preserves `aspectRatio` (`width / height`),
    /// preventing non-uniform pixel stretching for video-streamed remote windows (e.g. OpenUU).
    static func aspectFitRect(in viewport: CGRect, aspectRatio: CGFloat) -> CGRect {
        guard viewport.width > 1,
              viewport.height > 1,
              aspectRatio.isFinite,
              aspectRatio >= 0.1,
              aspectRatio <= 10.0 else {
            return viewport
        }

        let viewportAspect = viewport.width / viewport.height
        // Within ~0.4% (sub-3px on a typical window), fill the viewport directly with zero matte border.
        if abs(viewportAspect - aspectRatio) / max(aspectRatio, 0.1) <= 0.004 {
            return viewport
        }

        if viewportAspect > aspectRatio {
            // Viewport is wider than target aspect -> pillarbox left & right
            let fittedHeight = round(viewport.height)
            let fittedWidth = min(viewport.width, max(100, round(fittedHeight * aspectRatio)))
            let offsetX = round((viewport.width - fittedWidth) / 2.0)
            return CGRect(
                x: round(viewport.origin.x) + offsetX,
                y: round(viewport.origin.y),
                width: fittedWidth,
                height: fittedHeight
            )
        } else {
            // Viewport is taller than target aspect -> letterbox top & bottom
            let fittedWidth = round(viewport.width)
            let fittedHeight = min(viewport.height, max(100, round(fittedWidth / aspectRatio)))
            let offsetY = round((viewport.height - fittedHeight) / 2.0)
            return CGRect(
                x: round(viewport.origin.x),
                y: round(viewport.origin.y) + offsetY,
                width: fittedWidth,
                height: fittedHeight
            )
        }
    }

    /// Computes a new full viewport Quartz rect snapped to `aspectRatio` while keeping the top-left Quartz anchor
    /// stable (so the container's top bar does not jump away from the cursor) and respecting display bounds.
    static func snappedViewportRect(
        for currentViewport: CGRect,
        aspectRatio: CGFloat,
        minViewportSize: CGSize,
        maxViewportSize: CGSize? = nil
    ) -> CGRect {
        guard currentViewport.width > 1,
              currentViewport.height > 1,
              aspectRatio.isFinite,
              aspectRatio >= 0.1,
              aspectRatio <= 10.0 else {
            return currentViewport
        }

        let minW = max(160, minViewportSize.width)
        let minH = max(120, minViewportSize.height)
        let maxW = max(minW, maxViewportSize?.width ?? 10_000)
        let maxH = max(minH, maxViewportSize?.height ?? 10_000)

        var targetW = min(max(round(currentViewport.width), minW), maxW)
        var targetH = round(targetW / aspectRatio)

        if targetH < minH {
            targetH = minH
            targetW = min(maxW, max(minW, round(targetH * aspectRatio)))
        }
        if targetH > maxH {
            targetH = maxH
            targetW = min(maxW, max(minW, round(targetH * aspectRatio)))
        }
        if targetW > maxW {
            targetW = maxW
            targetH = min(maxH, max(minH, round(targetW / aspectRatio)))
        }

        return CGRect(
            x: round(currentViewport.origin.x),
            y: round(currentViewport.origin.y),
            width: targetW,
            height: targetH
        )
    }
}
