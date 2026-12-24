import AppKit
import ApplicationServices

struct ManagedWindow: Identifiable, Equatable, @unchecked Sendable {
    let id: CGWindowID
    let pid: pid_t
    /// Immutable native per-application group ID (used when falling back from a logical/manual group).
    let defaultAppGroupID: String
    /// Effective sidebar group ID currently owning this window (single-ownership: manual pin > logical rule > defaultAppGroupID).
    var appGroupID: String
    let bundleIdentifier: String?
    let appName: String
    var title: String
    var originalFrame: CGRect
    var isRemoteStreamWindow: Bool
    var isAspectRatioLocked: Bool
    var preferredAspectRatio: CGFloat
    let axElement: AXUIElement
    let capturedAt: Date

    func hostedFrame(in viewport: CGRect) -> CGRect {
        isAspectRatioLocked
            ? ScreenCoordinateConverter.aspectFitRect(in: viewport, aspectRatio: preferredAspectRatio)
            : viewport
    }

    static func == (lhs: ManagedWindow, rhs: ManagedWindow) -> Bool {
        lhs.id == rhs.id &&
        lhs.appGroupID == rhs.appGroupID &&
        lhs.title == rhs.title &&
        lhs.originalFrame == rhs.originalFrame &&
        lhs.isRemoteStreamWindow == rhs.isRemoteStreamWindow &&
        lhs.isAspectRatioLocked == rhs.isAspectRatioLocked &&
        abs(lhs.preferredAspectRatio - rhs.preferredAspectRatio) < 0.0001
    }
}

struct AppGroup: Identifiable, @unchecked Sendable {
    let id: String
    var pid: pid_t
    var bundleIdentifier: String?
    var appName: String
    var icon: NSImage
    var isRemoteStreamApp: Bool
    var isLogicalGroup: Bool = false
    /// Optional SF Symbol name when `isLogicalGroup == true` and the group uses a custom symbol instead of `"auto"`.
    var customIconSymbol: String? = nil
    var windows: [ManagedWindow]
}

struct DiscoveredWindow: Identifiable, @unchecked Sendable {
    let id: CGWindowID
    let pid: pid_t
    let appGroupID: String
    let bundleIdentifier: String?
    let appName: String
    let title: String
    let frame: CGRect
    let isMinimized: Bool
    let isRemoteStreamWindow: Bool
    let axElement: AXUIElement
}

struct DiscoveredAppSection: Identifiable, @unchecked Sendable {
    let id: String
    let pid: pid_t
    let appName: String
    let icon: NSImage
    let isRemoteStreamApp: Bool
    let windows: [DiscoveredWindow]
}

struct PersistedManagedWindowRecord: Codable, Sendable {
    let windowID: UInt32
    let pid: Int32
    let bundleIdentifier: String?
    let appName: String
    let title: String
    let originalX: Double
    let originalY: Double
    let originalWidth: Double
    let originalHeight: Double

    var originalFrame: CGRect {
        CGRect(x: originalX, y: originalY, width: originalWidth, height: originalHeight)
    }

    init(from window: ManagedWindow) {
        self.windowID = window.id
        self.pid = window.pid
        self.bundleIdentifier = window.bundleIdentifier
        self.appName = window.appName
        self.title = window.title
        self.originalX = window.originalFrame.origin.x
        self.originalY = window.originalFrame.origin.y
        self.originalWidth = window.originalFrame.size.width
        self.originalHeight = window.originalFrame.size.height
    }
}
