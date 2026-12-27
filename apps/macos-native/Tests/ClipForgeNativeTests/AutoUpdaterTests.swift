import XCTest
import CryptoKit
@testable import ClipForgeNative

/// 低成本 GitHub Releases 自动更新闭环单测：覆盖清单解析、API 回退、SHA-256 fail-closed、
/// 本地回环 HTTP 端到端下载与拒收、原子替换脚本与失败回滚（零公网依赖）。
final class AutoUpdaterTests: XCTestCase {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func testParseManifestAndSelectPreferredZipAsset() throws {
        let validHex = String(repeating: "a", count: 64)
        let json = """
        {
          "version": "2.1.0",
          "build": "12",
          "publishedAt": "2026-12-27T14:00:00Z",
          "notes": "支持自动更新",
          "releaseURL": "https://github.com/embaobao/clipforge/releases/tag/v2.1.0",
          "assets": [
            { "name": "ClipForge-2.1.0.dmg", "arch": "arm64", "kind": "dmg", "url": "https://example.com/a.dmg", "size": 100, "sha256": "\(validHex)" },
            { "name": "ClipForge-2.1.0-bad.zip", "arch": "arm64", "kind": "zip", "url": "file:///etc/passwd", "size": 10 },
            { "name": "ClipForge-2.1.0-x64.zip", "arch": "x86_64", "kind": "zip", "url": "https://example.com/x64.zip", "size": 200, "sha256": "\(validHex)" },
            { "name": "ClipForge-2.1.0-universal.zip", "arch": "universal", "kind": "zip", "url": "https://example.com/uni.zip", "size": 300, "sha256": "\(validHex)" },
            { "name": "ClipForge-2.1.0-arm64.zip", "arch": "arm64", "kind": "zip", "url": "https://example.com/arm64.zip", "size": 250, "sha256": "SHA256:\(validHex)" }
          ]
        }
        """.data(using: .utf8)!

        let release = try XCTUnwrap(UpdateChecker.parseManifest(data: json))
        XCTAssertEqual(release.version, "2.1.0")
        XCTAssertEqual(release.build, "12")
        XCTAssertEqual(release.notes, "支持自动更新")
        XCTAssertEqual(release.preferredZipAsset(for: "arm64")?.name, "ClipForge-2.1.0-arm64.zip")
        XCTAssertEqual(release.preferredZipAsset(for: "arm64")?.sha256, validHex)
        XCTAssertEqual(release.preferredZipAsset(for: "x86_64")?.name, "ClipForge-2.1.0-x64.zip")
        XCTAssertEqual(release.preferredZipAsset(for: "riscv64")?.name, "ClipForge-2.1.0-universal.zip")
    }

    func testParseGitHubReleaseWithDigestAndChecksumsAsset() throws {
        let validHex = String(repeating: "b", count: 64)
        let json = """
        {
          "tag_name": "v2.2.0",
          "body": "发布说明",
          "published_at": "2026-12-27T15:00:00Z",
          "html_url": "https://github.com/embaobao/clipforge/releases/tag/v2.2.0",
          "assets": [
            {
              "name": "ClipForge-2.2.0-arm64.zip",
              "browser_download_url": "https://github.com/embaobao/clipforge/releases/download/v2.2.0/ClipForge-2.2.0-arm64.zip",
              "size": 7400000,
              "digest": "sha256:\(validHex)"
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/embaobao/clipforge/releases/download/v2.2.0/SHA256SUMS.txt",
              "size": 96
            }
          ]
        }
        """.data(using: .utf8)!

        let release = try XCTUnwrap(UpdateChecker.parseGitHubRelease(data: json))
        XCTAssertEqual(release.version, "v2.2.0")
        XCTAssertEqual(release.checksumsURL?.lastPathComponent, "SHA256SUMS.txt")
        let asset = try XCTUnwrap(release.preferredZipAsset(for: "arm64"))
        XCTAssertEqual(asset.sha256, validHex)
        XCTAssertEqual(asset.size, 7_400_000)
    }

    func testParseSHA256SUMSAndNormalize() {
        let h1 = String(repeating: "1", count: 64)
        let h2 = String(repeating: "2", count: 64)
        let sums = """
        # comment
        \(h1)  ClipForge-2.1.0-arm64.zip
        \(h2) *dir/ClipForge-2.1.0-x86_64.zip
        not-a-hash  ClipForge-2.1.0-bad.zip
        """
        XCTAssertEqual(UpdateChecker.parseSHA256SUMS(text: sums, assetName: "ClipForge-2.1.0-arm64.zip"), h1)
        XCTAssertEqual(UpdateChecker.parseSHA256SUMS(text: sums, assetName: "ClipForge-2.1.0-x86_64.zip"), h2)
        XCTAssertNil(UpdateChecker.parseSHA256SUMS(text: sums, assetName: "ClipForge-2.1.0-bad.zip"))
        XCTAssertNil(UpdateChecker.parseSHA256SUMS(text: sums, assetName: "arm64.zip"))
        XCTAssertNil(UpdateChecker.normalizeSHA256("abcd"))
        XCTAssertNil(UpdateChecker.normalizeSHA256(String(repeating: "z", count: 64)))
        XCTAssertEqual(UpdateChecker.normalizeSHA256(" SHA256:\(h1.uppercased()) "), h1)
    }

    func testConfiguredEndpointsPreferenceAndCustomOverride() {
        let suite = "cf.updater.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(
            UpdateChecker.configuredEndpoints(defaults),
            [UpdateChecker.defaultManifestEndpoint, UpdateChecker.defaultEndpoint]
        )
        defaults.set("http://127.0.0.1:18080/update-manifest.json", forKey: UpdateChecker.endpointDefaultsKey)
        XCTAssertEqual(
            UpdateChecker.configuredEndpoints(defaults),
            ["http://127.0.0.1:18080/update-manifest.json"]
        )
    }

    func testVerifySHA256FailClosed() throws {
        let dir = try makeTempDir("cf-sha")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("payload.bin")
        let data = Data("clipforge-auto-update".utf8)
        try data.write(to: file)
        let good = sha256Hex(data)

        XCTAssertNoThrow(try AutoUpdater.verifySHA256(fileURL: file, expectedHex: good))
        XCTAssertThrowsError(try AutoUpdater.verifySHA256(fileURL: file, expectedHex: nil)) { error in
            XCTAssertEqual(error as? AutoUpdateError, .missingSHA256)
        }
        let wrong = String(repeating: "0", count: 64)
        XCTAssertThrowsError(try AutoUpdater.verifySHA256(fileURL: file, expectedHex: wrong)) { error in
            XCTAssertEqual(error as? AutoUpdateError, .sha256Mismatch(expected: wrong, actual: good))
        }
    }

    func testLoopbackHTTPCheckAndDownloadFailClosed() async throws {
        let dir = try makeTempDir("cf-http")
        defer { try? FileManager.default.removeItem(at: dir) }
        let goodPayload = Data("fake-zip-payload-good".utf8)
        let goodHash = sha256Hex(goodPayload)
        var tamperedPayload = goodPayload
        tamperedPayload[0] ^= 0xFF
        try tamperedPayload.write(to: dir.appendingPathComponent("tampered.zip"))

        let script = """
        import functools, http.server, json, os, sys
        root = sys.argv[1]
        handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=root)
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        print(server.server_address[1], flush=True)
        server.serve_forever()
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", script, dir.path]
        let stdout = Pipe()
        proc.standardOutput = stdout
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        defer { proc.terminate() }

        let portLine = String(data: stdout.fileHandleForReading.availableData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let port = try XCTUnwrap(Int(portLine), "未能读取本地测试端口：\(portLine)")
        let manifestURL = dir.appendingPathComponent("update-manifest.json")
        let manifest = """
        {
          "version": "9.9.9",
          "releaseURL": "http://127.0.0.1:\(port)/release",
          "assets": [
            {
              "name": "tampered.zip",
              "arch": "\(UpdateChecker.currentArch)",
              "kind": "zip",
              "url": "http://127.0.0.1:\(port)/tampered.zip",
              "size": \(tamperedPayload.count),
              "sha256": "\(goodHash)"
            }
          ]
        }
        """
        try manifest.write(to: manifestURL, atomically: true, encoding: .utf8)

        let checkResult = await UpdateChecker.checkRelease(
            currentVersion: "2.0",
            endpoint: "http://127.0.0.1:\(port)/update-manifest.json",
            timeout: 5
        )
        guard case .updateAvailable(let release) = checkResult else {
            return XCTFail("期望 updateAvailable，实际 \(checkResult)")
        }
        XCTAssertEqual(release.version, "9.9.9")

        // 1) 篡改的 zip 必须在 SHA-256 校验阶段拒绝，并清理下载目录
        let cacheRoot = dir.appendingPathComponent("cache", isDirectory: true)
        do {
            _ = try await AutoUpdater.downloadAndPrepare(
                release: release,
                cacheRoot: cacheRoot,
                onStage: { _ in }
            )
            XCTFail("篡改 zip 必须被拒绝")
        } catch let error as AutoUpdateError {
            XCTAssertEqual(error, .sha256Mismatch(expected: goodHash, actual: sha256Hex(tamperedPayload)))
            XCTAssertFalse(FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent("9.9.9").path))
        }

        // 2) 缺少 sha256 且无 SHA256SUMS.txt 必须在下载前 fail-closed
        let noShaRelease = UpdateRelease(
            version: "9.9.9",
            build: nil,
            publishedAt: nil,
            notes: nil,
            releaseURL: URL(string: "http://127.0.0.1:\(port)/release")!,
            assets: [
                UpdateAsset(
                    name: "tampered.zip",
                    arch: UpdateChecker.currentArch,
                    kind: "zip",
                    url: URL(string: "http://127.0.0.1:\(port)/tampered.zip")!,
                    size: nil,
                    sha256: nil
                )
            ],
            checksumsURL: nil
        )
        do {
            _ = try await AutoUpdater.downloadAndPrepare(
                release: noShaRelease,
                cacheRoot: cacheRoot,
                onStage: { _ in }
            )
            XCTFail("缺失 sha256 必须被拒绝")
        } catch let error as AutoUpdateError {
            XCTAssertEqual(error, .missingSHA256)
        }
    }

    func testInstallScriptSwapAndRollbackInTempDir() throws {
        let dir = try makeTempDir("cf-swap")
        defer { try? FileManager.default.removeItem(at: dir) }
        let backupDir = dir.appendingPathComponent("backup", isDirectory: true)
        let targetApp = dir.appendingPathComponent("install/ClipForge.app", isDirectory: true)
        let stagedApp = dir.appendingPathComponent("stage/ClipForge.app", isDirectory: true)
        let fm = FileManager.default

        try fm.createDirectory(at: targetApp, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: targetApp.appendingPathComponent("marker.txt"))
        try fm.createDirectory(at: stagedApp, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: stagedApp.appendingPathComponent("marker.txt"))

        // 正常原子替换：旧包进入 backupDir，新包就位于 targetApp
        let okScript = AutoUpdater.buildInstallScript(
            pid: 0,
            stagedApp: stagedApp,
            targetApp: targetApp,
            backupDir: backupDir,
            relaunch: false
        )
        let okScriptURL = dir.appendingPathComponent("swap-ok.sh")
        try okScript.write(to: okScriptURL, atomically: true, encoding: .utf8)
        let okStatus = runShell(okScriptURL.path)
        XCTAssertEqual(okStatus, 0)
        XCTAssertEqual(try String(contentsOf: targetApp.appendingPathComponent("marker.txt"), encoding: .utf8), "new")
        let backups = try fm.contentsOfDirectory(atPath: backupDir.path)
        XCTAssertEqual(backups.count, 1)

        // 异常分支：stagedApp 缺失时退出非 0 且旧包完好保留
        let missingStaged = dir.appendingPathComponent("missing/ClipForge.app", isDirectory: true)
        let failScript = AutoUpdater.buildInstallScript(
            pid: 0,
            stagedApp: missingStaged,
            targetApp: targetApp,
            backupDir: backupDir,
            relaunch: false
        )
        let failScriptURL = dir.appendingPathComponent("swap-fail.sh")
        try failScript.write(to: failScriptURL, atomically: true, encoding: .utf8)
        let failStatus = runShell(failScriptURL.path)
        XCTAssertNotEqual(failStatus, 0)
        XCTAssertEqual(try String(contentsOf: targetApp.appendingPathComponent("marker.txt"), encoding: .utf8), "new")
    }

    private func runShell(_ path: String) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus
    }
}
