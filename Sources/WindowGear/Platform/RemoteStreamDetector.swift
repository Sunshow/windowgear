import CoreGraphics
import Foundation

/// Identifies remote desktop / video-streamed application windows (such as OpenUU Coherence DockProxy windows,
/// OpenUU direct stream windows, UU Remote, Moonlight, Parsec, and macOS Screen Sharing) whose client area renders
/// a fixed-aspect video stream rather than locally reflowing vector text when resized via Accessibility APIs.
enum RemoteStreamDetector {
    static let openUUBundleID = "ren.onekb.openuu"
    static let openUUDockProxyPrefix = "ren.onekb.openuu.dockproxy."

    private static let alwaysStreamBundleIDs: Set<String> = [
        "com.moonlight-stream.moonlight",
        "tv.parsec.www",
        "com.apple.screensharing",
        "com.microsoft.rdc.macos"
    ]

    /// OpenUU spawns per-app Coherence DockProxy bundles with a transient `.g<generation>` suffix, e.g.:
    /// `ren.onekb.openuu.dockproxy.428FBD8D-...__com.google.antigravity.g1`
    /// Stripping the trailing `.g<digits>` keeps app groups and per-app rules stable across reconnects/restarts
    /// while remaining distinct from the local native `com.google.antigravity` bundle ID.
    static func normalizedBundleIdentifier(_ bundleIdentifier: String?) -> String? {
        guard let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        guard lower.hasPrefix(openUUDockProxyPrefix),
              let dotIndex = raw.lastIndex(of: ".") else {
            return raw
        }
        let suffix = raw[raw.index(after: dotIndex)...]
        guard suffix.count >= 2,
              suffix.first == "g" || suffix.first == "G",
              suffix.dropFirst().allSatisfy(\.isNumber) else {
            return raw
        }
        return String(raw[..<dotIndex])
    }

    /// Extracts the underlying remote application bundle identifier from an OpenUU DockProxy bundle ID,
    /// e.g. `ren.onekb.openuu.dockproxy.428FBD8D-...__com.google.antigravity.g1` -> `com.google.antigravity`.
    static func openUURemoteTargetBundleIdentifier(_ bundleIdentifier: String?) -> String? {
        guard let normalized = normalizedBundleIdentifier(bundleIdentifier),
              isOpenUUDockProxy(bundleIdentifier: normalized),
              let sepRange = normalized.range(of: "__") else {
            return nil
        }
        let suffix = String(normalized[sepRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return suffix.isEmpty ? nil : suffix
    }

    static func isOpenUUDockProxy(bundleIdentifier: String?, bundleURL: URL? = nil) -> Bool {
        if let bid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           bid.hasPrefix(openUUDockProxyPrefix) {
            return true
        }
        if let path = bundleURL?.path.lowercased(),
           path.contains("/openuu/dockproxies/") {
            return true
        }
        return false
    }

    /// Returns `true` when the discovered window renders a remote video stream that would deform text/UI
    /// if stretched to an arbitrary container viewport aspect ratio via `kAXSizeAttribute`.
    static func isRemoteStreamWindow(
        bundleIdentifier: String?,
        bundleURL: URL? = nil,
        appName: String,
        windowTitle: String
    ) -> Bool {
        if isOpenUUDockProxy(bundleIdentifier: bundleIdentifier, bundleURL: bundleURL) {
            return true
        }

        guard let bid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !bid.isEmpty else {
            return false
        }

        if alwaysStreamBundleIDs.contains(bid) {
            return true
        }

        let trimmedTitle = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        // Direct stream window hosted inside OpenUU.app (e.g. Full Desktop or non-DockProxy fallback),
        // excluding OpenUU's own local SwiftUI control panel window titled "OpenUU".
        if bid == openUUBundleID {
            if trimmedTitle.isEmpty { return false }
            return trimmedTitle.caseInsensitiveCompare("OpenUU") != .orderedSame
        }

        // NetEase UU Remote (`com.netease.uuremote`): exclude its local launcher panel ("UU远程"), match active stream windows.
        if bid == "com.netease.uuremote" {
            if trimmedTitle.isEmpty { return false }
            if trimmedTitle.caseInsensitiveCompare("UU远程") == .orderedSame ||
               trimmedTitle.caseInsensitiveCompare("UURemote") == .orderedSame {
                return false
            }
            return true
        }

        return false
    }

    /// Computes a safe positive aspect ratio (`width / height`) from a window size, falling back to `16:10`.
    static func validAspectRatio(for size: CGSize, fallback: CGFloat = 1.6) -> CGFloat {
        guard size.width > 10, size.height > 10 else {
            return fallback
        }
        let ratio = size.width / size.height
        guard ratio.isFinite, ratio >= 0.2, ratio <= 6.0 else {
            return fallback
        }
        return ratio
    }
}
