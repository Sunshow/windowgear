import AppKit
import Combine
import Foundation

struct AppAutoCaptureRule: Codable, Identifiable, Equatable, Sendable {
    /// Stable per-app key: normalized bundleIdentifier when available (e.g. "com.google.Chrome"), else normalized "app:<appName>".
    let id: String
    var bundleIdentifier: String?
    var appName: String
    var autoCaptureOnLaunch: Bool
    var dontAskAgain: Bool
    /// Optional explicit user override for preserving original window aspect ratio (`nil` = automatic detection).
    var aspectRatioLockOverride: Bool? = nil
    var updatedAt: Date
}

struct AutoCaptureConfigFile: Codable, Sendable {
    var alsoAutoCaptureNewWindowsWhileRunning: Bool = false
    var rules: [AppAutoCaptureRule] = []
}

struct PendingAutoCapturePrompt: Equatable {
    let ruleKey: String
    let bundleIdentifier: String?
    let appGroupID: String
    let appName: String
    let icon: NSImage

    static func == (lhs: PendingAutoCapturePrompt, rhs: PendingAutoCapturePrompt) -> Bool {
        lhs.ruleKey == rhs.ruleKey
    }
}

@MainActor
final class AutoCaptureRuleStore: ObservableObject {
    @Published private(set) var rules: [AppAutoCaptureRule] = []
    @Published var alsoAutoCaptureNewWindowsWhileRunning: Bool = false {
        didSet {
            guard oldValue != alsoAutoCaptureNewWindowsWhileRunning else { return }
            persist()
        }
    }

    private let isInMemoryPreview: Bool

    private static var configFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("WindowGear", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("auto_capture_rules.json")
    }

    init() {
        self.isInMemoryPreview = false
        load()
    }

    init(previewRules: [AppAutoCaptureRule], alsoAutoCaptureNewWindowsWhileRunning: Bool = true) {
        self.isInMemoryPreview = true
        self.rules = previewRules
        self.alsoAutoCaptureNewWindowsWhileRunning = alsoAutoCaptureNewWindowsWhileRunning
        sortRules()
    }

    nonisolated static func makeRuleKey(bundleIdentifier: String?, appName: String) -> String {
        if let bundleID = RemoteStreamDetector.normalizedBundleIdentifier(bundleIdentifier),
           !bundleID.isEmpty {
            return bundleID
        }
        return "app:\(appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    func rule(forBundleIdentifier bundleIdentifier: String?, appName: String) -> AppAutoCaptureRule? {
        let key = Self.makeRuleKey(bundleIdentifier: bundleIdentifier, appName: appName)
        return rules.first { $0.id == key }
    }

    func isAutoCaptureEnabled(bundleIdentifier: String?, appName: String) -> Bool {
        rule(forBundleIdentifier: bundleIdentifier, appName: appName)?.autoCaptureOnLaunch == true
    }

    func shouldPromptOnManualCapture(bundleIdentifier: String?, appName: String) -> Bool {
        guard let existing = rule(forBundleIdentifier: bundleIdentifier, appName: appName) else {
            return true
        }
        return !existing.autoCaptureOnLaunch && !existing.dontAskAgain
    }

    func effectiveAspectRatioLock(
        bundleIdentifier: String?,
        appName: String,
        defaultLocked: Bool
    ) -> Bool {
        if let override = rule(forBundleIdentifier: bundleIdentifier, appName: appName)?.aspectRatioLockOverride {
            return override
        }
        return defaultLocked
    }

    func setAspectRatioLockOverride(
        _ locked: Bool?,
        bundleIdentifier: String?,
        appName: String
    ) {
        let normalizedBundle = RemoteStreamDetector.normalizedBundleIdentifier(bundleIdentifier)
        let key = Self.makeRuleKey(bundleIdentifier: normalizedBundle, appName: appName)
        if let idx = rules.firstIndex(where: { $0.id == key }) {
            rules[idx].aspectRatioLockOverride = locked
            if !appName.isEmpty {
                rules[idx].appName = appName
            }
            if let normalizedBundle, !normalizedBundle.isEmpty {
                rules[idx].bundleIdentifier = normalizedBundle
            }
            rules[idx].updatedAt = Date()
        } else if locked != nil {
            let newRule = AppAutoCaptureRule(
                id: key,
                bundleIdentifier: normalizedBundle,
                appName: appName,
                autoCaptureOnLaunch: false,
                dontAskAgain: false,
                aspectRatioLockOverride: locked,
                updatedAt: Date()
            )
            rules.append(newRule)
        }
        sortRules()
        persist()
    }

    var hasAnyEnabledAutoCaptureRules: Bool {
        rules.contains { $0.autoCaptureOnLaunch }
    }

    func setAutoCapture(
        enabled: Bool,
        dontAskAgain: Bool? = nil,
        bundleIdentifier: String?,
        appName: String
    ) {
        let normalizedBundle = RemoteStreamDetector.normalizedBundleIdentifier(bundleIdentifier)
        let key = Self.makeRuleKey(bundleIdentifier: normalizedBundle, appName: appName)
        if let idx = rules.firstIndex(where: { $0.id == key }) {
            rules[idx].autoCaptureOnLaunch = enabled
            if let dontAsk = dontAskAgain {
                rules[idx].dontAskAgain = dontAsk
            }
            if !appName.isEmpty {
                rules[idx].appName = appName
            }
            if let normalizedBundle, !normalizedBundle.isEmpty {
                rules[idx].bundleIdentifier = normalizedBundle
            }
            rules[idx].updatedAt = Date()
        } else {
            let newRule = AppAutoCaptureRule(
                id: key,
                bundleIdentifier: normalizedBundle,
                appName: appName,
                autoCaptureOnLaunch: enabled,
                dontAskAgain: dontAskAgain ?? false,
                updatedAt: Date()
            )
            rules.append(newRule)
        }
        sortRules()
        persist()
    }

    func setDontAskAgain(
        _ dontAsk: Bool,
        bundleIdentifier: String?,
        appName: String
    ) {
        let normalizedBundle = RemoteStreamDetector.normalizedBundleIdentifier(bundleIdentifier)
        let key = Self.makeRuleKey(bundleIdentifier: normalizedBundle, appName: appName)
        if let idx = rules.firstIndex(where: { $0.id == key }) {
            rules[idx].dontAskAgain = dontAsk
            rules[idx].updatedAt = Date()
        } else {
            let newRule = AppAutoCaptureRule(
                id: key,
                bundleIdentifier: normalizedBundle,
                appName: appName,
                autoCaptureOnLaunch: false,
                dontAskAgain: dontAsk,
                updatedAt: Date()
            )
            rules.append(newRule)
        }
        sortRules()
        persist()
    }

    func removeRule(id: String) {
        rules.removeAll { $0.id == id }
        persist()
    }

    private func sortRules() {
        rules.sort { lhs, rhs in
            if lhs.autoCaptureOnLaunch != rhs.autoCaptureOnLaunch {
                return lhs.autoCaptureOnLaunch && !rhs.autoCaptureOnLaunch
            }
            return lhs.appName.localizedCaseInsensitiveCompare(rhs.appName) == .orderedAscending
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.configFileURL),
              let decoded = try? JSONDecoder().decode(AutoCaptureConfigFile.self, from: data) else {
            return
        }
        self.alsoAutoCaptureNewWindowsWhileRunning = decoded.alsoAutoCaptureNewWindowsWhileRunning
        self.rules = decoded.rules
        sortRules()
    }

    private func persist() {
        guard !isInMemoryPreview else { return }
        let payload = AutoCaptureConfigFile(
            alsoAutoCaptureNewWindowsWhileRunning: alsoAutoCaptureNewWindowsWhileRunning,
            rules: rules
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: Self.configFileURL, options: .atomic)
    }
}
