import AppKit
import Foundation

enum RecoveryStore {
    private static var recoveryFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("WindowGear", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("managed_windows_recovery.json")
    }

    static func saveSnapshot(_ windows: [ManagedWindow]) {
        if windows.isEmpty {
            clearSnapshot()
            return
        }
        let records = windows.map { PersistedManagedWindowRecord(from: $0) }
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: recoveryFileURL, options: .atomic)
    }

    static func loadSnapshot() -> [PersistedManagedWindowRecord] {
        guard let data = try? Data(contentsOf: recoveryFileURL),
              let records = try? JSONDecoder().decode([PersistedManagedWindowRecord].self, from: data) else {
            return []
        }
        return records
    }

    static func clearSnapshot() {
        try? FileManager.default.removeItem(at: recoveryFileURL)
    }

    /// Restores any windows left parked off-screen from a previous crash/force-quit,
    /// and can also be invoked manually as an emergency rescue for all off-screen windows.
    @discardableResult
    static func rescueStrandedWindows(selfPID: pid_t, rescueAllOffScreen: Bool = false) -> Int {
        guard AccessibilityBridge.isTrusted(prompt: false) else { return 0 }

        let persistedRecords = loadSnapshot()
        var byWindowID: [CGWindowID: PersistedManagedWindowRecord] = [:]
        for record in persistedRecords {
            byWindowID[record.windowID] = record
        }

        let sections = AccessibilityBridge.discoverWindows(excludingPIDs: [selfPID])
        var rescuedCount = 0

        for section in sections {
            for win in section.windows {
                if let record = byWindowID[win.id] {
                    let safeRect = ScreenCoordinateConverter.clampToVisibleScreen(record.originalFrame)
                    AccessibilityBridge.setFrame(win.axElement, frame: safeRect)
                    rescuedCount += 1
                } else if rescueAllOffScreen || (!persistedRecords.isEmpty && ScreenCoordinateConverter.isEffectivelyOffScreen(win.frame)) {
                    if ScreenCoordinateConverter.isEffectivelyOffScreen(win.frame) {
                        let safeRect = ScreenCoordinateConverter.clampToVisibleScreen(win.frame)
                        AccessibilityBridge.setFrame(win.axElement, frame: safeRect)
                        rescuedCount += 1
                    }
                }
            }
        }

        if !rescueAllOffScreen {
            clearSnapshot()
        }
        return rescuedCount
    }
}
