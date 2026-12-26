import XCTest
import AppKit
import UniformTypeIdentifiers
@testable import ClipForgeNative

/// 原生快捷流：单击直开详情、回贴防自指与状态区分、HTML 安全离线渲染、打开方式参数展开与本地路径识别。
final class QuickFlowTests: XCTestCase {
    private func makeModel(_ clips: [ClipItem]) -> AppModel {
        AppModel(
            core: InMemoryCoreStore(clips: clips, groups: []),
            dispatcher: ExternalDispatcher(pasteboard: NSPasteboard(name: NSPasteboard.Name("cf.quickflow.\(UUID().uuidString)")))
        )
    }

    private func clip(_ id: String, _ content: String, kind: String = "TEXT", html: String? = nil, url: String? = nil) -> ClipItem {
        ClipItem(id: id, kind: kind, groupID: nil, app: "Test", time: "", isFavorite: false, title: "", content: content,
                 sense: nil, fields: [], diffAfter: "", url: url, html: html)
    }

    // MARK: - 单击直开详情

    func testSelectClipWithOpenCompanionExpandsAndFollowsSelection() {
        let model = makeModel([clip("a", "甲"), clip("b", "乙")])
        model.companionOpen = false
        model.selectClip("a", openCompanion: false)
        XCTAssertFalse(model.companionOpen, "键盘切条 / 唤起重置不强制展开详情")
        model.selectClip("a", openCompanion: true)
        XCTAssertTrue(model.companionOpen, "单击零延迟直接展开详情")
        XCTAssertEqual(model.selectedClipID, "a")
        model.selectClip("b", openCompanion: true)
        XCTAssertEqual(model.displayedCompanionClip?.id, "b", "已展开时单击其它行立即跟随更新")
        XCTAssertEqual(model.companionFocusTarget, .none, "切条后预览态焦点环复位")
    }

    // MARK: - 回贴：previousApp 防自指与状态区分

    func testPreviousAppNeverRecordsOwnProcess() {
        XCTAssertTrue(PanelManager.isOwnProcess(pid: 100, bundleID: "dev.other", selfPID: 100, selfBundleID: "dev.self"), "PID 相同即自身")
        XCTAssertTrue(PanelManager.isOwnProcess(pid: 200, bundleID: "dev.self", selfPID: 100, selfBundleID: "dev.self"), "bundle id 相同即自身")
        XCTAssertFalse(PanelManager.isOwnProcess(pid: 200, bundleID: "dev.self", selfPID: 100, selfBundleID: nil), "自身无 bundle id 时只比 PID")
        XCTAssertFalse(PanelManager.isOwnProcess(pid: 200, bundleID: nil, selfPID: 100, selfBundleID: "dev.self"))
    }

    func testPasteBackPlanDistinguishesPermissionFromMissingTarget() {
        XCTAssertEqual(PasteBackPlan.resolve(trusted: false, hasTarget: true), .needsAccessibility, "无权限必须明确提示，不得伪装为已回贴")
        XCTAssertEqual(PasteBackPlan.resolve(trusted: false, hasTarget: false), .needsAccessibility, "权限优先于目标存在性")
        XCTAssertEqual(PasteBackPlan.resolve(trusted: true, hasTarget: false), .noTarget)
        XCTAssertEqual(PasteBackPlan.resolve(trusted: true, hasTarget: true), .autoPaste)
    }

    func testActivateThenPasteWaitsForStableFrontmostFocus() {
        var checks = 0
        var frontmostAtFire: Bool?
        let fired = expectation(description: "⌘V sent")
        PanelManager.activateThenPaste(
            into: NSRunningApplication.current,
            isFrontmost: { checks += 1; return checks > 3 },
            sendPaste: { frontmostAtFire = checks > 3; fired.fulfill() },
            onTimeout: { XCTFail("已成为 frontmost 不应超时") }
        )
        wait(for: [fired], timeout: 2)
        XCTAssertEqual(frontmostAtFire, true, "仅在原应用成为 frontmost 并稳定后发送")
        XCTAssertGreaterThanOrEqual(checks, 3, "成为 frontmost 后至少稳定 60ms（多次 16ms 轮询）才派发")
    }

    func testActivateThenPasteGivesUpWhenTargetNeverFrontmost() {
        let gaveUp = expectation(description: "timeout")
        PanelManager.activateThenPaste(
            into: NSRunningApplication.current,
            isFrontmost: { false },
            sendPaste: { XCTFail("原应用未成为前台时不得把内容贴进其它应用") },
            onTimeout: { gaveUp.fulfill() }
        )
        wait(for: [gaveUp], timeout: 2)
    }

    // MARK: - HTML 安全离线渲染

    func testLooksLikeHTMLIgnoresGenericsAndComparisons() {
        XCTAssertTrue(HTMLPreviewRenderer.looksLikeHTML("<!doctype html><html><body>Hi</body></html>"))
        XCTAssertTrue(HTMLPreviewRenderer.looksLikeHTML("  <div class=\"x\">a < b</div>"))
        XCTAssertTrue(HTMLPreviewRenderer.looksLikeHTML("<p>段落</p>"))
        XCTAssertTrue(HTMLPreviewRenderer.looksLikeHTML("<h1>标题</h1>"))
        XCTAssertTrue(HTMLPreviewRenderer.looksLikeHTML("<a href=\"https://example.com\">link</a>"))
        XCTAssertFalse(HTMLPreviewRenderer.looksLikeHTML("Array<String>"))
        XCTAssertFalse(HTMLPreviewRenderer.looksLikeHTML("a < b && c > d"))
        XCTAssertFalse(HTMLPreviewRenderer.looksLikeHTML("List<int> = []"))
        XCTAssertFalse(HTMLPreviewRenderer.looksLikeHTML("<https://example.com> 自动链接"))
        XCTAssertFalse(HTMLPreviewRenderer.looksLikeHTML("普通文本 without tags"))
    }

    func testRenderSafeStripsScriptStyleAndKeepsReadableContentWithLinks() throws {
        let html = """
        <!doctype html><html><head><title>T</title><style>body{color:red}</style></head><body>
        <h1>标题 &amp; 一</h1><p>Hello &lt;world&gt; &copy; &#20013;&#x6587;
        <a href="https://example.com?a=1&amp;b=2">链</a> <b>粗</b> <i>斜</i> <script>alert("x")</script></p>
        <ul><li>一</li><li>二</li></ul><ol><li>项</li></ol><pre>  keep\n  spaces  </pre>
        </body></html>
        """
        let rendered = HTMLPreviewRenderer.renderSafe(html: html, isDark: false)
        let text = String(rendered.characters)
        XCTAssertFalse(text.contains("alert"), "<script> 内容必须剥离")
        XCTAssertFalse(text.contains("color:red"), "<style> 内容必须剥离")
        XCTAssertFalse(text.contains("</") || text.contains("<b>") || text.contains("<p>"), "标签不得残留")
        XCTAssertTrue(text.contains("标题 & 一"), "命名实体解码")
        XCTAssertTrue(text.contains("Hello <world> © 中文"), "数字实体与 copy 实体解码")
        XCTAssertTrue(text.contains("• 一\n• 二"), "无序列表项目符号")
        XCTAssertTrue(text.contains("1. 项"), "有序列表编号")
        XCTAssertTrue(text.contains("  keep\n  spaces  "), "pre 保留原始空白")
        let link = rendered.runs.first { $0.link != nil }?.link
        XCTAssertEqual(link, URL(string: "https://example.com?a=1&b=2"), "链接可点且 href 实体已解码")
        XCTAssertTrue(text.contains("粗") && text.contains("斜"), "加粗 / 斜体文字保留")
        XCTAssertTrue(rendered.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }, "加粗语义保留")
        XCTAssertTrue(rendered.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true }, "斜体语义保留")
    }

    // MARK: - 打开方式

    func testExpandArgsReplacesPlaceholdersAndExpandsTilde() {
        let target = OpenTargetApp(id: "t", name: "T", appPath: "/Applications/T.app", argsTemplate: ["-n", "{dir}", "{path}", "{url}"], scopes: [.any], enabled: true, isBuiltin: false)
        let args = OpenTargets.expandArgs(target: target, path: "~/a b.txt", dir: "~", url: nil)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(args, ["-n", home, "\(home)/a b.txt"], "占位符按值替换、~ 展开、缺失 {url} 的参数整体丢弃")
        XCTAssertEqual(OpenTargets.expandArgs(target: target, path: nil, dir: nil, url: "https://x.dev"), ["-n", "https://x.dev"])
        XCTAssertEqual(OpenTargetApp.parseArgs("  {path}  --wait  "), ["{path}", "--wait"])
    }

    func testBuiltinTargetsAreUniqueAndCodableRoundTrips() throws {
        let ids = OpenTargetApp.builtins.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "预置列表 id 无重复")
        XCTAssertEqual(ids, ["system", "finder", "vscode", "cursor", "iterm", "terminal"])
        XCTAssertTrue(OpenTargetApp.builtins[0].isSystemDefault)
        XCTAssertTrue(OpenTargetApp.builtins[1].isFinder)
        let data = try JSONEncoder().encode(OpenTargetApp.builtins)
        XCTAssertEqual(try JSONDecoder().decode([OpenTargetApp].self, from: data), OpenTargetApp.builtins, "Codable 往返一致")
        XCTAssertTrue(OpenTargetApp.builtins[2].supports(.file))
        XCTAssertFalse(OpenTargetApp.builtins[2].supports(.url))
        XCTAssertTrue(OpenTargetApp.builtins[0].supports(.url))
    }

    func testStoreMergesBuiltinsProtectsThemAndPersistsCustomTargets() {
        let defaults = UserDefaults(suiteName: "cf.quickflow.\(UUID().uuidString)")!
        let store = OpenTargetStore(defaults: defaults)
        XCTAssertEqual(store.targets.count, 6)
        let custom = OpenTargetApp(id: "custom", name: "Zed", appPath: "/Applications/Zed.app", argsTemplate: ["{path}"], scopes: [.file], enabled: true, isBuiltin: false)
        store.upsert(custom)
        store.setEnabled(false, id: "vscode")
        store.remove(id: "finder")
        let reloaded = OpenTargetStore(defaults: defaults)
        XCTAssertEqual(reloaded.targets.count, 7, "自定义项持久化")
        XCTAssertEqual(reloaded.targets.first { $0.id == "vscode" }?.enabled, false, "预置项启停状态保留")
        XCTAssertTrue(reloaded.targets.contains { $0.id == "finder" }, "预置项不可删除")
        XCTAssertFalse(reloaded.menuTargets(for: .file, includingDefault: false).contains { $0.id == "custom" }, "未安装的自定义应用不出现在菜单")
        XCTAssertFalse(reloaded.menuTargets(for: .file, includingDefault: false).contains { $0.id == "vscode" }, "已停用不出现在菜单")
        XCTAssertFalse(reloaded.menuTargets(for: .url, includingDefault: false).contains { $0.id == "terminal" }, "范围不适用不出现在菜单")
        XCTAssertTrue(reloaded.menuTargets(for: .url, includingDefault: true).contains { $0.isSystemDefault }, "系统默认始终可用")
    }

    // MARK: - 本地路径识别

    func testLocalPathDetectionAndTypeDescription() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cf.qf.\(UUID().uuidString)", isDirectory: true)
        let file = dir.appendingPathComponent("a.png")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(ClipAttachments.localPath(in: "  \(file.path) \n"), file.path)
        XCTAssertEqual(ClipAttachments.localPath(in: "\"" + file.path + "\","), file.path, "引号与尾随标点剥离")
        XCTAssertEqual(ClipAttachments.localPath(in: "~/nonexistent/x", mustExist: false), FileManager.default.homeDirectoryForCurrentUser.path + "/nonexistent/x")
        XCTAssertNil(ClipAttachments.localPath(in: "~/nonexistent/x"), "默认要求真实存在")
        XCTAssertNil(ClipAttachments.localPath(in: "// TODO 注释"), "注释 / 相对形态不误判")
        XCTAssertNil(ClipAttachments.localPath(in: "a < b && c > d"))
        XCTAssertEqual(ClipAttachments.typeDescription(forPath: dir.path), "文件夹")
        XCTAssertEqual(ClipAttachments.typeDescription(forPath: file.path), UTType.png.localizedDescription)
        XCTAssertEqual(ClipAttachments.typeDescription(forPath: "/x/unknown.ext"), "文件")
    }

    func testOpenSubjectResolutionAndSmartKindForLocalPath() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cf.qf.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(OpenTargets.subject(for: clip("l", "看 https://example.com/x")), .url(URL(string: "https://example.com/x")!))
        XCTAssertEqual(OpenTargets.subject(for: clip("p", dir.path)), .path(dir.path))
        XCTAssertEqual(OpenTargets.subject(for: clip("p", dir.path))?.scope, .folder)
        XCTAssertNil(OpenTargets.subject(for: clip("t", "普通文本")), "无可打开内容")
        XCTAssertEqual(SmartActions.detectKind(dir.path, hasLocalPath: true), .file)
        let model = makeModel([clip("p", dir.path)])
        XCTAssertEqual(model.smartKind(for: clip("p", dir.path)), .file, "正文为真实路径按文件识别")
        model.openCurrentClipDefault()
        XCTAssertEqual(model.toast?.message, nil, "已存在的文件夹用默认应用打开不弹失败提示")
        model.toast = nil
        let plain = makeModel([clip("t", "普通文本")])
        plain.openCurrentClipDefault()
        XCTAssertEqual(plain.toast?.message, "当前条目没有可打开的链接或文件", "无可打开内容时明确提示")
    }
}
