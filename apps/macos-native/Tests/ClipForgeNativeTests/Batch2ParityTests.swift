import XCTest
import AppKit
@testable import ClipForgeNative

final class Batch2ParityTests: XCTestCase {
    // MARK: - 工具

    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipforge-batch2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func makeWatcher(_ pasteboard: NSPasteboard) -> ClipboardWatcher {
        let watcher = ClipboardWatcher(pasteboard: pasteboard)
        watcher.frontmostAppProvider = { ("com.test.ok", "TestApp") }
        return watcher
    }

    // MARK: - 剪贴板隐私与防自采

    func testWatcherSkipsConcealedBlacklistedAndSensitive() {
        let pb = NSPasteboard(name: NSPasteboard.Name("cf.batch2.priv.\(UUID().uuidString)"))
        var captured: [String] = []
        var settings = ClipboardWatcherSettings()
        settings.captureSensitive = false
        settings.ignoreConcealed = true
        settings.excludedBundleIDs = ["com.test.blocked"]
        let watcher = makeWatcher(pb)
        watcher.settingsProvider = { settings }
        watcher.onChange = { captured.append($0.content) }

        pb.clearContents()
        pb.declareTypes([.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")], owner: nil)
        pb.setString("hidden-secret", forType: .string)
        watcher.poll()
        XCTAssertTrue(captured.isEmpty)

        watcher.frontmostAppProvider = { ("com.test.blocked", "BlockedApp") }
        pb.clearContents()
        pb.setString("blocked-app-text", forType: .string)
        watcher.poll()
        XCTAssertTrue(captured.isEmpty)

        watcher.frontmostAppProvider = { ("com.test.ok", "TestApp") }
        pb.clearContents()
        pb.setString("token sk-secret-value", forType: .string)
        watcher.poll()
        XCTAssertTrue(captured.isEmpty)

        pb.clearContents()
        pb.setString("normal clipboard text", forType: .string)
        watcher.poll()
        XCTAssertEqual(captured, ["normal clipboard text"])
    }

    func testWatcherFingerprintSwallowsOnlySelfWrites() {
        let pb = NSPasteboard(name: NSPasteboard.Name("cf.batch2.fp.\(UUID().uuidString)"))
        var captured: [String] = []
        let watcher = makeWatcher(pb)
        watcher.onChange = { captured.append($0.content) }

        pb.clearContents()
        pb.setString("self-write-1", forType: .string)
        watcher.markSelfWrite()
        watcher.poll()
        pb.clearContents()
        pb.setString("self-write-2", forType: .string)
        watcher.markSelfWrite()
        watcher.poll()
        XCTAssertTrue(captured.isEmpty)

        pb.clearContents()
        pb.setString("user-copy-after-self", forType: .string)
        watcher.poll()
        XCTAssertEqual(captured, ["user-copy-after-self"])
    }

    // MARK: - 回环校验 / Apple 能力 / 开机自启防护

    func testLoopbackURLGuardOnlyAllowsLoopback() {
        XCTAssertTrue(LocalGatewayProbe.isLoopbackURL("http://127.0.0.1:11434/v1"))
        XCTAssertTrue(LocalGatewayProbe.isLoopbackURL("http://localhost:1234/v1"))
        XCTAssertTrue(LocalGatewayProbe.isLoopbackURL("http://[::1]:3425/v1"))
        XCTAssertFalse(LocalGatewayProbe.isLoopbackURL("https://api.example.com/v1"))
        XCTAssertFalse(LocalGatewayProbe.isLoopbackURL("http://127.0.0.1.evil.com/v1"))
        XCTAssertFalse(LocalGatewayProbe.isLoopbackURL("http://169.254.169.254/latest/meta-data"))
        XCTAssertFalse(LocalGatewayProbe.isLoopbackURL("file:///etc/passwd"))
        XCTAssertFalse(LocalGatewayProbe.isLoopbackURL("http://user@127.0.0.1:11434/v1"))
    }

    func testAppleCapabilitiesAndAutostartGuards() {
        XCTAssertTrue(AppleCapabilities.detectLanguage("Hello world, this is a simple English sentence.")?.hasPrefix("en") ?? false)
        XCTAssertTrue(AppleCapabilities.detectLanguage("今天天气很好，我们一起去公园散步。")?.hasPrefix("zh") ?? false)
        XCTAssertTrue(AppleCapabilities.isVisionOCRAvailable)
        XCTAssertTrue(AppleCapabilities.isTranslationFrameworkAvailable)
        XCTAssertFalse(AppleCapabilities.translationFrameworkLabel.isEmpty)
        XCTAssertTrue(AutostartService.isUnsupportedBundlePath("/tmp/project/.build/release/ClipForgeNative"))
        XCTAssertFalse(AutostartService.isUnsupportedBundlePath("/Applications/ClipForge.app"))
        XCTAssertNotNil(AppAssets.appIcon())
        XCTAssertNotNil(AppAssets.resourceURL(named: "MenuBarTemplate", ext: "png"))
        XCTAssertEqual(
            AutostartService.setEnabled(true),
            .debugBuildUnsupported(AutostartService.debugBuildMessage)
        )
    }

    // MARK: - 新 Rust FFI 端到端闭环

    func testPlatformFFIEndToEnd() throws {
        try withTempDir { dir in
            let client = RustCoreClient.shared
            let db = dir.appendingPathComponent("clips.db").path
            let alpha = try XCTUnwrap(try client.clipsUpsert(dbPath: db, content: "alpha clip").clip)
            let beta = try XCTUnwrap(try client.clipsUpsert(dbPath: db, content: "beta clip").clip)

            XCTAssertEqual(try client.clipsDelete(dbPath: db, id: alpha.id).deleted, true)
            let trash = try client.clipsTrashList(dbPath: db)
            XCTAssertEqual(trash.total, 1)
            XCTAssertEqual(trash.clips.first?.id, alpha.id)
            XCTAssertTrue(try client.clipsRestore(dbPath: db, id: alpha.id).restored)
            XCTAssertEqual(try client.clipsTrashList(dbPath: db).total, 0)
            _ = try client.clipsDelete(dbPath: db, id: beta.id)
            XCTAssertEqual(try client.clipsEmptyTrash(dbPath: db).purged, 1)

            let exportPath = dir.appendingPathComponent("export.json").path
            let exported = try client.clipsExportJSON(dbPath: db, outputPath: exportPath)
            XCTAssertEqual(exported.count, 1)
            XCTAssertTrue(FileManager.default.fileExists(atPath: exportPath))
            let backup = try client.clipsBackup(
                dbPath: db, backupDir: dir.appendingPathComponent("backups").path, keepCount: 3
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
            XCTAssertGreaterThanOrEqual(backup.kept, 1)

            let gamma = try client.clipsImportJSON(dbPath: db, json: #"[{"content":"gamma clip"}]"#)
            XCTAssertEqual(gamma.imported, 1)
            let gammaAgain = try client.clipsImportJSON(dbPath: db, json: #"[{"content":"gamma clip"}]"#)
            XCTAssertEqual(gammaAgain.skipped, 1)
            let cleanup = try client.clipsCleanup(dbPath: db, maxItems: 1, retentionDays: 30)
            XCTAssertGreaterThanOrEqual(cleanup.softDeleted, 1)

            let logDir = dir.appendingPathComponent("logs").path
            _ = try client.logAppend(
                plugin: "ocr", action: "recognize", engine: "vision",
                status: "ok", durationMs: 120, logDir: logDir
            )
            _ = try client.logAppend(
                plugin: "llm", action: "dispatch", engine: "ollama",
                status: "error", durationMs: 300, errorCode: "timeout",
                detail: "token sk-secret-should-redact", logDir: logDir
            )
            let recent = try client.logRecent(limit: 10, logDir: logDir)
            XCTAssertEqual(recent.count, 2)
            XCTAssertEqual(recent.stats.total, 2)
            XCTAssertEqual(recent.stats.errors, 1)
            XCTAssertEqual(recent.stats.p50Ms, 210)
            XCTAssertEqual(recent.stats.p95Ms, 300)
            XCTAssertFalse(recent.entries.contains { ($0.detail ?? "").contains("sk-secret-should-redact") })

            let configPath = dir.appendingPathComponent("app-config.json").path
            let doctor = try client.pluginsDoctor(path: configPath)
            XCTAssertEqual(doctor.total, 5)
            XCTAssertEqual(doctor.plugins.count, 5)
            XCTAssertEqual(try client.pluginsList().count, 5)
            XCTAssertGreaterThanOrEqual(try client.localGateways().count, 3)
            XCTAssertTrue(try client.isLoopbackURL("http://127.0.0.1:11434/v1"))
            XCTAssertFalse(try client.isLoopbackURL("https://api.example.com/v1"))

            let cachePath = dir.appendingPathComponent("translate-cache.db").path
            let prep = try client.translatePrepare(
                text: "Hello {{name}}", targetLang: "zh-CN", model: "test",
                cacheDbPath: cachePath, useCache: false
            )
            XCTAssertFalse(prep.skip)
            let finish = try client.translateFinish(
                translated: "你好 {{__CF0__}}", original: "Hello {{name}}",
                placeholders: prep.placeholders ?? [], model: "test",
                targetLang: "zh-CN", cacheKey: prep.cacheKey, cacheDbPath: cachePath, writeCache: false
            )
            XCTAssertTrue(finish.valid)
            XCTAssertEqual(finish.text, "你好 {{name}}")
        }
    }
}
