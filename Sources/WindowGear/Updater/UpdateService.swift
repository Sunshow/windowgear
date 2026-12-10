import AppKit
import Combine
import Foundation

enum UpdateState: String, Codable, Equatable, Sendable {
    case idle = "idle"
    case checking = "checking"
    case upToDate = "up_to_date"
    case available = "available"
    case downloading = "downloading"
    case verifying = "verifying"
    case installing = "installing"
    case error = "error"
}

struct UpdateStatus: Equatable, Sendable {
    var state: UpdateState
    var currentVersion: String
    var latestVersion: String = ""
    var releaseNotes: String = ""
    var releaseURL: String = ReleaseClient.defaultReleasesPageURL
    var publishedAt: String = ""
    var assetName: String = ""
    var assetSize: Int64 = 0
    var downloadedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var progressPercent: Int = 0
    var canAutoInstall: Bool = false
    var lastCheckedAt: Date? = nil
    var lastError: String = ""

    var hasAvailableUpdate: Bool {
        switch state {
        case .available, .downloading, .verifying, .installing:
            return true
        default:
            return !latestVersion.isEmpty && Semver.isNewerVersion(current: currentVersion, candidate: latestVersion)
        }
    }

    var isActionRunning: Bool {
        switch state {
        case .checking, .downloading, .verifying, .installing:
            return true
        default:
            return false
        }
    }

    var menuItemTitle: String {
        switch state {
        case .available:
            return latestVersion.isEmpty ? "发现新版本..." : "发现新版本 v\(latestVersion)..."
        case .downloading:
            return "正在下载更新 (\(progressPercent)%)..."
        case .verifying, .installing:
            return "正在安装更新..."
        default:
            if hasAvailableUpdate && !latestVersion.isEmpty {
                return "发现新版本 v\(latestVersion)..."
            }
            return "检查更新..."
        }
    }

    var subtitleText: String {
        switch state {
        case .checking:
            return "正在连接 GitHub 检查最新版本..."
        case .downloading:
            return "正在下载更新包 v\(latestVersion)（\(progressPercent)%）..."
        case .verifying:
            return "正在校验更新包 SHA-256 与代码签名完整性..."
        case .installing:
            return "正在替换安装并准备恢复窗口布局重启..."
        case .available:
            return "发现新版本 v\(latestVersion)，支持一键下载并自动更新重启"
        case .error:
            return lastError.isEmpty ? "检查或下载更新失败" : lastError
        case .upToDate:
            if let checked = lastCheckedAt {
                return "当前已是最新版本（上次检查：\(Self.shortTimeString(checked))）"
            }
            return "当前已是最新版本"
        case .idle:
            return "尚未检查更新"
        }
    }

    private static func shortTimeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}

@MainActor
final class UpdateService: ObservableObject {
    nonisolated static let autoCheckDefaultsKey = "com.sunshow.windowgear.autoCheckUpdates"
    nonisolated static let defaultInitialCheckDelay: TimeInterval = 8.0
    nonisolated static let defaultPeriodicInterval: TimeInterval = 6.0 * 3600.0

    @Published private(set) var status: UpdateStatus
    @Published var autoCheckUpdates: Bool {
        didSet {
            guard oldValue != autoCheckUpdates else { return }
            userDefaults.set(autoCheckUpdates, forKey: Self.autoCheckDefaultsKey)
            if autoCheckUpdates && status.lastCheckedAt == nil && status.state == .idle {
                Task { [weak self] in
                    _ = await self?.checkForUpdates(userInitiated: false)
                }
            }
        }
    }

    let dataDirectoryURL: URL
    let updatesDirectoryURL: URL

    private let apiURL: String
    private let currentVersion: String
    private let targetArch: String
    private let session: URLSession
    private let installer: any UpdateInstalling
    private let userDefaults: UserDefaults
    private let initialDelay: TimeInterval
    private let periodicInterval: TimeInterval
    private let triggerQuit: @MainActor @Sendable () -> Void
    var onNotice: (@MainActor (String) -> Void)?

    private var latestSelectedAsset: SelectedReleaseAsset?
    private var activeCheckTask: Task<UpdateStatus, Never>?
    private var activeDownloadTask: Task<Void, Never>?
    private var backgroundLoopTask: Task<Void, Never>?

    init(
        dataDirectoryURL: URL? = nil,
        apiURL: String? = nil,
        currentVersion: String? = nil,
        targetArch: String = ReleaseClient.hostArchitecture,
        session: URLSession = .shared,
        installer: (any UpdateInstalling)? = nil,
        userDefaults: UserDefaults = .standard,
        initialDelay: TimeInterval = UpdateService.defaultInitialCheckDelay,
        periodicInterval: TimeInterval = UpdateService.defaultPeriodicInterval,
        triggerQuit: @escaping @MainActor @Sendable () -> Void
    ) {
        let baseDataDir: URL
        if let dataDirectoryURL {
            baseDataDir = dataDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            baseDataDir = appSupport.appendingPathComponent("WindowGear", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: baseDataDir, withIntermediateDirectories: true)
        self.dataDirectoryURL = baseDataDir
        self.updatesDirectoryURL = baseDataDir.appendingPathComponent("updates", isDirectory: true)

        let envAPI = ProcessInfo.processInfo.environment["WINDOWGEAR_UPDATE_API_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let apiURL, !apiURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.apiURL = apiURL.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let envAPI, !envAPI.isEmpty {
            self.apiURL = envAPI
        } else {
            self.apiURL = ReleaseClient.defaultGitHubLatestAPIURL
        }

        let bundleVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
        let normalizedCurrent = Semver.normalizeVersion(currentVersion ?? bundleVersion)
        self.currentVersion = normalizedCurrent.isEmpty ? "0.1.0" : normalizedCurrent
        self.targetArch = targetArch
        self.session = session

        let resolvedInstaller = installer ?? MacAppInstaller()
        self.installer = resolvedInstaller
        self.userDefaults = userDefaults
        self.initialDelay = initialDelay
        self.periodicInterval = periodicInterval
        self.triggerQuit = triggerQuit

        if userDefaults.object(forKey: Self.autoCheckDefaultsKey) == nil {
            self.autoCheckUpdates = true
        } else {
            self.autoCheckUpdates = userDefaults.bool(forKey: Self.autoCheckDefaultsKey)
        }

        self.status = UpdateStatus(
            state: .idle,
            currentVersion: self.currentVersion,
            releaseURL: ReleaseClient.defaultReleasesPageURL,
            canAutoInstall: resolvedInstaller.canAutoInstall
        )
    }

    func startBackgroundChecks() {
        guard backgroundLoopTask == nil else { return }
        let inst = installer
        let updDir = updatesDirectoryURL
        Task.detached(priority: .utility) {
            inst.cleanStaleArtifacts(updatesDir: updDir)
        }

        let firstDelay = initialDelay
        let repeatDelay = periodicInterval
        backgroundLoopTask = Task { [weak self] in
            if firstDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(firstDelay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            if let self, self.autoCheckUpdates {
                _ = await self.checkForUpdates(userInitiated: false)
            }

            guard repeatDelay > 0 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(repeatDelay * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                if self.autoCheckUpdates {
                    _ = await self.checkForUpdates(userInitiated: false)
                }
            }
        }
    }

    func stop() {
        backgroundLoopTask?.cancel()
        backgroundLoopTask = nil
        cancelDownload()
        activeCheckTask?.cancel()
        activeCheckTask = nil
    }

    func applyPreviewStatus(_ preview: UpdateStatus) {
        self.status = preview
    }

    @discardableResult
    func checkForUpdates(userInitiated: Bool = true) async -> UpdateStatus {
        switch status.state {
        case .downloading, .verifying, .installing:
            return status
        default:
            break
        }

        if let existingTask = activeCheckTask {
            return await existingTask.value
        }

        let task = Task<UpdateStatus, Never> { @MainActor [weak self] in
            guard let self else {
                return UpdateStatus(state: .idle, currentVersion: "0.1.0")
            }
            defer {
                self.activeCheckTask = nil
            }

            self.status.state = .checking
            self.status.lastError = ""

            let session = self.session
            let apiURL = self.apiURL
            let curVer = self.currentVersion
            let arch = self.targetArch

            do {
                let release = try await ReleaseClient.fetchLatestRelease(
                    session: session,
                    apiURL: apiURL,
                    currentVersion: curVer
                )

                self.status.lastCheckedAt = Date()
                self.status.canAutoInstall = self.installer.canAutoInstall

                guard let release,
                      !release.draft,
                      !release.tagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.latestSelectedAsset = nil
                    self.status.state = .upToDate
                    self.status.latestVersion = curVer
                    self.status.lastError = ""
                    if userInitiated {
                        self.onNotice?("当前已是最新版本 v\(curVer)")
                    }
                    return self.status
                }

                let latestVer = Semver.normalizeVersion(release.tagName)
                let htmlURL = release.htmlURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let releaseURL = htmlURL.isEmpty ? ReleaseClient.defaultReleasesPageURL : htmlURL
                let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                guard Semver.isNewerVersion(current: curVer, candidate: latestVer) else {
                    self.latestSelectedAsset = nil
                    self.status.state = .upToDate
                    self.status.latestVersion = latestVer
                    self.status.releaseURL = releaseURL
                    self.status.publishedAt = release.publishedAt ?? ""
                    self.status.releaseNotes = notes
                    self.status.assetName = ""
                    self.status.assetSize = 0
                    self.status.downloadedBytes = 0
                    self.status.totalBytes = 0
                    self.status.progressPercent = 0
                    self.status.lastError = ""
                    if userInitiated {
                        self.onNotice?("当前已是最新版本 v\(curVer)")
                    }
                    return self.status
                }

                if let selected = ReleaseClient.selectReleaseAsset(assets: release.assets, arch: arch) {
                    self.latestSelectedAsset = selected
                    self.status.assetName = selected.asset.name
                    self.status.assetSize = selected.asset.size
                    self.status.canAutoInstall = self.installer.canAutoInstall
                } else {
                    self.latestSelectedAsset = nil
                    self.status.assetName = ""
                    self.status.assetSize = 0
                    self.status.canAutoInstall = false
                }

                self.status.state = .available
                self.status.latestVersion = latestVer
                self.status.releaseNotes = notes
                self.status.releaseURL = releaseURL
                self.status.publishedAt = release.publishedAt ?? ""
                self.status.downloadedBytes = 0
                self.status.totalBytes = self.status.assetSize
                self.status.progressPercent = 0
                self.status.lastError = ""
                self.onNotice?("发现新版本 WindowGear v\(latestVer)")
                return self.status

            } catch is CancellationError {
                self.status.state = .idle
                return self.status
            } catch {
                self.status.lastCheckedAt = Date()
                self.status.state = .error
                self.status.lastError = error.localizedDescription
                if userInitiated {
                    self.onNotice?(error.localizedDescription)
                }
                return self.status
            }
        }

        activeCheckTask = task
        return await task.value
    }

    func startDownloadAndInstall() {
        switch status.state {
        case .downloading, .verifying, .installing:
            return
        default:
            break
        }

        guard let selected = latestSelectedAsset, !status.latestVersion.isEmpty else {
            status.state = .error
            status.lastError = UpdaterError.noDownloadableAsset.localizedDescription
            return
        }
        guard installer.canAutoInstall else {
            status.state = .error
            status.lastError = UpdaterError.autoInstallUnsupported.localizedDescription
            return
        }

        status.state = .downloading
        status.downloadedBytes = 0
        status.totalBytes = selected.asset.size
        status.progressPercent = 0
        status.lastError = ""

        let session = self.session
        let curVer = self.currentVersion
        let updDir = self.updatesDirectoryURL
        let inst = self.installer
        let quitFn = self.triggerQuit

        activeDownloadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor [weak self] in
                    self?.activeDownloadTask = nil
                }
            }

            let safeFileName = URL(fileURLWithPath: selected.asset.name).lastPathComponent
            let destURL = updDir.appendingPathComponent(safeFileName)

            do {
                let expectedSHA = try await ReleaseClient.fetchExpectedChecksum(
                    session: session,
                    checksumsURL: selected.checksumsURL,
                    assetName: selected.asset.name,
                    currentVersion: curVer
                )

                try await ReleaseClient.downloadAndVerifyAsset(
                    session: session,
                    downloadURL: selected.asset.browserDownloadURL,
                    destinationURL: destURL,
                    expectedSize: selected.asset.size,
                    expectedSHA256: expectedSHA,
                    currentVersion: curVer,
                    onProgress: { [weak self] downloaded, total in
                        Task { @MainActor [weak self] in
                            guard let self, self.status.state == .downloading else { return }
                            self.status.downloadedBytes = downloaded
                            if total > 0 {
                                self.status.totalBytes = total
                                self.status.progressPercent = min(100, Int((downloaded * 100) / total))
                            }
                        }
                    }
                )

                try Task.checkCancellation()

                await MainActor.run {
                    self.status.state = .verifying
                    self.status.progressPercent = 100
                }

                await MainActor.run {
                    self.status.state = .installing
                }

                try await inst.installAndRestart(
                    packageURL: destURL,
                    updatesDir: updDir,
                    triggerQuit: quitFn
                )

            } catch is CancellationError {
                try? FileManager.default.removeItem(at: destURL)
                await MainActor.run {
                    self.status.state = .available
                    self.status.downloadedBytes = 0
                    self.status.progressPercent = 0
                    self.status.lastError = ""
                }
            } catch {
                try? FileManager.default.removeItem(at: destURL)
                await MainActor.run {
                    self.status.state = .error
                    self.status.lastError = error.localizedDescription
                    self.onNotice?(error.localizedDescription)
                }
            }
        }
    }

    func cancelDownload() {
        let task = activeDownloadTask
        activeDownloadTask = nil
        task?.cancel()
        if status.state == .downloading {
            status.state = .available
            status.downloadedBytes = 0
            status.progressPercent = 0
            status.lastError = ""
        }
    }

    func openReleasePage() {
        let raw = status.releaseURL.isEmpty ? ReleaseClient.defaultReleasesPageURL : status.releaseURL
        if let url = URL(string: raw) {
            NSWorkspace.shared.open(url)
        }
    }

    func openDataDirectory() {
        try? FileManager.default.createDirectory(at: dataDirectoryURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dataDirectoryURL)
    }

    static func formatMegabytes(_ bytes: Int64) -> String {
        let mb = Double(max(0, bytes)) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }
}
