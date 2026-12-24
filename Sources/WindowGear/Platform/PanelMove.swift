import AppKit
import Darwin

/// During tracking AppKit can queue hundreds of old frame transactions. Move
/// only our own panel to the position the host has reached in WindowServer.
/// AppKit gets the final frame once when tracking ends.
struct PanelMove: Sendable {
    let visibleOrigin: @Sendable (CGWindowID) -> CGPoint?
    let positionPanel: @MainActor @Sendable (CGRect) -> Bool

    /// AX acknowledges a position before it reaches the screen. Limit the
    /// number of outstanding moves to one, keeping only the newest pointer
    /// sample in WindowInteraction. This wait runs on the per-window AX queue.
    func waitForOrigin(_ origin: CGPoint, of id: CGWindowID, gesture: WindowInteraction) {
        let deadline = DispatchTime.now() + 0.12
        // A mouse-up still needs to finish the in-flight display transition
        // before submitting the last position. A new gesture cancels it.
        while gesture.isCurrent && DispatchTime.now() < deadline {
            guard let point = visibleOrigin(id) else { return }
            if abs(point.x - origin.x) <= 1 && abs(point.y - origin.y) <= 1 { return }
            usleep(2_000)
        }
    }
}

extension PanelMove {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Bounds = @convention(c) (Int32, CGWindowID, UnsafeMutablePointer<CGRect>) -> CGError
    private typealias Move = @convention(c) (Int32, CGWindowID, UnsafePointer<CGPoint>) -> CGError

    private static let api: (connection: Connection, bounds: Bounds, move: Move)? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connection = dlsym(library, "SLSMainConnectionID"),
              let bounds = dlsym(library, "SLSGetWindowBounds"),
              let move = dlsym(library, "SLSMoveWindow") else { return nil }
        return (unsafeBitCast(connection, to: Connection.self),
                unsafeBitCast(bounds, to: Bounds.self),
                unsafeBitCast(move, to: Move.self))
    }()

    @MainActor
    init?(panel: NSWindow) {
        guard let api = Self.api, panel.isVisible, panel.childWindows?.isEmpty != false,
              let id = CGWindowID(exactly: panel.windowNumber), id != 0 else { return nil }
        let connection = api.connection()
        self.init(visibleOrigin: { hostID in
            var bounds = CGRect.zero
            guard api.bounds(connection, hostID, &bounds) == .success else { return nil }
            return bounds.origin
        }, positionPanel: { [weak panel] frame in
            guard panel?.windowNumber == Int(id) else { return false }
            var origin = ScreenCoordinateConverter.appKitToQuartz(frame).origin
            return api.move(connection, id, &origin) == .success
        })
    }
}
