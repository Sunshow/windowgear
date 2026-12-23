import AppKit
import SwiftUI

struct AboutAndUpdateView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var updater: UpdateService

    private var theme: ThemePalette {
        store.theme
    }

    init(store: WorkspaceStore) {
        self.store = store
        self.updater = store.updateService
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                versionAndCheckCard

                if shouldShowReleaseCard {
                    releaseUpdateCard
                }

                appearanceSettingCard

                shortcutReferenceCard
            }
            .padding(.vertical, 2)
        }
    }

    private var shouldShowReleaseCard: Bool {
        let st = updater.status
        return !st.latestVersion.isEmpty && (st.hasAvailableUpdate || st.state == .error)
    }

    // MARK: - Card 1: Current Version, Check Button & Auto-Check Switch

    private var versionAndCheckCard: some View {
        let st = updater.status

        return VStack(alignment: .leading, spacing: 14) {
            versionHeaderRow(status: st)

            Divider().overlay(theme.divider)

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启动后及后台定期自动检查新版本")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.primaryText)
                    Text("开启后将在启动 8 秒后及后台每 6 小时静默检查 GitHub Releases 最新正式版，下载更新包时自动校验 SHA-256 与代码签名。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedText)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { updater.autoCheckUpdates },
                    set: { updater.autoCheckUpdates = $0 }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(theme.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(theme.cardBorder, lineWidth: 1)
                )
        )
    }

    private func versionHeaderRow(status st: UpdateStatus) -> some View {
        let checkBtnBg: Color = st.isActionRunning ? theme.elevatedControlFill : Color.accentColor
        let checkBtnFg: Color = st.isActionRunning ? theme.secondaryText : theme.onAccentText

        return HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage ?? NSWorkspace.shared.icon(for: .applicationBundle))
                .resizable()
                .interpolation(.high)
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("WindowGear v\(st.currentVersion)")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(theme.primaryText)

                    if st.state == .upToDate {
                        Text("最新")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.successAccent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(theme.successBadgeFill))
                    } else if st.hasAvailableUpdate {
                        Text("有新版本 v\(st.latestVersion)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.infoAccent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(theme.infoBadgeFill))
                    }
                }

                Text(st.subtitleText)
                    .font(.system(size: 12))
                    .foregroundStyle(subtitleColor(for: st))
                    .lineLimit(2)
            }

            Spacer()

            HStack(spacing: 8) {
                Button {
                    Task {
                        _ = await updater.checkForUpdates(userInitiated: true)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if st.state == .checking {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text(st.state == .checking ? "检查中..." : "检查更新")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(checkBtnFg)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(checkBtnBg))
                }
                .buttonStyle(.plain)
                .disabled(st.isActionRunning)

                Button {
                    updater.openDataDirectory()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5))
                        Text("打开数据目录")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(theme.secondaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(theme.controlFill))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func subtitleColor(for st: UpdateStatus) -> Color {
        if st.state == .error {
            return theme.dangerAccent
        }
        if st.hasAvailableUpdate {
            return theme.infoAccent
        }
        return theme.mutedText
    }

    // MARK: - Card 2: Available Update / Progress / One-Click Install & Restart

    private var releaseUpdateCard: some View {
        let st = updater.status
        let isDownloadingOrInstalling = (st.state == .downloading || st.state == .verifying || st.state == .installing)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.accentColor)
                    Text("新版本 v\(st.latestVersion)")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(theme.primaryText)
                    if st.assetSize > 0 {
                        Text("(\(UpdateService.formatMegabytes(st.assetSize)))")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(theme.mutedText)
                    }
                    if !st.assetName.isEmpty {
                        Text(st.assetName)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(theme.tertiaryText)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Button {
                    updater.openReleasePage()
                } label: {
                    HStack(spacing: 4) {
                        Text("前往发布页下载")
                        Image(systemName: "arrow.up.right.square")
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.infoAccent)
                }
                .buttonStyle(.plain)
            }

            if !st.releaseNotes.isEmpty {
                ScrollView(.vertical, showsIndicators: true) {
                    Text(st.releaseNotes)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxHeight: 150)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(theme.recessedBoxBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(theme.cardBorder, lineWidth: 1)
                        )
                )
            }

            if isDownloadingOrInstalling {
                VStack(alignment: .leading, spacing: 6) {
                    GeometryReader { geo in
                        let pct = CGFloat(min(100, max(0, st.progressPercent))) / 100.0
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(theme.neutralBadgeFill)
                                .frame(height: 7)
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(width: max(8, geo.size.width * pct), height: 7)
                        }
                    }
                    .frame(height: 7)

                    HStack {
                        Text(progressStageLabel(for: st))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.secondaryText)
                        Spacer()
                        if st.totalBytes > 0 {
                            Text("\(UpdateService.formatMegabytes(st.downloadedBytes)) / \(UpdateService.formatMegabytes(st.totalBytes)) (\(st.progressPercent)%)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(theme.mutedText)
                        } else {
                            Text("\(st.progressPercent)%")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(theme.mutedText)
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                if st.canAutoInstall && !isDownloadingOrInstalling {
                    Button {
                        updater.startDownloadAndInstall()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bolt.horizontal.circle.fill")
                            Text(st.state == .error ? "重试下载并更新" : "立即下载并更新重启")
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.onAccentText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7.5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)

                    Text("升级重启前会自动将当前容器内纳管的全部窗口安全还原至桌面原位。")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedText)
                } else if !st.canAutoInstall && !isDownloadingOrInstalling {
                    Text("当前运行环境不支持原地覆盖安装（如只读目录或未打包运行），请点击右上角「前往发布页下载」手动升级。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedText)
                }

                if st.state == .downloading {
                    Button {
                        updater.cancelDownload()
                    } label: {
                        Text("取消下载")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.secondaryText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6.5)
                            .background(RoundedRectangle(cornerRadius: 7).fill(theme.controlFill))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(Color.accentColor.opacity(theme.isDark ? 0.10 : 0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
                )
        )
    }

    private func progressStageLabel(for st: UpdateStatus) -> String {
        switch st.state {
        case .downloading:
            return "正在下载 DMG 安装包并计算 SHA-256..."
        case .verifying:
            return "正在校验代码签名完整性..."
        case .installing:
            return "正在后台原子替换应用并重启..."
        default:
            return ""
        }
    }

    // MARK: - Card 3: Appearance Mode Switcher

    private var appearanceSettingCard: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("界面外观模式")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.primaryText)
                Text("切换容器外框、侧边栏、标签栏、管理面板及等比留边的明暗主题，默认实时跟随 macOS 系统外观。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedText)
            }

            Spacer()

            HStack(spacing: 4) {
                ForEach(AppearanceMode.allCases) { mode in
                    appearanceModeOptionButton(mode)
                }
            }
            .padding(3.5)
            .background(
                RoundedRectangle(cornerRadius: 8.5)
                    .fill(theme.segmentedTrackFill)
            )
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(theme.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(theme.cardBorder, lineWidth: 1)
                )
        )
    }

    private func appearanceModeOptionButton(_ mode: AppearanceMode) -> some View {
        let isSelected = (store.appearanceMode == mode)
        let fg: Color = isSelected ? theme.onAccentText : theme.secondaryText
        let bg: Color = isSelected ? Color.accentColor : Color.clear

        return Button {
            store.appearanceMode = mode
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mode.iconSymbol)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(mode.displayName)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(bg))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Card 4: Global Hotkeys & About Info

    private var shortcutReferenceCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("全局快捷键速查")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.secondaryText)

            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                GridRow {
                    shortcutBadge("⌃⌥⌘ G")
                    Text("将当前外部焦点窗口直接收入 WindowGear 容器")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedText)
                }
                GridRow {
                    shortcutBadge("⌃⌥⌘ R")
                    Text("将容器当前激活窗口移出并恢复原位置")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedText)
                }
                GridRow {
                    shortcutBadge("⌃⌥⌘ [ / ]")
                    Text("在容器内已纳管的多个窗口标签之间快速切换")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedText)
                }
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(theme.secondaryCardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(theme.secondaryCardBorder, lineWidth: 1)
                )
        )
    }

    private func shortcutBadge(_ keys: String) -> some View {
        Text(keys)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(theme.primaryText)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(theme.controlFill))
    }
}
