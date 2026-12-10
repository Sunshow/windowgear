import Darwin
import Foundation

protocol UpdateInstalling: Sendable {
    var canAutoInstall: Bool { get }
    var appBundlePath: String? { get }
    func cleanStaleArtifacts(updatesDir: URL)
    func installAndRestart(
        packageURL: URL,
        updatesDir: URL,
        triggerQuit: @escaping @MainActor @Sendable () -> Void
    ) async throws
}

struct MacAppInstaller: UpdateInstalling {
    let executablePath: String
    let appBundlePath: String?
    let canAutoInstall: Bool

    init(executablePath: String? = Bundle.main.executablePath ?? CommandLine.arguments.first) {
        let rawExe = executablePath ?? ""
        let resolvedExe: String
        if !rawExe.isEmpty {
            resolvedExe = URL(fileURLWithPath: rawExe).resolvingSymlinksInPath().standardizedFileURL.path
        } else {
            resolvedExe = ""
        }
        self.executablePath = resolvedExe
        let bundle = Self.resolveMacAppBundle(fromExecutablePath: resolvedExe)
        self.appBundlePath = bundle

        if let bundle {
            let parentDir = URL(fileURLWithPath: bundle).deletingLastPathComponent().path
            self.canAutoInstall = (access(parentDir, W_OK) == 0)
        } else {
            self.canAutoInstall = false
        }
    }

    /// Extracts `/path/to/WindowGear.app` from `/path/to/WindowGear.app/Contents/MacOS/WindowGear`.
    static func resolveMacAppBundle(fromExecutablePath exePath: String) -> String? {
        let trimmed = exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "." else { return nil }

        let exeURL = URL(fileURLWithPath: trimmed).standardizedFileURL
        let macosDir = exeURL.deletingLastPathComponent()
        let contentsDir = macosDir.deletingLastPathComponent()
        let appDir = contentsDir.deletingLastPathComponent()

        guard macosDir.lastPathComponent == "MacOS",
              contentsDir.lastPathComponent == "Contents",
              appDir.lastPathComponent.lowercased().hasSuffix(".app") else {
            return nil
        }
        return appDir.path
    }

    func cleanStaleArtifacts(updatesDir: URL) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: updatesDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        for item in entries {
            let name = item.lastPathComponent
            if name.hasSuffix(".part") {
                try? fm.removeItem(at: item)
                continue
            }
            if let values = try? item.resourceValues(forKeys: [.contentModificationDateKey]),
               let modDate = values.contentModificationDate,
               modDate < cutoff {
                try? fm.removeItem(at: item)
            }
        }
    }

    func installAndRestart(
        packageURL: URL,
        updatesDir: URL,
        triggerQuit: @escaping @MainActor @Sendable () -> Void
    ) async throws {
        guard canAutoInstall, let targetAppPath = appBundlePath, !targetAppPath.isEmpty else {
            throw UpdaterError.autoInstallUnsupported
        }
        guard packageURL.pathExtension.lowercased() == "dmg" else {
            throw UpdaterError.installFailed("不支持的 macOS 更新包格式: \(packageURL.lastPathComponent)")
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier

        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try fm.createDirectory(at: updatesDir, withIntermediateDirectories: true)

            let mountDir = updatesDir.appendingPathComponent("mnt-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
            defer {
                try? fm.removeItem(at: mountDir)
            }

            // 1. Mount DMG read-only without Finder browse popup
            let attachResult = Self.runCommand(
                executable: "/usr/bin/hdiutil",
                arguments: [
                    "attach",
                    "-nobrowse",
                    "-readonly",
                    "-noverify",
                    "-mountpoint",
                    mountDir.path,
                    packageURL.path
                ]
            )
            guard attachResult.exitCode == 0 else {
                throw UpdaterError.installFailed("挂载更新镜像失败 (\(attachResult.output))")
            }

            var isDetached = false
            let detachMount: () -> Void = {
                guard !isDetached else { return }
                isDetached = true
                _ = Self.runCommand(
                    executable: "/usr/bin/hdiutil",
                    arguments: ["detach", mountDir.path, "-force"]
                )
            }
            defer {
                detachMount()
            }

            // 2. Locate WindowGear.app inside mounted DMG
            let preferredApp = mountDir.appendingPathComponent("WindowGear.app", isDirectory: true)
            var sourceAppURL: URL?
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: preferredApp.path, isDirectory: &isDir), isDir.boolValue {
                sourceAppURL = preferredApp
            } else if let items = try? fm.contentsOfDirectory(at: mountDir, includingPropertiesForKeys: nil) {
                sourceAppURL = items.first { url in
                    var flag: ObjCBool = false
                    return url.pathExtension.lowercased() == "app" &&
                        fm.fileExists(atPath: url.path, isDirectory: &flag) &&
                        flag.boolValue
                }
            }

            guard let srcApp = sourceAppURL else {
                throw UpdaterError.installFailed("DMG 镜像中未找到 WindowGear.app 应用包")
            }

            // 3. Unpack into staging directory via ditto
            let stageDir = updatesDir.appendingPathComponent("stage-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
            let targetAppName = URL(fileURLWithPath: targetAppPath).lastPathComponent
            let stagedAppURL = stageDir.appendingPathComponent(targetAppName, isDirectory: true)

            let dittoResult = Self.runCommand(
                executable: "/usr/bin/ditto",
                arguments: [srcApp.path, stagedAppURL.path]
            )
            guard dittoResult.exitCode == 0 else {
                try? fm.removeItem(at: stageDir)
                throw UpdaterError.installFailed("解包新版本应用失败 (\(dittoResult.output))")
            }

            detachMount()

            // 4. Strip quarantine attribute & strictly verify code signature integrity
            _ = Self.runCommand(
                executable: "/usr/bin/xattr",
                arguments: ["-dr", "com.apple.quarantine", stagedAppURL.path]
            )

            let verifyResult = Self.runCommand(
                executable: "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", stagedAppURL.path]
            )
            guard verifyResult.exitCode == 0 else {
                try? fm.removeItem(at: stageDir)
                throw UpdaterError.installFailed("新版本签名完整性校验未通过 (\(verifyResult.output))")
            }

            // 5. Write atomic swap & relaunch helper script and spawn detached in its own session (`POSIX_SPAWN_SETSID`)
            let applyScript = """
            #!/bin/sh
            OLD_PID="$1"
            STAGED_APP="$2"
            TARGET_APP="$3"
            STAGE_DIR="$4"
            DMG_FILE="$5"

            i=0
            while [ "$i" -lt 60 ]; do
              if ! kill -0 "$OLD_PID" 2>/dev/null; then
                break
              fi
              sleep 0.25
              i=$((i + 1))
            done

            BACKUP_APP="${TARGET_APP}.backup.$$"
            rm -rf "$BACKUP_APP"
            if mv "$TARGET_APP" "$BACKUP_APP"; then
              if mv "$STAGED_APP" "$TARGET_APP"; then
                rm -rf "$BACKUP_APP"
              else
                mv "$BACKUP_APP" "$TARGET_APP"
                rm -rf "$STAGE_DIR"
                rm -f "$0"
                exit 1
              fi
            else
              rm -rf "$STAGE_DIR"
              rm -f "$0"
              exit 1
            fi

            rm -rf "$STAGE_DIR" "$DMG_FILE"
            open "$TARGET_APP"
            rm -f "$0"
            """

            let scriptURL = updatesDir.appendingPathComponent("apply_update_\(currentPID).sh")
            guard let scriptData = applyScript.data(using: .utf8),
                  fm.createFile(atPath: scriptURL.path, contents: scriptData, attributes: [.posixPermissions: 0o700]) else {
                try? fm.removeItem(at: stageDir)
                throw UpdaterError.installFailed("写入后台更新脚本失败")
            }

            do {
                try Self.spawnDetachedSessionProcess(
                    executable: "/bin/sh",
                    arguments: [
                        scriptURL.path,
                        String(currentPID),
                        stagedAppURL.path,
                        targetAppPath,
                        stageDir.path,
                        packageURL.path
                    ]
                )
            } catch {
                try? fm.removeItem(at: scriptURL)
                try? fm.removeItem(at: stageDir)
                throw UpdaterError.installFailed("启动后台更新助手失败: \(error.localizedDescription)")
            }
        }.value

        await MainActor.run {
            triggerQuit()
        }
    }

    // MARK: - Low-Level Process Helpers

    private static func runCommand(executable: String, arguments: [String]) -> (exitCode: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus, text)
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    private static func spawnDetachedSessionProcess(executable: String, arguments: [String]) throws {
        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { posix_spawnattr_destroy(&attr) }

        _ = posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        _ = posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        _ = posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        _ = posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        let argvStrings = [executable] + arguments
        var cArgs: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs {
                if let ptr { free(ptr) }
            }
        }

        var childPID: pid_t = 0
        let spawnErr = posix_spawn(&childPID, executable, &fileActions, &attr, &cArgs, environ)
        if spawnErr != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(spawnErr))
        }
    }
}
