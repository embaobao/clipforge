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

    func testHostProfileEffectiveGroupNameAndLegacyDecode() throws {
        let plain = HostProfile(
            id: "p1", title: "方案", enabled: true, kind: "local", content: "", remoteUrl: nil,
            updatedAt: "2026-12-29T00:00:00Z", updatedBy: "human"
        )
        XCTAssertNil(plain.group)
        XCTAssertEqual(plain.effectiveGroupName, "默认")
        var blank = plain
        blank.group = "   "
        XCTAssertEqual(blank.effectiveGroupName, "默认")
        var custom = plain
        custom.group = " 开发 "
        XCTAssertEqual(custom.effectiveGroupName, "开发")

        let legacy = """
        {"id":"p2","title":"旧方案","enabled":true,"kind":"local","content":"","updatedAt":"2026-12-29T00:00:00Z","updatedBy":"mcp"}
        """
        let decoded = try JSONDecoder().decode(HostProfile.self, from: Data(legacy.utf8))
        XCTAssertNil(decoded.group)
        XCTAssertEqual(decoded.effectiveGroupName, "默认")
        let withGroup = HostProfile(
            id: "p3", title: "新方案", enabled: false, kind: "local", content: "", remoteUrl: nil,
            updatedAt: "2026-12-29T00:00:00Z", updatedBy: "human", group: "开发"
        )
        let data = try JSONEncoder().encode(withGroup)
        XCTAssertEqual(try JSONDecoder().decode(HostProfile.self, from: data).effectiveGroupName, "开发")
    }

    func testToggleCommentInSelectionOnlyTouchesTargetLines() {
        let text = "127.0.0.1 a.dev\n::1 b.dev\n10.0.0.2 c.dev\n"
        let ns = text as NSString
        let secondLine = ns.range(of: "::1 b.dev")
        // 光标位于第二行：只切换第二行，首尾行保持原样
        let single = HostsCodeEditor.toggleComment(in: text, selectedRange: NSRange(location: secondLine.location, length: 0))
        XCTAssertEqual(single.text, "127.0.0.1 a.dev\n# ::1 b.dev\n10.0.0.2 c.dev\n")
        let back = HostsCodeEditor.toggleComment(in: single.text, selectedRange: single.selectedRange)
        XCTAssertEqual(back.text, text)
        // 选区覆盖第一行（不含换行）：只注释第一行
        let first = HostsCodeEditor.toggleComment(in: text, selectedRange: NSRange(location: 0, length: secondLine.location - 1))
        XCTAssertEqual(first.text, "# 127.0.0.1 a.dev\n::1 b.dev\n10.0.0.2 c.dev\n")
        // 多行选区：仅选区覆盖的前两行切换，第三行不动
        let multiRange = NSRange(location: 0, length: secondLine.location + secondLine.length)
        let multi = HostsCodeEditor.toggleComment(in: text, selectedRange: multiRange)
        XCTAssertEqual(multi.text, "# 127.0.0.1 a.dev\n# ::1 b.dev\n10.0.0.2 c.dev\n")
        XCTAssertEqual(HostsCodeEditor.toggleComment(in: multi.text, selectedRange: multi.selectedRange).text, text)
        // 已注释且带缩进：只去掉 # 前缀并保留缩进
        let indented = "   # 1.2.3.4 x.dev\n127.0.0.1 keep.dev\n"
        XCTAssertEqual(
            HostsCodeEditor.toggleComment(in: indented, selectedRange: NSRange(location: 0, length: 0)).text,
            "   1.2.3.4 x.dev\n127.0.0.1 keep.dev\n"
        )
        // 空文本安全
        XCTAssertEqual(HostsCodeEditor.toggleComment(in: "", selectedRange: NSRange(location: 0, length: 0)).text, "")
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

    /// 分组与整组开关 FFI 隔离闭环：全部路径指向临时目录，验证 upsert(group:) / list(groups) / 过滤 / toggleGroup。
    func testHostsGroupToggleFFIEndToEndInTempDir() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("clipforge-hosts-groups-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let store = root.appendingPathComponent("hosts.json")
        let target = root.appendingPathComponent("etc-hosts")
        let backup = root.appendingPathComponent("backups")
        let logDir = root.appendingPathComponent("logs")
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try Data("{\"version\":1,\"profiles\":[]}".utf8).write(to: store)
        let baseHosts = "127.0.0.1 localhost\n"
        try Data(baseHosts.utf8).write(to: target)
        let opts = HostsOptions(
            storePath: store.path, targetPath: target.path, backupDir: backup.path, logDir: logDir.path, actor: "human"
        )
        let marker = "# --- ClipForge Hosts START ---"
        let stamp = "2026-12-29T00:00:00Z"

        func profile(_ id: String, title: String, group: String, content: String) -> HostProfile {
            HostProfile(
                id: id, title: title, enabled: false, kind: "local", content: content, remoteUrl: nil,
                updatedAt: stamp, updatedBy: "human", group: group
            )
        }
        // upsert(group:)：两个「开发」方案 + 一个「测试」方案，初始全部停用（不写目标 hosts）。
        let first = try HostsService.upsert(
            profile("dev1", title: "开发 A", group: "开发", content: "127.0.0.1 dev1.local"), apply: false, options: opts
        )
        XCTAssertEqual(first.profile?.group, "开发")
        _ = try HostsService.upsert(
            profile("dev2", title: "开发 B", group: "开发", content: "127.0.0.1 dev2.local"), apply: false, options: opts
        )
        _ = try HostsService.upsert(
            profile("test1", title: "测试", group: "测试", content: "127.0.0.1 test.local"), apply: false, options: opts
        )

        // list：返回分组摘要（数量 / 启用数 / 全开标记）。
        let all = try HostsService.list(options: opts)
        let groups = try XCTUnwrap(all.groups)
        let devSummary = try XCTUnwrap(groups.first { $0.name == "开发" })
        XCTAssertEqual(devSummary.profileCount, 2)
        XCTAssertEqual(devSummary.enabledCount, 0)
        XCTAssertFalse(devSummary.allEnabled)
        let testSummary = try XCTUnwrap(groups.first { $0.name == "测试" })
        XCTAssertEqual(testSummary.profileCount, 1)
        XCTAssertEqual(all.profiles.first { $0.id == "dev1" }?.effectiveGroupName, "开发")

        // list(group:)：只返回指定分组方案，其他分组被过滤。
        let devOnly = try HostsService.list(group: "开发", options: opts)
        XCTAssertEqual(Set(devOnly.profiles.map(\.id)), ["dev1", "dev2"])
        let testOnly = try HostsService.list(group: "测试", options: opts)
        XCTAssertEqual(testOnly.profiles.map(\.id), ["test1"])
        let defaultOnly = try HostsService.list(group: "默认", options: opts)
        XCTAssertTrue(defaultOnly.profiles.isEmpty)

        // toggleGroup(enabled: true, apply: true)：一键启用整组并写入 /etc/hosts 托管区块。
        let enabledGroup = try HostsService.toggleGroup(name: "开发", enabled: true, apply: true, options: opts)
        XCTAssertTrue(enabledGroup.ok)
        XCTAssertEqual(enabledGroup.applied, true)
        XCTAssertEqual(enabledGroup.group, "开发")
        XCTAssertEqual(Set(enabledGroup.affectedIds ?? []), ["dev1", "dev2"])
        let enabledDev = (enabledGroup.profiles ?? []).filter { $0.effectiveGroupName == "开发" }
        XCTAssertEqual(enabledDev.count, 2)
        XCTAssertTrue(enabledDev.allSatisfy(\.enabled))
        XCTAssertEqual(enabledGroup.profiles?.first { $0.id == "test1" }?.enabled, false)
        XCTAssertEqual(enabledGroup.groups?.first { $0.name == "开发" }?.allEnabled, true)
        let appliedHosts = try String(contentsOf: target, encoding: .utf8)
        XCTAssertTrue(appliedHosts.hasPrefix(baseHosts))
        XCTAssertTrue(appliedHosts.contains(marker))
        XCTAssertTrue(appliedHosts.contains("dev1.local"))
        XCTAssertTrue(appliedHosts.contains("dev2.local"))
        XCTAssertFalse(appliedHosts.contains("test.local"))

        // toggleGroup(enabled: false, apply: true)：整组关闭后移除托管区块，系统行原样保留。
        let disabledGroup = try HostsService.toggleGroup(name: "开发", enabled: false, apply: true, options: opts)
        XCTAssertEqual(disabledGroup.applied, true)
        XCTAssertEqual(disabledGroup.profiles?.first { $0.id == "dev1" }?.enabled, false)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), baseHosts)

        // enabled 缺省：全关则自动全开（Rust 侧翻转语义），并再次热应用。
        let toggledGroup = try HostsService.toggleGroup(name: "开发", apply: true, options: opts)
        XCTAssertEqual(toggledGroup.applied, true)
        XCTAssertTrue((toggledGroup.profiles ?? []).filter { $0.effectiveGroupName == "开发" }.allSatisfy(\.enabled))
        XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).contains("dev1.local"))

        // upsoert 显式 group: ""：清空分组回「默认」组。
        var moved = try XCTUnwrap(all.profiles.first { $0.id == "test1" })
        moved.group = ""
        _ = try HostsService.upsert(moved, apply: false, options: opts)
        let cleared = try HostsService.list(options: opts)
        XCTAssertNil(cleared.profiles.first { $0.id == "test1" }?.group)
        XCTAssertEqual(cleared.profiles.first { $0.id == "test1" }?.effectiveGroupName, "默认")
        XCTAssertNotNil(cleared.groups?.first { $0.name == "默认" })
        XCTAssertNil(cleared.groups?.first { $0.name == "测试" })
    }
}
