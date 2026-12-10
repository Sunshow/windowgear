import AppKit
import Combine
import Foundation

enum LogicalGroupSourceScope: String, Codable, CaseIterable, Sendable {
    case all
    case remoteOnly
    case localOnly

    var displayName: String {
        switch self {
        case .all:
            return "全部（本机 + 远程）"
        case .remoteOnly:
            return "仅远程串流"
        case .localOnly:
            return "仅本机原生"
        }
    }
}

enum LogicalGroupMatchField: String, Codable, CaseIterable, Sendable {
    case appName
    case windowTitle
    case bundleIdentifier

    var displayName: String {
        switch self {
        case .appName:
            return "应用名称"
        case .windowTitle:
            return "窗口标题"
        case .bundleIdentifier:
            return "Bundle ID"
        }
    }

    var placeholder: String {
        switch self {
        case .appName:
            return "例如：Antigravity 或 ^Antigravity"
        case .windowTitle:
            return "例如：seller 或 ^\\[PROD\\]"
        case .bundleIdentifier:
            return "例如：com.google.antigravity"
        }
    }
}

enum LogicalGroupMatchOperator: String, Codable, CaseIterable, Sendable {
    case startsWith
    case contains
    case endsWith
    case equals
    case regex

    var displayName: String {
        switch self {
        case .startsWith:
            return "开头是"
        case .contains:
            return "包含"
        case .endsWith:
            return "结尾是"
        case .equals:
            return "完全等于"
        case .regex:
            return "正则表达式"
        }
    }
}

enum LogicalGroupRuleCombinator: String, Codable, CaseIterable, Sendable {
    case all
    case any

    var displayName: String {
        switch self {
        case .all:
            return "满足全部条件 (AND)"
        case .any:
            return "满足任一条件 (OR)"
        }
    }
}

struct LogicalGroupCondition: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var field: LogicalGroupMatchField
    var op: LogicalGroupMatchOperator
    var pattern: String
    var caseSensitive: Bool = false

    var isMeaningful: Bool {
        !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var regexValidationError: String? {
        guard op == .regex else { return nil }
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            _ = try NSRegularExpression(pattern: trimmed)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func matches(
        appName: String,
        windowTitle: String,
        bundleIdentifier: String?
    ) -> Bool {
        let trimmedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPattern.isEmpty else { return false }

        let rawCandidate: String
        switch field {
        case .appName:
            rawCandidate = appName
        case .windowTitle:
            rawCandidate = windowTitle
        case .bundleIdentifier:
            rawCandidate = bundleIdentifier ?? ""
        }

        switch op {
        case .startsWith:
            if caseSensitive {
                return rawCandidate.hasPrefix(trimmedPattern)
            }
            return rawCandidate.lowercased().hasPrefix(trimmedPattern.lowercased())

        case .contains:
            if caseSensitive {
                return rawCandidate.contains(trimmedPattern)
            }
            return rawCandidate.localizedCaseInsensitiveContains(trimmedPattern)

        case .endsWith:
            if caseSensitive {
                return rawCandidate.hasSuffix(trimmedPattern)
            }
            return rawCandidate.lowercased().hasSuffix(trimmedPattern.lowercased())

        case .equals:
            if caseSensitive {
                return rawCandidate == trimmedPattern
            }
            return rawCandidate.caseInsensitiveCompare(trimmedPattern) == .orderedSame

        case .regex:
            let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
            guard let regex = try? NSRegularExpression(pattern: trimmedPattern, options: options) else {
                return false
            }
            let range = NSRange(rawCandidate.startIndex..<rawCandidate.endIndex, in: rawCandidate)
            return regex.firstMatch(in: rawCandidate, options: [], range: range) != nil
        }
    }

    var summaryText: String {
        "\(field.displayName) \(op.displayName) \"\(pattern)\""
    }
}

struct LogicalGroupDefinition: Codable, Identifiable, Equatable, Sendable {
    static let groupIDPrefix = "group:"
    static let autoIconSymbol = "auto"

    static let presetIconSymbols: [String] = [
        "auto",
        "folder.fill",
        "square.stack.3d.up.fill",
        "sparkles",
        "desktopcomputer",
        "terminal.fill",
        "shippingbox.fill",
        "hammer.fill",
        "globe",
        "cpu.fill"
    ]

    let id: String
    var name: String
    var iconSymbol: String
    var isEnabled: Bool
    var sourceScope: LogicalGroupSourceScope
    var combinator: LogicalGroupRuleCombinator
    var conditions: [LogicalGroupCondition]
    var autoCaptureMatchedWindows: Bool
    var createdAt: Date
    var updatedAt: Date

    init(
        id: String = "\(Self.groupIDPrefix)\(UUID().uuidString)",
        name: String,
        iconSymbol: String = Self.autoIconSymbol,
        isEnabled: Bool = true,
        sourceScope: LogicalGroupSourceScope = .all,
        combinator: LogicalGroupRuleCombinator = .all,
        conditions: [LogicalGroupCondition] = [],
        autoCaptureMatchedWindows: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.iconSymbol = iconSymbol
        self.isEnabled = isEnabled
        self.sourceScope = sourceScope
        self.combinator = combinator
        self.conditions = conditions
        self.autoCaptureMatchedWindows = autoCaptureMatchedWindows
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var validConditions: [LogicalGroupCondition] {
        conditions.filter(\.isMeaningful)
    }

    /// Pure free/manual group when no automatic matching conditions are configured.
    var isManualOnlyGroup: Bool {
        validConditions.isEmpty
    }

    func matches(
        appName: String,
        windowTitle: String,
        bundleIdentifier: String?,
        isRemoteStream: Bool
    ) -> Bool {
        guard isEnabled else { return false }

        switch sourceScope {
        case .all:
            break
        case .remoteOnly:
            guard isRemoteStream else { return false }
        case .localOnly:
            guard !isRemoteStream else { return false }
        }

        let activeConditions = validConditions
        guard !activeConditions.isEmpty else {
            return false
        }

        switch combinator {
        case .all:
            return activeConditions.allSatisfy {
                $0.matches(appName: appName, windowTitle: windowTitle, bundleIdentifier: bundleIdentifier)
            }
        case .any:
            return activeConditions.contains {
                $0.matches(appName: appName, windowTitle: windowTitle, bundleIdentifier: bundleIdentifier)
            }
        }
    }

    var ruleSummaryDescription: String {
        let active = validConditions
        if active.isEmpty {
            return "自由分组（仅手动归入窗口）"
        }
        let scopePrefix = (sourceScope == .all) ? "" : "[\(sourceScope.displayName)] "
        let joiner = (combinator == .all) ? " 且 " : " 或 "
        return scopePrefix + active.map(\.summaryText).joined(separator: joiner)
    }
}

/// Lightweight snapshot of an open window (either already managed or newly discovered) used for live rule previews
/// and smart rule derivation.
struct WindowMatchCandidate: Identifiable, Equatable, Sendable {
    let id: CGWindowID
    let appName: String
    let windowTitle: String
    let bundleIdentifier: String?
    let isRemoteStreamWindow: Bool
    let isAlreadyManaged: Bool
}

/// Smart rule template derived from a sample window so users can pick 1 window and pull all matching peers in 1 click.
struct SmartGroupSuggestion: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let suggestedGroupName: String
    let sourceScope: LogicalGroupSourceScope
    let combinator: LogicalGroupRuleCombinator
    let conditions: [LogicalGroupCondition]
    let autoCaptureMatchedWindows: Bool
    let matchedWindowIDs: [CGWindowID]
}

private struct LogicalGroupsConfigFile: Codable, Sendable {
    var groups: [LogicalGroupDefinition] = []
}

@MainActor
final class LogicalGroupStore: ObservableObject {
    @Published private(set) var groups: [LogicalGroupDefinition] = []
    private let isInMemoryPreview: Bool

    private static var configFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("WindowGear", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("logical_groups.json")
    }

    init() {
        self.isInMemoryPreview = false
        load()
    }

    init(previewGroups: [LogicalGroupDefinition]) {
        self.isInMemoryPreview = true
        self.groups = previewGroups
    }

    var hasAnyAutoCaptureGroups: Bool {
        groups.contains { $0.isEnabled && !$0.isManualOnlyGroup && $0.autoCaptureMatchedWindows }
    }

    func group(forID id: String) -> LogicalGroupDefinition? {
        groups.first { $0.id == id }
    }

    /// Returns the first enabled rule-based logical group matching the window, in user priority order.
    func firstMatchingGroup(
        appName: String,
        windowTitle: String,
        bundleIdentifier: String?,
        isRemoteStream: Bool
    ) -> LogicalGroupDefinition? {
        groups.first { group in
            group.matches(
                appName: appName,
                windowTitle: windowTitle,
                bundleIdentifier: bundleIdentifier,
                isRemoteStream: isRemoteStream
            )
        }
    }

    @discardableResult
    func upsertGroup(_ group: LogicalGroupDefinition) -> LogicalGroupDefinition {
        var updated = group
        updated.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if updated.name.isEmpty {
            updated.name = "自定义分组"
        }
        updated.updatedAt = Date()

        if let idx = groups.firstIndex(where: { $0.id == updated.id }) {
            groups[idx] = updated
        } else {
            groups.append(updated)
        }
        persist()
        return updated
    }

    func setGroupEnabled(_ id: String, isEnabled: Bool) {
        guard let idx = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[idx].isEnabled = isEnabled
        groups[idx].updatedAt = Date()
        persist()
    }

    func setAutoCapture(_ id: String, enabled: Bool) {
        guard let idx = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[idx].autoCaptureMatchedWindows = enabled
        groups[idx].updatedAt = Date()
        persist()
    }

    func moveGroup(id: String, delta: Int) {
        guard let idx = groups.firstIndex(where: { $0.id == id }) else { return }
        let targetIdx = idx + delta
        guard groups.indices.contains(targetIdx) else { return }
        let item = groups.remove(at: idx)
        groups.insert(item, at: targetIdx)
        persist()
    }

    func removeGroup(id: String) {
        groups.removeAll { $0.id == id }
        persist()
    }

    // MARK: - Smart Rule Derivation from Sample Window

    nonisolated static func generateSmartSuggestions(
        from sample: WindowMatchCandidate,
        allCandidates: [WindowMatchCandidate]
    ) -> [SmartGroupSuggestion] {
        var suggestions: [SmartGroupSuggestion] = []
        let cleanAppName = sample.appName.trimmingCharacters(in: .whitespacesAndNewlines)

        func matchingIDs(
            scope: LogicalGroupSourceScope,
            combinator: LogicalGroupRuleCombinator = .all,
            conditions: [LogicalGroupCondition]
        ) -> [CGWindowID] {
            let temp = LogicalGroupDefinition(
                name: "Preview",
                sourceScope: scope,
                combinator: combinator,
                conditions: conditions
            )
            return allCandidates.filter {
                temp.matches(
                    appName: $0.appName,
                    windowTitle: $0.windowTitle,
                    bundleIdentifier: $0.bundleIdentifier,
                    isRemoteStream: $0.isRemoteStreamWindow
                )
            }.map(\.id)
        }

        if !cleanAppName.isEmpty {
            let appEquals = [LogicalGroupCondition(field: .appName, op: .equals, pattern: cleanAppName)]

            if sample.isRemoteStreamWindow {
                let remoteMatches = matchingIDs(scope: .remoteOnly, conditions: appEquals)
                suggestions.append(
                    SmartGroupSuggestion(
                        id: "remote_same_app",
                        title: "所有远程「\(cleanAppName)」窗口",
                        subtitle: "聚合不同远端主机的全部 \(cleanAppName) 串流窗口（不含本机同名应用）",
                        suggestedGroupName: "\(cleanAppName) (远程)",
                        sourceScope: .remoteOnly,
                        combinator: .all,
                        conditions: appEquals,
                        autoCaptureMatchedWindows: true,
                        matchedWindowIDs: remoteMatches
                    )
                )

                let allMatches = matchingIDs(scope: .all, conditions: appEquals)
                suggestions.append(
                    SmartGroupSuggestion(
                        id: "all_same_app",
                        title: "本机 + 远程全部「\(cleanAppName)」窗口",
                        subtitle: "同时聚合本机与各远端主机的所有 \(cleanAppName) 窗口",
                        suggestedGroupName: cleanAppName,
                        sourceScope: .all,
                        combinator: .all,
                        conditions: appEquals,
                        autoCaptureMatchedWindows: true,
                        matchedWindowIDs: allMatches
                    )
                )
            } else {
                let allMatches = matchingIDs(scope: .all, conditions: appEquals)
                suggestions.append(
                    SmartGroupSuggestion(
                        id: "all_same_app",
                        title: "全部「\(cleanAppName)」窗口（含远程同名）",
                        subtitle: "应用名称等于 \(cleanAppName) 的本机与远程窗口自动归入一组",
                        suggestedGroupName: cleanAppName,
                        sourceScope: .all,
                        combinator: .all,
                        conditions: appEquals,
                        autoCaptureMatchedWindows: true,
                        matchedWindowIDs: allMatches
                    )
                )
            }

            // App name prefix suggestion (e.g. "Antigravity" prefix)
            let appPrefix = [LogicalGroupCondition(field: .appName, op: .startsWith, pattern: cleanAppName)]
            let prefixMatches = matchingIDs(scope: .all, conditions: appPrefix)
            suggestions.append(
                SmartGroupSuggestion(
                    id: "app_prefix",
                    title: "应用名以「\(cleanAppName)」开头",
                    subtitle: "按前缀规则匹配应用名称，也可在下方改为正则表达式",
                    suggestedGroupName: cleanAppName,
                    sourceScope: .all,
                    combinator: .all,
                    conditions: appPrefix,
                    autoCaptureMatchedWindows: true,
                    matchedWindowIDs: prefixMatches
                )
            )
        }

        // Extract meaningful project/workspace tokens from windowTitle (e.g. "Task - seller - Antigravity" -> "seller")
        let extractedKeywords = extractTitleKeywords(windowTitle: sample.windowTitle, appName: cleanAppName)
        for (idx, keyword) in extractedKeywords.prefix(2).enumerated() {
            let conds = [LogicalGroupCondition(field: .windowTitle, op: .contains, pattern: keyword)]
            let kwMatches = matchingIDs(scope: .all, conditions: conds)
            suggestions.append(
                SmartGroupSuggestion(
                    id: "title_kw_\(idx)",
                    title: "窗口标题包含「\(keyword)」",
                    subtitle: "跨应用按项目/关键词聚合（如 IDE + 浏览器 + 终端同项目窗口）",
                    suggestedGroupName: keyword,
                    sourceScope: .all,
                    combinator: .all,
                    conditions: conds,
                    autoCaptureMatchedWindows: true,
                    matchedWindowIDs: kwMatches
                )
            )
        }

        // Pure free/manual group option
        suggestions.append(
            SmartGroupSuggestion(
                id: "manual_only",
                title: "纯自由分组（仅手动放入，不设自动规则）",
                subtitle: "创建一个自由分组并将当前所选窗口放入，后续可随时右键移入其他窗口",
                suggestedGroupName: cleanAppName.isEmpty ? "自由分组" : "\(cleanAppName) 分组",
                sourceScope: .all,
                combinator: .all,
                conditions: [],
                autoCaptureMatchedWindows: false,
                matchedWindowIDs: [sample.id]
            )
        )

        return suggestions
    }

    nonisolated private static func extractTitleKeywords(windowTitle: String, appName: String) -> [String] {
        let separators = [" — ", " - ", " – ", " | ", " · ", ": "]
        var segments = [windowTitle]
        for sep in separators {
            segments = segments.flatMap { $0.components(separatedBy: sep) }
        }

        var seen: Set<String> = []
        var result: [String] = []
        // Prefer trailing/middle workspace segments (e.g. `<tab> - <project> - <appName>`) first
        for raw in segments.reversed() {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard token.count >= 2, token.count <= 36 else { continue }
            if !appName.isEmpty && token.caseInsensitiveCompare(appName) == .orderedSame {
                continue
            }
            if token.hasPrefix("窗口 #") {
                continue
            }
            let lower = token.lowercased()
            if seen.insert(lower).inserted {
                result.append(token)
            }
        }
        return result
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: Self.configFileURL),
              let decoded = try? JSONDecoder().decode(LogicalGroupsConfigFile.self, from: data) else {
            return
        }
        self.groups = decoded.groups
    }

    private func persist() {
        guard !isInMemoryPreview else { return }
        let payload = LogicalGroupsConfigFile(groups: groups)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: Self.configFileURL, options: .atomic)
    }
}
