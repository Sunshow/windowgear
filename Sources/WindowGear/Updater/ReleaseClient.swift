import CryptoKit
import Foundation

struct ReleaseAsset: Codable, Equatable, Sendable {
    let name: String
    let browserDownloadURL: String
    let size: Int64

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }
}

struct GitHubRelease: Codable, Equatable, Sendable {
    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: String?
    let draft: Bool
    let prerelease: Bool
    let publishedAt: String?
    let assets: [ReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }
}

struct SelectedReleaseAsset: Equatable, Sendable {
    let asset: ReleaseAsset
    let checksumsURL: String?
}

enum UpdaterError: LocalizedError, Equatable {
    case invalidURL(String)
    case insecureURL(String)
    case rateLimited(Int)
    case unexpectedHTTPStatus(String, Int)
    case networkFailure(String)
    case decodeFailure(String)
    case packageTooLarge(Int64)
    case checksumMismatch(expected: String, actual: String)
    case noDownloadableAsset
    case autoInstallUnsupported
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "无效的更新地址: \(raw)"
        case .insecureURL(let raw):
            return "已拒绝非 HTTPS 的不安全更新地址: \(raw)"
        case .rateLimited(let code):
            return "GitHub API 请求过于频繁 (HTTP \(code))，请稍后再试"
        case .unexpectedHTTPStatus(let stage, let code):
            return "\(stage)失败 (HTTP \(code))"
        case .networkFailure(let detail):
            return detail
        case .decodeFailure(let detail):
            return "解析版本信息失败: \(detail)"
        case .packageTooLarge(let bytes):
            return "更新包体积超出安全上限 (\(bytes) 字节)"
        case .checksumMismatch(let expected, let actual):
            return "更新包 SHA-256 校验不匹配（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…）"
        case .noDownloadableAsset:
            return "当前没有可下载的新版本安装包，请先检查更新"
        case .autoInstallUnsupported:
            return "当前运行环境不支持原地覆盖安装，请点击「前往发布页下载」手动升级"
        case .installFailed(let detail):
            return "安装更新失败: \(detail)"
        }
    }
}

enum ReleaseClient {
    static let gitHubRepoSlug = "Sunshow/windowgear"
    static let defaultGitHubLatestAPIURL = "https://api.github.com/repos/\(gitHubRepoSlug)/releases/latest"
    static let defaultReleasesPageURL = "https://github.com/\(gitHubRepoSlug)/releases"

    static let maxReleaseJSONBytes = 4 * 1024 * 1024
    static let maxChecksumsBytes = 512 * 1024
    static let maxPackageBytes: Int64 = 512 * 1024 * 1024

    static var hostArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x64"
        #else
        return "unknown"
        #endif
    }

    static func normalizedArchLabel(_ raw: String) -> String? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "arm64", "aarch64":
            return "arm64"
        case "x64", "amd64", "x86_64":
            return "x64"
        default:
            return nil
        }
    }

    private static func matchesArchToken(_ lowerName: String, archLabel: String) -> Bool {
        switch archLabel {
        case "arm64":
            return lowerName.contains("_arm64") || lowerName.contains("_aarch64") || lowerName.contains("-arm64") || lowerName.contains("-aarch64")
        case "x64":
            return lowerName.contains("_x64") || lowerName.contains("_amd64") || lowerName.contains("-x64") || lowerName.contains("-amd64")
        default:
            return false
        }
    }

    /// Selects the matching macOS `.dmg` installer (preferring exact CPU arch, falling back to universal `.dmg`)
    /// along with `checksums.txt` if attached to the release.
    static func selectReleaseAsset(assets: [ReleaseAsset], arch: String = hostArchitecture) -> SelectedReleaseAsset? {
        guard let archLabel = normalizedArchLabel(arch) else { return nil }

        let checksumsURL = assets.first {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "checksums.txt"
        }?.browserDownloadURL

        var universalFallback: ReleaseAsset?

        for asset in assets {
            let lower = asset.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard lower.hasSuffix(".dmg"),
                  lower.contains("darwin") || lower.contains("macos") else {
                continue
            }
            if matchesArchToken(lower, archLabel: archLabel) {
                return SelectedReleaseAsset(asset: asset, checksumsURL: checksumsURL)
            }
            if lower.contains("_universal") || lower.contains("-universal") {
                if universalFallback == nil {
                    universalFallback = asset
                }
            }
        }

        if let universalFallback {
            return SelectedReleaseAsset(asset: universalFallback, checksumsURL: checksumsURL)
        }
        return nil
    }

    /// Parses `sha256sum` / `shasum -a 256` manifest lines into `[baseFilename: lowerHexSHA256]`.
    static func parseChecksumsTxt(_ raw: String) -> [String: String] {
        var out: [String: String] = [:]
        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2 else { continue }

            let hash = parts[0].lowercased()
            guard hash.count == 64,
                  hash.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
                continue
            }

            var namePart = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if namePart.hasPrefix("*") {
                namePart.removeFirst()
                namePart = namePart.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let normalizedPath = namePart.replacingOccurrences(of: "\\", with: "/")
            let base = URL(fileURLWithPath: normalizedPath).lastPathComponent
            if !base.isEmpty && base != "." && base != "/" {
                out[base] = hash
            }
        }
        return out
    }

    static func validateAllowedRemoteURL(_ rawURL: String) throws -> URL {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            throw UpdaterError.invalidURL(rawURL)
        }
        if scheme == "https" {
            return url
        }
        if scheme == "http" && (host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]") {
            return url
        }
        throw UpdaterError.insecureURL(rawURL)
    }

    static func fetchLatestRelease(
        session: URLSession,
        apiURL: String,
        currentVersion: String
    ) async throws -> GitHubRelease? {
        let url = try validateAllowedRemoteURL(apiURL)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 25
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("WindowGear/\(Semver.normalizeVersion(currentVersion))", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw CancellationError()
        } catch {
            throw UpdaterError.networkFailure("连接更新服务器失败: \(error.localizedDescription)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw UpdaterError.networkFailure("更新服务器返回无效响应")
        }
        if http.statusCode == 404 {
            // Repository has no published releases yet
            return nil
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            throw UpdaterError.rateLimited(http.statusCode)
        }
        guard http.statusCode == 200 else {
            throw UpdaterError.unexpectedHTTPStatus("获取版本信息", http.statusCode)
        }
        guard data.count <= maxReleaseJSONBytes else {
            throw UpdaterError.decodeFailure("版本信息响应超出大小限制")
        }

        do {
            return try JSONDecoder().decode(GitHubRelease.self, from: data)
        } catch {
            throw UpdaterError.decodeFailure(error.localizedDescription)
        }
    }

    static func fetchExpectedChecksum(
        session: URLSession,
        checksumsURL: String?,
        assetName: String,
        currentVersion: String
    ) async throws -> String? {
        guard let rawURL = checksumsURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawURL.isEmpty else {
            return nil
        }
        let url = try validateAllowedRemoteURL(rawURL)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 25
        req.setValue("WindowGear/\(Semver.normalizeVersion(currentVersion))", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw CancellationError()
        } catch {
            throw UpdaterError.networkFailure("下载校验清单失败: \(error.localizedDescription)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw UpdaterError.networkFailure("校验清单响应异常")
        }
        guard http.statusCode == 200 else {
            throw UpdaterError.unexpectedHTTPStatus("下载校验清单", http.statusCode)
        }
        guard data.count <= maxChecksumsBytes,
              let rawText = String(data: data, encoding: .utf8) else {
            throw UpdaterError.decodeFailure("校验清单格式无效")
        }

        let table = parseChecksumsTxt(rawText)
        return table[assetName]
    }

    static func downloadAndVerifyAsset(
        session: URLSession,
        downloadURL: String,
        destinationURL: URL,
        expectedSize: Int64,
        expectedSHA256: String?,
        currentVersion: String,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws {
        let url = try validateAllowedRemoteURL(downloadURL)
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let partURL = destinationURL.appendingPathExtension("part")
        try? fm.removeItem(at: partURL)

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("WindowGear/\(Semver.normalizeVersion(currentVersion))", forHTTPHeaderField: "User-Agent")

        let asyncBytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (asyncBytes, response) = try await session.bytes(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw CancellationError()
        } catch {
            throw UpdaterError.networkFailure("下载更新包失败: \(error.localizedDescription)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw UpdaterError.networkFailure("下载服务器返回无效响应")
        }
        guard http.statusCode == 200 else {
            throw UpdaterError.unexpectedHTTPStatus("下载更新包", http.statusCode)
        }

        var totalBytes = response.expectedContentLength
        if totalBytes <= 0 && expectedSize > 0 {
            totalBytes = expectedSize
        }
        if totalBytes > maxPackageBytes {
            throw UpdaterError.packageTooLarge(totalBytes)
        }

        guard fm.createFile(atPath: partURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let fileHandle = try? FileHandle(forWritingTo: partURL) else {
            throw UpdaterError.networkFailure("创建临时更新包文件失败")
        }

        let cleanupPart: () -> Void = {
            try? fileHandle.close()
            try? fm.removeItem(at: partURL)
        }

        var hasher = SHA256()
        var chunk = Data()
        chunk.reserveCapacity(64 * 1024)
        var downloaded: Int64 = 0
        var lastReportTime: CFAbsoluteTime = 0
        var lastPct = -1

        let flushChunk: (Data) throws -> Void = { data in
            guard !data.isEmpty else { return }
            downloaded += Int64(data.count)
            if downloaded > maxPackageBytes {
                throw UpdaterError.packageTooLarge(downloaded)
            }
            try fileHandle.write(contentsOf: data)
            hasher.update(data: data)

            if let onProgress {
                let pct = totalBytes > 0 ? min(100, Int((downloaded * 100) / totalBytes)) : 0
                let now = CFAbsoluteTimeGetCurrent()
                if pct != lastPct || (now - lastReportTime) >= 0.12 {
                    lastPct = pct
                    lastReportTime = now
                    onProgress(downloaded, totalBytes)
                }
            }
        }

        do {
            for try await byte in asyncBytes {
                try Task.checkCancellation()
                chunk.append(byte)
                if chunk.count >= 64 * 1024 {
                    try flushChunk(chunk)
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            if !chunk.isEmpty {
                try flushChunk(chunk)
                chunk.removeAll(keepingCapacity: true)
            }
            try fileHandle.synchronize()
            try fileHandle.close()
        } catch is CancellationError {
            cleanupPart()
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            cleanupPart()
            throw CancellationError()
        } catch let updErr as UpdaterError {
            cleanupPart()
            throw updErr
        } catch {
            cleanupPart()
            throw UpdaterError.networkFailure("下载更新包中断: \(error.localizedDescription)")
        }

        if let expected = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines),
           !expected.isEmpty {
            let digest = hasher.finalize()
            let actualHex = digest.map { String(format: "%02x", $0) }.joined()
            if actualHex.caseInsensitiveCompare(expected) != .orderedSame {
                try? fm.removeItem(at: partURL)
                throw UpdaterError.checksumMismatch(expected: expected.lowercased(), actual: actualHex)
            }
        }

        try? fm.removeItem(at: destinationURL)
        do {
            try fm.moveItem(at: partURL, to: destinationURL)
        } catch {
            try? fm.removeItem(at: partURL)
            throw UpdaterError.networkFailure("保存更新包失败: \(error.localizedDescription)")
        }

        onProgress?(downloaded, downloaded)
    }
}
