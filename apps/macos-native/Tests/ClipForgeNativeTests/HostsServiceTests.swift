import XCTest
@testable import ClipForgeNative

/// Hosts 设置页签登记、授权命令生成、剪贴板 Hosts 识别、注释切换与模型 JSON 对齐单测。
final class HostsServiceTests: XCTestCase {
    func testPrefsTabHostsRegistrationAndGrouping() {
        XCTAssertEqual(PrefsTab.hosts.title, "Hosts 管理")
        XCTAssertEqual(PrefsTab.hosts.group, .extensions)
        XCTAssertEqual(PrefsTab.hosts.icon, "network")
        XCTAssertEqual(PrefsTab.hosts.tintHex, "0EA5E9")
        XCTAssertEqual(PrefsTab(rawValue: "hosts"), .hosts)
        XCTAssertEqual(PrefsGroup.extensions.tabs.map(\.rawValue), ["gateway", "hosts", "agents"])
        XCTAssertEqual(PrefsTab(rawValue: "sync"), .permissions)
        XCTAssertEqual(PrefsTab(rawValue: "autostart"), .permissions)
        XCTAssertNil(PrefsTab(rawValue: "not-a-tab"))
    }

    func testGrantAndRevokeCommandsAndPathSanitization() {
        XCTAssertEqual(
            HostsAuthService.grantCommand(uid: 501, path: "/etc/hosts"),
            "chown 501:wheel /etc/hosts && chmod 644 /etc/hosts"
        )
        XCTAssertEqual(
            HostsAuthService.revokeCommand(path: "/etc/hosts"),
            "chown root:wheel /etc/hosts && chmod 644 /etc/hosts"
        )
        XCTAssertEqual(HostsAuthService.grantCommand(uid: 501, path: "/etc/hosts; rm -rf /"), "")
        XCTAssertEqual(HostsAuthService.grantCommand(uid: 501, path: "/etc/../etc/hosts"), "")
        XCTAssertEqual(HostsAuthService.revokeCommand(path: "/etc/hosts $(whoami)"), "")
        XCTAssertEqual(HostsAuthService.grantCommand(uid: 501, path: "etc/hosts"), "")
    }

    func testLooksLikeHostsSnippetPositiveSamples() {
        XCTAssertTrue(HostsAuthService.looksLikeHostsSnippet("127.0.0.1 local.example.com"))
        XCTAssertTrue(HostsAuthService.looksLikeHostsSnippet("# 开发环境\n::1 localhost\n10.0.0.2 a.dev b.dev # 注释\n"))
        XCTAssertTrue(HostsAuthService.looksLikeHostsSnippet("192.168.0.10 api.internal\n"))
    }

    func testLooksLikeHostsSnippetNegativeSamples() {
        XCTAssertFalse(HostsAuthService.looksLikeHostsSnippet(""))
        XCTAssertFalse(HostsAuthService.looksLikeHostsSnippet("   \n\t\n"))
        XCTAssertFalse(HostsAuthService.looksLikeHostsSnippet("https://example.com/path"))
        XCTAssertFalse(HostsAuthService.looksLikeHostsSnippet("1.2.3.4 https://example.com"))
        XCTAssertFalse(HostsAuthService.looksLikeHostsSnippet("这是一段普通的中文说明文字，不含 IP 与主机名。"))
        XCTAssertFalse(HostsAuthService.looksLikeHostsSnippet("999.1.1.1 bad.example.com"))
        XCTAssertFalse(HostsAuthService.looksLikeHostsSnippet("1.2.3.4 bad/host"))
        XCTAssertFalse(HostsAuthService.looksLikeHostsSnippet("127.0.0.1 good.example.com\nnot a hosts line"))
    }

    func testToggleCommentLinesRoundTrip() {
        let original = "127.0.0.1 a.dev\n::1 b.dev\n"
        let commented = HostsAuthService.toggleCommentLines(original)
        XCTAssertEqual(commented, "# 127.0.0.1 a.dev\n# ::1 b.dev\n")
        XCTAssertEqual(HostsAuthService.toggleCommentLines(commented), original)
        XCTAssertEqual(HostsAuthService.toggleCommentLines(""), "")
        XCTAssertEqual(HostsAuthService.toggleCommentLines("\n  \n"), "\n  \n")
    }

    func testHostProfileCodableCamelCase() throws {
        let profile = HostProfile(
            id: "p1", title: "开发环境", enabled: true, kind: "local",
            content: "127.0.0.1 a.dev", remoteUrl: "https://example.com/hosts.txt",
            updatedAt: "2026-12-29T00:00:00Z", updatedBy: "mcp"
        )
        let data = try JSONEncoder().encode(profile)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["remoteUrl"] as? String, "https://example.com/hosts.txt")
        XCTAssertEqual(object["updatedAt"] as? String, "2026-12-29T00:00:00Z")
        XCTAssertEqual(object["updatedBy"] as? String, "mcp")
        XCTAssertNil(object["remote_url"])
        let decoded = try JSONDecoder().decode(HostProfile.self, from: data)
        XCTAssertEqual(decoded, profile)
    }

    func testHostsStatusDecodesCamelCaseJSON() throws {
        let json = """
        {"writable":true,"owner":"embaobao","targetPath":"/etc/hosts","managedBlockPresent":true,
         "profileCount":2,"enabledCount":1,"backupCount":3,
         "lastAppliedAt":"2026-12-29T01:00:00Z","activeEntriesCount":5}
        """
        let status = try JSONDecoder().decode(HostsStatus.self, from: Data(json.utf8))
        XCTAssertTrue(status.writable)
        XCTAssertEqual(status.owner, "embaobao")
        XCTAssertEqual(status.targetPath, "/etc/hosts")
        XCTAssertTrue(status.managedBlockPresent)
        XCTAssertEqual(status.profileCount, 2)
        XCTAssertEqual(status.enabledCount, 1)
        XCTAssertEqual(status.backupCount, 3)
        XCTAssertEqual(status.lastAppliedAt, "2026-12-29T01:00:00Z")
        XCTAssertEqual(status.activeEntriesCount, 5)
    }

    func testCurrentOwnerAndWritableOnTemporaryFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipforge-hosts-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: url.path, contents: Data("127.0.0.1 localhost\n".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let result = HostsAuthService.currentOwnerAndWritable(path: url.path)
        XCTAssertEqual(result.owner, NSUserName())
        XCTAssertTrue(result.writable)
        let missing = HostsAuthService.currentOwnerAndWritable(path: url.path + ".missing")
        XCTAssertEqual(missing.owner, "unknown")
        XCTAssertFalse(missing.writable)
    }

    /// Swift → Rust `clipforge_core_hosts_dispatch` 端到端隔离闭环：全部路径指向临时目录，绝不触碰真实 `/etc/hosts`。
    func testHostsServiceFFIEndToEndInTempDir() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("clipforge-hosts-ffi-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let store = root.appendingPathComponent("hosts.json")
        let target = root.appendingPathComponent("etc-hosts")
        let backup = root.appendingPathComponent("backups")
        let logDir = root.appendingPathComponent("logs")
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try Data("{\"version\":1,\"profiles\":[]}".utf8).write(to: store)
        let baseHosts = "127.0.0.1 localhost\n255.255.255.255 broadcasthost\n::1 localhost\n"
        try Data(baseHosts.utf8).write(to: target)
        let opts = HostsOptions(
            storePath: store.path, targetPath: target.path, backupDir: backup.path,
            logDir: logDir.path, actor: "human"
        )
        let startMarker = "# --- ClipForge Hosts START ---"

        // list：初始空方案库，系统行原样保留，状态指向临时目标。
        let initial = try HostsService.list(options: opts)
        XCTAssertTrue(initial.ok)
        XCTAssertTrue(initial.profiles.isEmpty)
        XCTAssertTrue(initial.systemHosts.contains(baseHosts))
        XCTAssertFalse(initial.status.managedBlockPresent)
        XCTAssertEqual(initial.status.targetPath, target.path)
        XCTAssertEqual(initial.status.profileCount, 0)

        // upsert(apply: true)：写入托管区块并返回 applied 布尔值，系统行逐字节保留。
        let profile = HostProfile(
            id: "dev", title: "本地开发", enabled: true, kind: "local",
            content: "127.0.0.1 api.dev.local\n10.0.0.8 db.dev.local", remoteUrl: nil,
            updatedAt: "2026-12-29T00:00:00Z", updatedBy: "human"
        )
        let created = try HostsService.upsert(profile, apply: true, options: opts)
        XCTAssertTrue(created.ok)
        XCTAssertEqual(created.applied, true)
        XCTAssertEqual(created.profile?.id, "dev")
        XCTAssertEqual(created.profile?.updatedBy, "human")
        let appliedHosts = try String(contentsOf: target, encoding: .utf8)
        XCTAssertTrue(appliedHosts.hasPrefix(baseHosts))
        XCTAssertTrue(appliedHosts.contains(startMarker))
        XCTAssertTrue(appliedHosts.contains("api.dev.local"))
        XCTAssertTrue(appliedHosts.contains("db.dev.local"))

        // preview：不写盘，返回合并文本与托管区块。
        let preview = try HostsService.preview(options: opts)
        XCTAssertTrue(preview.ok)
        XCTAssertEqual(preview.composed, appliedHosts)
        XCTAssertTrue(preview.managedBlock.contains("api.dev.local"))
        XCTAssertEqual(preview.addedLines, 0)
        XCTAssertEqual(preview.removedLines, 0)

        // validate：合法片段通过，非法 IP 报错。
        let good = try HostsService.validate(content: "127.0.0.1 ok.local\n", options: opts)
        XCTAssertTrue(good.valid)
        XCTAssertTrue(good.errors.isEmpty)
        XCTAssertEqual(good.entryCount, 1)
        let bad = try HostsService.validate(content: "not-an-ip bad.local", options: opts)
        XCTAssertFalse(bad.valid)
        XCTAssertFalse(bad.errors.isEmpty)
        XCTAssertEqual(bad.entryCount, 0)

        // toggle(enabled: false, apply: true)：移除托管区块，系统行原样保留。
        let toggled = try HostsService.toggle(id: "dev", enabled: false, apply: true, options: opts)
        XCTAssertEqual(toggled.profile?.enabled, false)
        XCTAssertEqual(toggled.applied, true)
        let disabledHosts = try String(contentsOf: target, encoding: .utf8)
        XCTAssertEqual(disabledHosts, baseHosts)
        XCTAssertFalse(disabledHosts.contains("api.dev.local"))

        // backups → rollback：恢复带托管区块的快照。
        let snapshots = try HostsService.backups(options: opts)
        XCTAssertGreaterThanOrEqual(snapshots.count, 2)
        let latest = try XCTUnwrap(snapshots.first)
        XCTAssertTrue(fm.fileExists(atPath: latest.path))
        let restored = try HostsService.rollback(id: latest.id, options: opts)
        XCTAssertTrue(restored.ok)
        XCTAssertEqual(restored.restoredBackupId, latest.id)
        let restoredHosts = try String(contentsOf: target, encoding: .utf8)
        XCTAssertTrue(restoredHosts.hasPrefix(baseHosts))
        XCTAssertTrue(restoredHosts.contains("api.dev.local"))

        // delete(apply: true)：确认 deleted=true，并热应用移除托管区块。
        let deleted = try HostsService.delete(id: "dev", apply: true, options: opts)
        XCTAssertTrue(deleted)
        let afterDelete = try String(contentsOf: target, encoding: .utf8)
        XCTAssertEqual(afterDelete, baseHosts)
        let storeText = try String(contentsOf: store, encoding: .utf8)
        XCTAssertFalse(storeText.contains("\"dev\""))

        // status：方案清零、托管区块消失、备份累计、目标仍可写。
        let status = try HostsService.status(options: opts)
        XCTAssertEqual(status.targetPath, target.path)
        XCTAssertFalse(status.managedBlockPresent)
        XCTAssertEqual(status.profileCount, 0)
        XCTAssertEqual(status.enabledCount, 0)
        XCTAssertGreaterThanOrEqual(status.backupCount, 3)
        XCTAssertTrue(status.writable)

        // 审计日志确实落在临时目录且记录 hosts / human 事件。
        let logText = try String(contentsOf: logDir.appendingPathComponent("events.jsonl"), encoding: .utf8)
        XCTAssertTrue(logText.contains("\"plugin\":\"hosts\""))
        XCTAssertTrue(logText.contains("\"engine\":\"human\""))
    }
}
