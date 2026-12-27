import Foundation
import CryptoKit
import AppKit

/// 自动更新状态机阶段（供设置页渲染进度条、校验态与错误重试）。
enum AutoUpdateStage: Equatable, Sendable {
    /// 空闲态。
    case idle
    /// 流式下载中（进度 0...1，总字节未知时为 nil）。
    case downloading(progress: Double, received: Int64, total: Int64?)
    /// 正在校验 SHA-256 摘要或代码签名。
    case verifying
    /// 正在使用 `ditto` 解压更新包。
    case extracting
    /// 已通过全部校验，等待用户确认安装并重启。
    case readyToInstall(stagedAppURL: URL, version: String, targetAppURL: URL)
    /// 正在拉起替换脚本并准备退出当前进程。
    case installing
    /// 任一环节失败（fail-closed，旧包完好无损）。
    case failed(reason: String)
}

/// 自动更新错误枚举：全部遵循 fail-closed 原则，提供明确中文错误文案。
enum AutoUpdateError: LocalizedError, Equatable {
    case missingZipAsset
    case invalidDownloadURL
    case httpStatus(Int)
    case missingSHA256
    case sha256Mismatch(expected: String, actual: String)
    case extractFailed(String)
    case appBundleNotFound
    case bundleIDMismatch(expected: String, actual: String)
    case versionMismatch(expected: String, actual: String)
    case codeSignInvalid(String)
    case authorityMismatch(expected: String, actual: String)
    case installTargetInvalid(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .missingZipAsset:
            return "未找到适用于当前架构的 .zip 更新包，请前往 Release 页手动下载"
        case .invalidDownloadURL:
            return "更新包下载地址无效"
        case .httpStatus(let code):
            return "下载失败（HTTP \(code)）"
        case .missingSHA256:
            return "缺少有效的 SHA-256 校验值，已拒绝更新（fail-closed）"
        case .sha256Mismatch(let expected, let actual):
            return "SHA-256 校验失败（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…），已删除下载包"
        case .extractFailed(let detail):
            return "解压更新包失败：\(detail)"
        case .appBundleNotFound:
            return "更新包内未找到有效的 .app 应用"
        case .bundleIDMismatch(let expected, let actual):
            return "Bundle ID 不匹配（期望 \(expected)，实际 \(actual)），已拒绝安装"
        case .versionMismatch(let expected, let actual):
            return "应用版本不匹配（期望 \(expected)，实际 \(actual)），已拒绝安装"
        case .codeSignInvalid(let detail):
            return "代码签名校验失败：\(detail)"
        case .authorityMismatch(let expected, let actual):
            return "签发证书不一致（期望 \(expected)，实际 \(actual)），已拒绝安装以保护系统权限"
        case .installTargetInvalid(let detail):
            return "安装目标无效：\(detail)"
        case .cancelled:
            return "已取消更新"
        }
    }
}

/// 低成本 GitHub Releases 自动更新核心（零第三方依赖）：
/// 流式下载 `.zip` → CryptoKit SHA-256 强制校验 → `ditto` 安全解压 →
/// Bundle ID / 版本 / `codesign --verify --deep --strict` 校验 → 废纸篓备份原子替换与回滚重启。
enum AutoUpdater {
    /// 默认期望的 Bundle Identifier。
    static let defaultBundleID = "dev.clipforge.native"

    /// 默认下载与暂存根目录（位于用户缓存目录，避免污染仓库与 `/Applications`）。
    static func defaultCacheRoot() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/ClipForgeNative/updates", isDirectory: true)
    }

    /// 默认安装目标路径：若当前正在从 `.app` 运行则原地更新该包，否则指向 `/Applications/ClipForge.app`。
    static func defaultTargetAppURL() -> URL {
        if Bundle.main.bundleURL.pathExtension.lowercased() == "app" {
            return Bundle.main.bundleURL
        }
        return URL(fileURLWithPath: "/Applications/ClipForge.app", isDirectory: true)
    }

    /// 人性化字节数格式化（如 `7.1 MB`、`512 KB`）。
    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    /// 使用 `CryptoKit.SHA256` 以 64 KB 分块流式计算文件 SHA-256（避免大包整块读入内存）。
    static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 强制校验文件 SHA-256：缺失/格式非法抛 `.missingSHA256`，不匹配抛 `.sha256Mismatch`（fail-closed）。
    static func verifySHA256(fileURL: URL, expectedHex: String?) throws {
        guard let expected = UpdateChecker.normalizeSHA256(expectedHex) else {
            throw AutoUpdateError.missingSHA256
        }
        let actual = try sha256Hex(of: fileURL)
        if actual != expected {
            throw AutoUpdateError.sha256Mismatch(expected: expected, actual: actual)
        }
    }

    /// 使用 `/usr/bin/ditto -x -k` 安全解压 `.zip`（保留符号链接、可执行位与签名扩展属性），并返回唯一 `.app` 路径。
    static func extractZip(_ zipURL: URL, to destinationDir: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationDir.path) {
            try fm.removeItem(at: destinationDir)
        }
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let result = runTool("/usr/bin/ditto", arguments: ["-x", "-k", zipURL.path, destinationDir.path])
        guard result.status == 0 else {
            throw AutoUpdateError.extractFailed(result.combinedOutput.isEmpty ? "退出码 \(result.status)" : result.combinedOutput)
        }
        let candidates = findAppBundles(under: destinationDir, maxDepth: 2)
        guard candidates.count == 1, let appURL = candidates.first else {
            throw AutoUpdateError.appBundleNotFound
        }
        return appURL
    }

    /// 校验解压后的 `.app`：`CFBundleIdentifier`、可选语义版本号、`codesign --verify --deep --strict`、可选签发证书 `Authority=`。
    static func verifyAppBundle(
        at appURL: URL,
        expectedBundleID: String = defaultBundleID,
        expectedVersion: String? = nil,
        expectedAuthority: String? = nil
    ) throws {
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AutoUpdateError.appBundleNotFound
        }
        let actualBundleID = (plist["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if actualBundleID != expectedBundleID {
            throw AutoUpdateError.bundleIDMismatch(expected: expectedBundleID, actual: actualBundleID)
        }
        if let expectedVersion, !expectedVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let actualVersion = (plist["CFBundleShortVersionString"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if actualVersion.isEmpty || UpdateChecker.compareVersions(actualVersion, expectedVersion) != .orderedSame {
                throw AutoUpdateError.versionMismatch(expected: expectedVersion, actual: actualVersion)
            }
        }
        let verify = runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path])
        guard verify.status == 0 else {
            throw AutoUpdateError.codeSignInvalid(verify.combinedOutput.isEmpty ? "签名无效" : verify.combinedOutput)
        }
        if let expectedAuthority, !expectedAuthority.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let actualAuthority = currentAuthority(of: appURL) ?? "(无签发证书)"
            if actualAuthority != expectedAuthority {
                throw AutoUpdateError.authorityMismatch(expected: expectedAuthority, actual: actualAuthority)
            }
        }
    }

    /// 提取指定 `.app` 签名的首个 `Authority=` 字段（无则返回 nil）。
    static func currentAuthority(of appURL: URL) -> String? {
        let info = runTool("/usr/bin/codesign", arguments: ["-dvv", appURL.path])
        for line in info.combinedOutput.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Authority=") {
                let value = String(trimmed.dropFirst("Authority=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    /// 生成 POSIX shell 安全单引号转义字符串。
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 生成带废纸篓备份与自动回滚的独立替换脚本（供当前进程退出后执行）。
    static func buildInstallScript(
        pid: Int32,
        stagedApp: URL,
        targetApp: URL,
        backupDir: URL,
        relaunch: Bool
    ) -> String {
        let targetName = targetApp.deletingPathExtension().lastPathComponent
        let relaunchLine = relaunch ? "open -n \"$TARGET\" >/dev/null 2>&1 || true" : "true"
        return """
        #!/bin/sh
        set -eu

        OLD_PID=\(pid)
        STAGED=\(shellQuote(stagedApp.path))
        TARGET=\(shellQuote(targetApp.path))
        BACKUP_DIR=\(shellQuote(backupDir.path))
        TARGET_NAME=\(shellQuote(targetName))

        # 1. 等待旧进程退出（最多 15 秒）
        COUNT=0
        while [ "$OLD_PID" -gt 0 ] && kill -0 "$OLD_PID" 2>/dev/null; do
          COUNT=$((COUNT + 1))
          if [ "$COUNT" -ge 60 ]; then
            break
          fi
          sleep 0.25
        done

        # 2. 前置校验：新包必须存在，否则绝不触碰旧包
        if [ ! -d "$STAGED" ]; then
          echo "error: staged app not found: $STAGED" >&2
          exit 2
        fi

        mkdir -p "$BACKUP_DIR"
        mkdir -p "$(dirname "$TARGET")"

        TS="$(date +%Y%m%d-%H%M%S)"
        BACKUP=""
        if [ -d "$TARGET" ]; then
          BACKUP="$BACKUP_DIR/${TARGET_NAME}-prev-${TS}.app"
          if [ -e "$BACKUP" ]; then
            BACKUP="$BACKUP_DIR/${TARGET_NAME}-prev-${TS}-$$.app"
          fi
          mv "$TARGET" "$BACKUP"
        fi

        # 3. 原子移入新包；若失败立刻将旧包恢复回原位
        if ! mv "$STAGED" "$TARGET"; then
          if [ -n "$BACKUP" ] && [ -d "$BACKUP" ]; then
            mv "$BACKUP" "$TARGET" || true
          fi
          echo "error: failed to move staged app into place" >&2
          exit 3
        fi

        # 4. 刷新 LaunchServices 与图标缓存并按需重启
        touch "$TARGET" 2>/dev/null || true
        LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if [ -x "$LSREGISTER" ]; then
          "$LSREGISTER" -f "$TARGET" >/dev/null 2>&1 || true
        fi
        STAGE_PARENT="$(dirname "$STAGED")"
        rmdir "$STAGE_PARENT" 2>/dev/null || true
        \(relaunchLine)
        """
    }

    /// 执行完整准备流程：选包 → 解析 SHA-256 → 流式下载 → 强制校验 → 解压 → 验签验身份。
    /// 任一环节失败立刻删除临时文件/暂存目录并抛出 `AutoUpdateError`。
    static func downloadAndPrepare(
        release: UpdateRelease,
        expectedBundleID: String = defaultBundleID,
        requireMatchingAuthority: Bool = false,
        targetAppURL: URL = defaultTargetAppURL(),
        cacheRoot: URL = defaultCacheRoot(),
        proxyURL: String? = nil,
        onStage: @MainActor @escaping (AutoUpdateStage) -> Void
    ) async throws -> URL {
        guard let asset = release.preferredZipAsset() else {
            throw AutoUpdateError.missingZipAsset
        }
        guard let scheme = asset.url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw AutoUpdateError.invalidDownloadURL
        }

        // 先确定预期 SHA-256：缺失时直接在大包下载前 fail-closed。
        let expectedSHA256 = try await resolveExpectedSHA256(
            asset: asset,
            checksumsURL: release.checksumsURL,
            proxyURL: proxyURL
        )

        let safeVersion = release.version.replacingOccurrences(of: "/", with: "_")
        let workDir = cacheRoot.appendingPathComponent(safeVersion, isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: workDir.path) {
            try? fm.removeItem(at: workDir)
        }
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        let zipURL = workDir.appendingPathComponent(asset.name)
        let stageDir = workDir.appendingPathComponent("extracted", isDirectory: true)

        do {
            try await streamDownload(
                from: asset.url,
                to: zipURL,
                expectedSize: asset.size,
                proxyURL: proxyURL,
                onStage: onStage
            )

            await onStage(.verifying)
            try Task.checkCancellation()
            try verifySHA256(fileURL: zipURL, expectedHex: expectedSHA256)

            await onStage(.extracting)
            try Task.checkCancellation()
            let stagedApp = try extractZip(zipURL, to: stageDir)

            await onStage(.verifying)
            let expectedAuthority = requireMatchingAuthority ? currentAuthority(of: targetAppURL) : nil
            try verifyAppBundle(
                at: stagedApp,
                expectedBundleID: expectedBundleID,
                expectedVersion: release.version,
                expectedAuthority: expectedAuthority
            )
            try? fm.removeItem(at: zipURL)
            await onStage(.readyToInstall(stagedAppURL: stagedApp, version: release.version, targetAppURL: targetAppURL))
            return stagedApp
        } catch is CancellationError {
            try? fm.removeItem(at: workDir)
            throw AutoUpdateError.cancelled
        } catch let error as AutoUpdateError {
            try? fm.removeItem(at: workDir)
            throw error
        } catch {
            try? fm.removeItem(at: workDir)
            throw error
        }
    }

    /// 写出独立替换脚本并以后台进程拉起，随后调用 `terminate` 优雅退出当前 App。
    static func launchInstallerAndTerminate(
        stagedAppURL: URL,
        targetAppURL: URL = defaultTargetAppURL(),
        backupDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true),
        relaunch: Bool = true,
        terminate: () -> Void = { NSApp.terminate(nil) }
    ) throws {
        guard targetAppURL.pathExtension.lowercased() == "app" else {
            throw AutoUpdateError.installTargetInvalid(targetAppURL.path)
        }
        guard FileManager.default.fileExists(atPath: stagedAppURL.path) else {
            throw AutoUpdateError.appBundleNotFound
        }
        let script = buildInstallScript(
            pid: ProcessInfo.processInfo.processIdentifier,
            stagedApp: stagedAppURL,
            targetApp: targetAppURL,
            backupDir: backupDir,
            relaunch: relaunch
        )
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipforge-apply-update-\(UUID().uuidString).sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [scriptURL.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        terminate()
    }

    private static func resolveExpectedSHA256(
        asset: UpdateAsset,
        checksumsURL: URL?,
        proxyURL: String?
    ) async throws -> String {
        if let direct = UpdateChecker.normalizeSHA256(asset.sha256) {
            return direct
        }
        guard let checksumsURL else {
            throw AutoUpdateError.missingSHA256
        }
        let session = LocalGatewayProbe.makeSession(targetURL: checksumsURL, proxyURL: proxyURL, timeout: 15)
        var request = URLRequest(url: checksumsURL)
        request.httpMethod = "GET"
        request.setValue("ClipForgeNative", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8),
              let parsed = UpdateChecker.parseSHA256SUMS(text: text, assetName: asset.name) else {
            throw AutoUpdateError.missingSHA256
        }
        return parsed
    }

    private static func streamDownload(
        from url: URL,
        to destination: URL,
        expectedSize: Int64?,
        proxyURL: String?,
        onStage: @MainActor @escaping (AutoUpdateStage) -> Void
    ) async throws {
        let session = LocalGatewayProbe.makeSession(targetURL: url, proxyURL: proxyURL, timeout: 180)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("ClipForgeNative", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AutoUpdateError.httpStatus(http.statusCode)
        }
        let totalFromHeader = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        let totalBytes = totalFromHeader ?? expectedSize

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var received: Int64 = 0
        var lastReport = Date.distantPast
        var lastPercent = -1.0

        await onStage(.downloading(progress: 0, received: 0, total: totalBytes))
        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                let progress = totalBytes.map { $0 > 0 ? min(1.0, Double(received) / Double($0)) : 0 } ?? 0
                let now = Date()
                if now.timeIntervalSince(lastReport) >= 0.1 || (progress - lastPercent) >= 0.02 {
                    lastReport = now
                    lastPercent = progress
                    await onStage(.downloading(progress: progress, received: received, total: totalBytes))
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
        }
        let finalProgress = totalBytes.map { $0 > 0 ? min(1.0, Double(received) / Double($0)) : 1.0 } ?? 1.0
        await onStage(.downloading(progress: finalProgress, received: received, total: totalBytes))
    }

    private static func findAppBundles(under root: URL, maxDepth: Int) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth,
                  let entries = try? fm.contentsOfDirectory(
                      at: dir,
                      includingPropertiesForKeys: [.isDirectoryKey],
                      options: [.skipsHiddenFiles]
                  ) else { return }
            for entry in entries {
                if entry.lastPathComponent == "__MACOSX" { continue }
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                if entry.pathExtension.lowercased() == "app" {
                    found.append(entry)
                } else {
                    walk(entry, depth: depth + 1)
                }
            }
        }
        walk(root, depth: 0)
        return found.sorted { $0.path < $1.path }
    }

    private static func runTool(_ executable: String, arguments: [String]) -> (status: Int32, combinedOutput: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (process.terminationStatus, text)
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}
