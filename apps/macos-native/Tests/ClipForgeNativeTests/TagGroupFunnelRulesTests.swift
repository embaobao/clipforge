import Foundation
import XCTest
@testable import ClipForgeNative

/// 标签分组漏斗规则：多标签叠加、文件扩展名子标签、stopOnMatch 短路、removedAutoTags 防回写、规范渲染与 JSON 往返、UserDefaults 持久化。
final class TagGroupFunnelRulesTests: XCTestCase {
    private func evaluate(_ input: FunnelEvalInput, rules: [FunnelRule] = TagGroupFunnelEngine.builtInRules) -> FunnelEvalOutput {
        TagGroupFunnelEngine.evaluate(input, rules: rules)
    }

    // MARK: - 多标签叠加

    func testLinkFromCursorStacksLinkAppAndDomainTags() {
        let out = evaluate(FunnelEvalInput(content: "https://github.com/openai/codex", sourceApp: "Cursor"))
        XCTAssertEqual(out.tags, ["#链接", "#Cursor", "#GitHub"])
        XCTAssertEqual(out.matchedRuleIDs, ["builtin.link", "builtin.app.cursor", "builtin.domain.github"])
        XCTAssertFalse(out.markSensitive)
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "https://www.notion.so/page", sourceApp: "Safari")).tags, ["#链接", "#Safari", "#协作"])
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "https://developer.apple.com/swift/", sourceApp: "Xcode")).tags, ["#链接", "#文档"], "Xcode 不得被 Code 整词包含误命中")
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "SELECT * FROM users;")).tags, ["#SQL", "#代码"])
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "{\"a\":1}")).tags, ["#JSON", "#代码"])
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "# 标题\n\n- a\n- b")).tags, ["#Markdown"], "Markdown 命中后不再叠加 #文本 / #代码")
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "hello world")).tags, ["#文本"])
        let secret = evaluate(FunnelEvalInput(content: "sk-abcdefghijklmnopqrstuvwxyz0123456789"))
        XCTAssertEqual(secret.tags, ["#敏感"])
        XCTAssertTrue(secret.markSensitive)
    }

    // MARK: - 文件 / 图片 / 路径

    func testFileExtensionSubtagsImageAndLocalPath() {
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "report.pdf", filePaths: ["/tmp/report.pdf"])).tags, ["#文件", "#文档"])
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "data.xlsx", filePaths: ["/tmp/data.xlsx"])).tags, ["#文件", "#表格"])
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "a.mp4", filePaths: ["/tmp/a.mp4"])).tags, ["#文件", "#音视频"])
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "photo.png", filePaths: ["/tmp/photo.png"])).tags, ["#图片", "#文件"], "图片文件既是图片也是文件")
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "图片 800×600 · a1b2c3d4", imageFile: "/tmp/media/a1b2c3d4.png")).tags, ["#图片"])
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "~/Documents/notes.txt")).tags, ["#路径"], "路径文本不再叠加 #文本")
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "git status")).tags, ["#命令"])
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "#ff5733")).tags, ["#颜色"])
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "someone@example.com")).tags, ["#邮箱"])
    }

    // MARK: - 短路与启停

    func testStopOnMatchShortCircuitsAndDisabledRulesAreSkipped() {
        let stopper = FunnelRule(id: "t.stop", name: "命中即停", layer: .security, stopOnMatch: true, priority: 0, condition: FunnelCondition(keywords: ["secret"]), addTags: ["#止"])
        let later = FunnelRule(id: "t.later", name: "后续规则", layer: .custom, condition: FunnelCondition(), addTags: ["#后"])
        let disabled = FunnelRule(id: "t.off", name: "已禁用", layer: .security, enabled: false, condition: FunnelCondition(), addTags: ["#禁"])
        let hit = evaluate(FunnelEvalInput(content: "my secret plan"), rules: [later, disabled, stopper])
        XCTAssertEqual(hit.tags, ["#止"], "乱序传入也按层级 / 优先级执行；命中即停后不再叠加")
        XCTAssertEqual(hit.matchedRuleIDs, ["t.stop"])
        XCTAssertEqual(evaluate(FunnelEvalInput(content: "hello"), rules: [later, disabled, stopper]).tags, ["#后"], "未命中不短路；禁用规则始终忽略")
    }

    // MARK: - 合并防回写

    func testMergeTagsRespectsRemovedAutoTagsCaseInsensitively() {
        XCTAssertEqual(TagGroupFunnelEngine.mergeTags(existing: ["#工作", "#链接"], auto: ["#链接", "#GitHub", "#文本"], removedAutoTags: ["#文本"]), ["#工作", "#链接", "#GitHub"])
        XCTAssertEqual(TagGroupFunnelEngine.mergeTags(existing: ["#工作"], auto: ["#github"], removedAutoTags: ["#GitHub"]), ["#工作"], "大小写不敏感：手动删过 #GitHub 则不复活 #github")
        XCTAssertEqual(TagGroupFunnelEngine.mergeTags(existing: ["#文本"], auto: ["#文本"], removedAutoTags: ["#文本"]), ["#文本"], "只拦自动标签，不动用户已有标签")
    }

    // MARK: - 规范渲染与 JSON 往返

    func testRendererListsFourLayersAndJSONProtocolRoundTrips() throws {
        let text = FunnelRuleSpecRenderer.renderNaturalLanguage(rules: TagGroupFunnelEngine.builtInRules)
        for expected in ["① 安全兜底", "② 形态与媒体", "③ 常用应用与高频域名", "④ 用户自定义", "敏感信息兜底", "普通文本", "GitHub", "命中后继续穿透"] {
            XCTAssertTrue(text.contains(expected), "自然语言规范缺少「\(expected)」")
        }
        var disabled = TagGroupFunnelEngine.builtInRules
        disabled[0].enabled = false
        XCTAssertTrue(FunnelRuleSpecRenderer.renderNaturalLanguage(rules: disabled).contains("[已禁用] 敏感信息兜底"))

        let json = try FunnelRuleSpecRenderer.renderJSONProtocol(rules: TagGroupFunnelEngine.builtInRules)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(payload["schemaVersion"] as? String, "1.0")
        XCTAssertEqual((payload["rules"] as? [Any])?.count, TagGroupFunnelEngine.builtInRules.count)
        XCTAssertEqual(try TagGroupFunnelStore.importJSON(json), TagGroupFunnelEngine.builtInRules, "协议载荷往返无损")
        XCTAssertEqual(try TagGroupFunnelStore.importJSON(TagGroupFunnelStore.exportJSON(TagGroupFunnelEngine.builtInRules)), TagGroupFunnelEngine.builtInRules, "裸数组同样可导入")
        XCTAssertThrowsError(try TagGroupFunnelStore.importJSON("{\"schemaVersion\":\"9.0\",\"description\":\"x\",\"rules\":[]}"))
    }

    // MARK: - 持久化

    func testStorePersistsInIsolatedSuiteAndResetsToDefaults() throws {
        let suite = "cf.funnelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(TagGroupFunnelStore.load(from: defaults), TagGroupFunnelEngine.builtInRules, "为空返回内置规则")

        let custom = FunnelRule(id: "t.custom", name: "自定义", layer: .custom, addTags: ["#自定义"])
        let rules = TagGroupFunnelStore.upsert(custom, into: TagGroupFunnelStore.load(from: defaults))
        TagGroupFunnelStore.save(rules, to: defaults)
        XCTAssertEqual(TagGroupFunnelStore.load(from: defaults).last, custom)
        XCTAssertFalse(TagGroupFunnelStore.toggleEnabled(id: custom.id, in: rules).last?.enabled ?? true)
        XCTAssertEqual(TagGroupFunnelStore.remove(id: custom.id, from: rules).count, TagGroupFunnelEngine.builtInRules.count)

        TagGroupFunnelStore.resetToDefaults(in: defaults)
        XCTAssertEqual(TagGroupFunnelStore.load(from: defaults), TagGroupFunnelEngine.builtInRules)
    }
}
