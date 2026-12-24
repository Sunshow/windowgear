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

    static func saveSnapshot(_ windows: [ManagedWindow], preserving pending: [PersistedManagedWindowRecord]) {
        saveRecords(pending + windows.map(PersistedManagedWindowRecord.init(from:)))
    }

    private static func saveRecords(_ records: [PersistedManagedWindowRecord]) {
        if records.isEmpty {
            clearSnapshot()
            return
        }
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
        guard rescueAllOffScreen || !persistedRecords.isEmpty else { return 0 }
        var byWindowID: [CGWindowID: PersistedManagedWindowRecord] = [:]
        for record in persistedRecords {
            byWindowID[record.windowID] = record
        }

        let sections = AccessibilityBridge.discoverWindows(
            excludingPIDs: [selfPID],
            limitingToPIDs: rescueAllOffScreen ? nil : Set(persistedRecords.map(\.pid))
        )
        var rescuedCount = 0

        for section in sections {
            for win in section.windows {
                if let record = byWindowID[win.id], record.pid == win.pid,
                   record.bundleIdentifier == win.bundleIdentifier {
                    let safeRect = ScreenCoordinateConverter.clampToVisibleScreen(record.originalFrame)
                    if AccessibilityBridge.restoreFrame(win.axElement, frame: safeRect) {
                        byWindowID.removeValue(forKey: win.id)
                        rescuedCount += 1
                    }
                } else if rescueAllOffScreen && ScreenCoordinateConverter.isEffectivelyOffScreen(win.frame) {
                    let safeRect = ScreenCoordinateConverter.clampToVisibleScreen(win.frame)
                    if AccessibilityBridge.restoreFrame(win.axElement, frame: safeRect) {
                        rescuedCount += 1
                    }
                }
            }
        }

        if !rescueAllOffScreen {
            saveRecords(byWindowID.values.filter { NSRunningApplication(processIdentifier: $0.pid) != nil })
        }
        return rescuedCount
    }
}
