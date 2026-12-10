import AppKit
import SwiftUI

struct LogicalGroupsManagerView: View {
    @ObservedObject var store: WorkspaceStore

    var body: some View {
        if let editorContext = store.activeLogicalGroupEditor {
            LogicalGroupEditorSheetView(
                store: store,
                initialContext: editorContext
            )
            .id(editorContext.draft.id)
        } else {
            logicalGroupsListBody
        }
    }

    // MARK: - Saved Logical Groups List

    private var logicalGroupsListBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                Text("支持按应用名、窗口标题、Bundle ID（前缀/包含/正则）自动跨应用或跨远端聚合窗口，也支持创建纯自由分组手动归类。")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.60))

                Spacer()

                Button {
                    store.openNewLogicalGroupEditor(asFreeManualGroup: true)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder.badge.plus")
                        Text("新建自由分组")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6.5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.09)))
                }
                .buttonStyle(.plain)

                Button {
                    store.openNewLogicalGroupEditor(asFreeManualGroup: false)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                        Text("新建规则分组")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6.5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.accentColor))
                }
                .buttonStyle(.plain)
            }

            if store.logicalGroupStore.groups.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "square.stack.3d.up.badge.automatic")
                        .font(.system(size: 32))
                        .foregroundStyle(.white.opacity(0.32))

                    Text("暂未创建逻辑分组")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))

                    Text("你可以点击右上角「新建规则分组」直接编写前缀或正则规则（如应用名以 Antigravity 开头），\n也可以在「可收入窗口」列表或任意窗口标签上点击「智能建组…」一键自动推导规则并拉取同类窗口。")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.48))
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .frame(maxWidth: 560)

                    HStack(spacing: 10) {
                        Button {
                            store.openNewLogicalGroupEditor(asFreeManualGroup: false)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                Text("新建规则 / 正则分组")
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor))
                        }
                        .buttonStyle(.plain)

                        Button {
                            store.overlayTab = .windowPicker
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "macwindow.badge.plus")
                                Text("从打开的窗口智能建组")
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.09)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)

                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 9) {
                        let groups = store.logicalGroupStore.groups
                        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                            logicalGroupRow(group, index: index, totalCount: groups.count)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func logicalGroupRow(_ group: LogicalGroupDefinition, index: Int, totalCount: Int) -> some View {
        let currentMemberCount = store.appGroups.first(where: { $0.id == group.id })?.windows.count ?? 0
        let symbolName = (group.iconSymbol == LogicalGroupDefinition.autoIconSymbol)
            ? "square.stack.3d.up.fill"
            : group.iconSymbol

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(group.isEnabled ? 0.22 : 0.08))
                    .frame(width: 34, height: 34)
                Image(systemName: symbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(group.isEnabled ? Color.accentColor : .white.opacity(0.42))
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(group.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(group.isEnabled ? .white : .white.opacity(0.55))

                    Text(group.isManualOnlyGroup ? "自由分组" : "规则分组")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(group.isManualOnlyGroup ? Color.orange : Color.cyan)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill((group.isManualOnlyGroup ? Color.orange : Color.cyan).opacity(0.15))
                        )

                    Text("组内 \(currentMemberCount) 个窗口")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                }

                Text(group.ruleSummaryDescription)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.50))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer()

            if totalCount > 1 {
                HStack(spacing: 3) {
                    Button {
                        store.moveLogicalGroupPriority(groupID: group.id, delta: -1)
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white.opacity(index > 0 ? 0.72 : 0.22))
                            .frame(width: 24, height: 26)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .disabled(index == 0)
                    .help("上移分组优先级")

                    Button {
                        store.moveLogicalGroupPriority(groupID: group.id, delta: 1)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white.opacity(index < totalCount - 1 ? 0.72 : 0.22))
                            .frame(width: 24, height: 26)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .disabled(index >= totalCount - 1)
                    .help("下移分组优先级")
                }
            }

            if !group.isManualOnlyGroup {
                Button {
                    store.toggleLogicalGroupAutoCapture(group.id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: group.autoCaptureMatchedWindows ? "bolt.fill" : "bolt.slash")
                            .font(.system(size: 10.5))
                        Text(group.autoCaptureMatchedWindows ? "自动收入" : "仅已收入归组")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(group.autoCaptureMatchedWindows ? Color.green : .white.opacity(0.65))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(group.autoCaptureMatchedWindows ? Color.green.opacity(0.15) : Color.white.opacity(0.07))
                    )
                }
                .buttonStyle(.plain)
                .help("开启后建组与运行期间新打开的匹配窗口都会自动收入此分组")

                Button {
                    store.pullMatchingWindowsIntoLogicalGroup(group.id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.to.line.compact")
                            .font(.system(size: 11))
                        Text("拉取")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("立即扫描并拉取当前打开的符合此分组规则的外部窗口")
            }

            Button {
                store.openEditLogicalGroupEditor(groupID: group.id)
            } label: {
                Text("编辑")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.09)))
            }
            .buttonStyle(.plain)

            Button {
                store.deleteLogicalGroup(group.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.52))
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("解散逻辑分组（已收入窗口不会关闭，会自动回退默认应用分组）")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }
}

// MARK: - Logical Group Editor & Smart Suggestion Builder

private struct LogicalGroupEditorSheetView: View {
    @ObservedObject var store: WorkspaceStore
    let initialContext: LogicalGroupEditorContext

    @State private var draft: LogicalGroupDefinition
    @State private var isManualMode: Bool
    @State private var selectedSuggestionID: String?

    init(store: WorkspaceStore, initialContext: LogicalGroupEditorContext) {
        self.store = store
        self.initialContext = initialContext
        _draft = State(initialValue: initialContext.draft)
        _isManualMode = State(initialValue: initialContext.draft.conditions.isEmpty)
        if let sample = initialContext.sampleCandidate {
            let suggestions = LogicalGroupStore.generateSmartSuggestions(
                from: sample,
                allCandidates: store.allWindowMatchCandidates
            )
            _selectedSuggestionID = State(initialValue: suggestions.first?.id)
        } else {
            _selectedSuggestionID = State(initialValue: nil)
        }
    }

    private var smartSuggestions: [SmartGroupSuggestion] {
        guard let sample = initialContext.sampleCandidate else { return [] }
        return LogicalGroupStore.generateSmartSuggestions(
            from: sample,
            allCandidates: store.allWindowMatchCandidates
        )
    }

    private var previewMatchedCandidates: [WindowMatchCandidate] {
        let all = store.allWindowMatchCandidates
        if isManualMode {
            let seedSet = Set(initialContext.seedWindowIDs)
            let existingIDs = Set(store.appGroups.first(where: { $0.id == draft.id })?.windows.map(\.id) ?? [])
            let combined = seedSet.union(existingIDs)
            return all.filter { combined.contains($0.id) }
        }
        var probe = draft
        probe.isEnabled = true
        return all.filter {
            probe.matches(
                appName: $0.appName,
                windowTitle: $0.windowTitle,
                bundleIdentifier: $0.bundleIdentifier,
                isRemoteStream: $0.isRemoteStreamWindow
            )
        }
    }

    private var hasRegexError: Bool {
        !isManualMode && draft.conditions.contains { $0.regexValidationError != nil }
    }

    private var canSave: Bool {
        let cleanName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !hasRegexError else { return false }
        if !isManualMode {
            return draft.conditions.contains(where: \.isMeaningful)
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: initialContext.sampleCandidate != nil ? "sparkles.rectangle.stack.fill" : "folder.badge.gearshape")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(headerTitle)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                }

                Spacer()

                Button {
                    store.cancelLogicalGroupEditor()
                } label: {
                    Text("取消")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.80))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)

                Button {
                    commitSave()
                } label: {
                    Text(saveButtonLabel)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(canSave ? Color.accentColor : Color.white.opacity(0.15))
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    if let sample = initialContext.sampleCandidate {
                        smartSuggestionsSection(sample: sample)
                    }

                    basicInfoCard

                    modeAndRulesCard

                    livePreviewCard
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var headerTitle: String {
        if initialContext.sampleCandidate != nil {
            return "智能建组与同类窗口拉取"
        }
        return initialContext.isCreatingNew ? "新建逻辑分组" : "编辑逻辑分组"
    }

    private var saveButtonLabel: String {
        let count = previewMatchedCandidates.count
        if initialContext.isCreatingNew {
            if isManualMode {
                return count > 0 ? "创建自由分组并移入 (\(count))" : "创建自由分组"
            }
            if draft.autoCaptureMatchedWindows && count > 0 {
                return "创建并聚合 (\(count) 个窗口)"
            }
            return "创建规则分组"
        }
        return "保存分组规则"
    }

    // MARK: - Section 1: Smart Suggestions & 1-Click Join Existing Group

    private func smartSuggestionsSection(sample: WindowMatchCandidate) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("样本窗口：")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.60))
                Text("\(sample.appName) — \(sample.windowTitle)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                    .lineLimit(1)
                if sample.isRemoteStreamWindow {
                    Text("远程串流")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.cyan)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.cyan.opacity(0.16)))
                }
            }

            // Quick 1-click move into any existing group
            let existingTargets = store.appGroups.filter { grp in
                !grp.windows.contains(where: { initialContext.seedWindowIDs.contains($0.id) })
            }
            if !existingTargets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("直接归入已有分组：")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.58))

                        ForEach(existingTargets) { target in
                            Button {
                                quickMoveSeedsIntoExistingGroup(target.id)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: target.isLogicalGroup ? "folder.fill" : "app.badge")
                                        .font(.system(size: 10.5))
                                    Text(target.appName)
                                        .font(.system(size: 11.5, weight: .medium))
                                    Text("(\(target.windows.count))")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                .foregroundStyle(.white.opacity(0.90))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.09)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Text("智能推导规则（点击一键套用，下方可继续修改条件或改写正则）：")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.top, 2)

            VStack(spacing: 6) {
                ForEach(smartSuggestions) { suggestion in
                    let isSelected = (selectedSuggestionID == suggestion.id)
                    Button {
                        applySuggestion(suggestion)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 14))
                                .foregroundStyle(isSelected ? Color.accentColor : .white.opacity(0.38))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggestion.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text(suggestion.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.52))
                            }

                            Spacer()

                            Text("当前命中 \(suggestion.matchedWindowIDs.count) 个")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(suggestion.matchedWindowIDs.count > 1 ? Color.green : .white.opacity(0.72))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(
                                        suggestion.matchedWindowIDs.count > 1
                                            ? Color.green.opacity(0.16)
                                            : Color.white.opacity(0.08)
                                    )
                                )
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.white.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.70) : Color.white.opacity(0.07), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private func applySuggestion(_ suggestion: SmartGroupSuggestion) {
        selectedSuggestionID = suggestion.id
        draft.name = suggestion.suggestedGroupName
        draft.sourceScope = suggestion.sourceScope
        draft.combinator = suggestion.combinator
        draft.conditions = suggestion.conditions
        draft.autoCaptureMatchedWindows = suggestion.autoCaptureMatchedWindows
        isManualMode = suggestion.conditions.isEmpty
    }

    private func quickMoveSeedsIntoExistingGroup(_ targetGroupID: String) {
        let seedSet = Set(initialContext.seedWindowIDs)
        store.cancelLogicalGroupEditor()

        // Move already-managed seed windows immediately
        for wid in seedSet where store.managedWindowIDs.contains(wid) {
            store.moveWindowToGroup(windowID: wid, targetGroupID: targetGroupID)
        }

        // Capture any discovered external seed windows straight into `targetGroupID`
        for section in store.discoveredSections {
            for win in section.windows where seedSet.contains(win.id) && !store.managedWindowIDs.contains(win.id) {
                store.captureDiscoveredWindowIntoGroup(win, targetGroupID: targetGroupID)
            }
        }
    }

    // MARK: - Section 2: Group Name & Icon

    private var basicInfoCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("分组名称")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 68, alignment: .leading)

                TextField("例如：Antigravity (远程) 或 Seller 项目", text: $draft.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color.white.opacity(0.07))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                            )
                    )
            }

            HStack(spacing: 12) {
                Text("分组图标")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 68, alignment: .leading)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(LogicalGroupDefinition.presetIconSymbols, id: \.self) { sym in
                            let isSelected = (draft.iconSymbol == sym)
                            Button {
                                draft.iconSymbol = sym
                            } label: {
                                HStack(spacing: 4) {
                                    if sym == LogicalGroupDefinition.autoIconSymbol {
                                        Image(systemName: "sparkles")
                                            .font(.system(size: 11))
                                        Text("自动图标")
                                            .font(.system(size: 11.5, weight: .medium))
                                    } else {
                                        Image(systemName: sym)
                                            .font(.system(size: 12.5, weight: .semibold))
                                    }
                                }
                                .foregroundStyle(isSelected ? .white : .white.opacity(0.70))
                                .padding(.horizontal, sym == LogicalGroupDefinition.autoIconSymbol ? 9 : 8)
                                .frame(height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(isSelected ? Color.accentColor : Color.white.opacity(0.07))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    // MARK: - Section 3: Rules / Regex or Free Manual Mode

    private var modeAndRulesCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Text("归组方式")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 68, alignment: .leading)

                modePill(title: "规则 / 正则自动匹配", selected: !isManualMode) {
                    isManualMode = false
                    selectedSuggestionID = nil
                    if draft.conditions.isEmpty {
                        draft.conditions = [LogicalGroupCondition(field: .appName, op: .startsWith, pattern: "")]
                    }
                }

                modePill(title: "纯自由分组（仅手动归入）", selected: isManualMode) {
                    isManualMode = true
                    selectedSuggestionID = "manual_only"
                }

                Spacer()
            }

            if isManualMode {
                Text("自由分组不会按规则自动吸纳窗口；你可以随时通过右键任意窗口标签、侧边栏分组或从「可收入窗口」把任意窗口放入此分组。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.top, 2)
            } else {
                Divider().overlay(Color.white.opacity(0.08))

                // Scope selector
                HStack(spacing: 8) {
                    Text("窗口来源")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 68, alignment: .leading)

                    ForEach(LogicalGroupSourceScope.allCases, id: \.self) { scope in
                        modePill(title: scope.displayName, selected: draft.sourceScope == scope) {
                            draft.sourceScope = scope
                            selectedSuggestionID = nil
                        }
                    }
                    Spacer()
                }

                if draft.conditions.count > 1 {
                    HStack(spacing: 8) {
                        Text("组合逻辑")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 68, alignment: .leading)

                        ForEach(LogicalGroupRuleCombinator.allCases, id: \.self) { comb in
                            modePill(title: comb.displayName, selected: draft.combinator == comb) {
                                draft.combinator = comb
                                selectedSuggestionID = nil
                            }
                        }
                        Spacer()
                    }
                }

                // Conditions list
                VStack(spacing: 8) {
                    ForEach($draft.conditions) { $condition in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Menu {
                                    ForEach(LogicalGroupMatchField.allCases, id: \.self) { field in
                                        Button(field.displayName) {
                                            condition.field = field
                                            selectedSuggestionID = nil
                                        }
                                    }
                                } label: {
                                    dropdownLabel(condition.field.displayName, width: 96)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()

                                Menu {
                                    ForEach(LogicalGroupMatchOperator.allCases, id: \.self) { op in
                                        Button(op.displayName) {
                                            condition.op = op
                                            selectedSuggestionID = nil
                                        }
                                    }
                                } label: {
                                    dropdownLabel(condition.op.displayName, width: 102)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()

                                TextField(condition.field.placeholder, text: $condition.pattern)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12.5, design: condition.op == .regex ? .monospaced : .default))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(Color.white.opacity(0.07))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6)
                                                    .strokeBorder(
                                                        condition.regexValidationError != nil
                                                            ? Color.red.opacity(0.75)
                                                            : Color.white.opacity(0.12),
                                                        lineWidth: 1
                                                    )
                                            )
                                    )
                                    .onChange(of: condition.pattern) { _, _ in
                                        selectedSuggestionID = nil
                                    }

                                Button {
                                    condition.caseSensitive.toggle()
                                    selectedSuggestionID = nil
                                } label: {
                                    Text("Aa")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(condition.caseSensitive ? .white : .white.opacity(0.45))
                                        .frame(width: 28, height: 28)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6)
                                                .fill(condition.caseSensitive ? Color.accentColor.opacity(0.55) : Color.white.opacity(0.06))
                                        )
                                }
                                .buttonStyle(.plain)
                                .help(condition.caseSensitive ? "当前区分大小写（点击切换为忽略大小写）" : "当前忽略大小写（点击切换为区分大小写）")

                                if draft.conditions.count > 1 {
                                    Button {
                                        let idToRemove = condition.id
                                        draft.conditions.removeAll { $0.id == idToRemove }
                                        selectedSuggestionID = nil
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .font(.system(size: 14))
                                            .foregroundStyle(.white.opacity(0.45))
                                    }
                                    .buttonStyle(.plain)
                                    .help("移除此条件")
                                }
                            }

                            if let regexErr = condition.regexValidationError {
                                Text("正则表达式语法有误：\(regexErr)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.red.opacity(0.9))
                                    .padding(.leading, 4)
                            }
                        }
                    }
                }

                HStack {
                    Button {
                        draft.conditions.append(
                            LogicalGroupCondition(field: .windowTitle, op: .contains, pattern: "")
                        )
                        selectedSuggestionID = nil
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill")
                            Text("添加匹配条件")
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.14)))
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }

                Divider().overlay(Color.white.opacity(0.08))

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动收入匹配窗口")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("开启后，保存时立即把当前打开的匹配窗口拉入此分组，后续启动或新打开的匹配窗口也会自动收入此组。")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))
                    }

                    Spacer()

                    Toggle("", isOn: $draft.autoCaptureMatchedWindows)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    // MARK: - Section 4: Live Match Preview

    private var livePreviewCard: some View {
        let matches = previewMatchedCandidates
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "eye.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.cyan)
                Text("实时命中预览（当前已打开窗口中匹配 \(matches.count) 个）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
            }

            if matches.isEmpty {
                Text(isManualMode ? "保存后可随时右键任意窗口移入此自由分组。" : "当前打开的窗口中暂无命中项；保存后一旦出现符合规则的窗口将按设置自动归入。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 5) {
                    ForEach(matches) { item in
                        HStack(spacing: 8) {
                            Image(systemName: "macwindow")
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.50))

                            Text(item.appName)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))

                            if item.isRemoteStreamWindow {
                                Text("远程")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Color.cyan)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.cyan.opacity(0.15)))
                            }

                            Text(item.windowTitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer()

                            Text(item.isAlreadyManaged ? "已在容器中（将自动归入）" : (isManualMode || draft.autoCaptureMatchedWindows ? "将自动拉入容器" : "收入后自动归组"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(item.isAlreadyManaged ? Color.accentColor : Color.green)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04)))
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.03))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
                )
        )
    }

    // MARK: - Helpers

    private func modePill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .white : .white.opacity(0.68))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(selected ? Color.accentColor : Color.white.opacity(0.07))
                )
        }
        .buttonStyle(.plain)
    }

    private func dropdownLabel(_ text: String, width: CGFloat) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 2)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
        }
        .foregroundStyle(.white.opacity(0.90))
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(width: width)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.09))
        )
    }

    private func commitSave() {
        var finalized = draft
        if isManualMode {
            finalized.conditions = []
            finalized.autoCaptureMatchedWindows = false
        } else {
            finalized.conditions = draft.conditions.filter(\.isMeaningful)
        }
        var updatedContext = initialContext
        updatedContext.draft = finalized
        store.saveLogicalGroupFromEditor(updatedContext)
    }
}
