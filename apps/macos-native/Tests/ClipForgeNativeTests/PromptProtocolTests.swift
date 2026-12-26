import XCTest
@testable import ClipForgeNative

/// 提示词模板协议 P1：内置变量注入与脱敏、运行时变量过滤与默认值、输出守卫、内置 delivery 协议、槽位互斥、JSON 往返与仓库持久化。
final class PromptProtocolTests: XCTestCase {
    private let token = "sk-" + "p1234567890" + "cdef"
    private let epoch = Date(timeIntervalSince1970: 1_767_225_600)

    /// 取内置模板；缺失时记失败并回退首条，避免后续断言崩在强解包上。
    private func builtIn(_ id: String) -> PromptTemplateSpec {
        let found = PromptTemplateEngine.builtInSpecs.first { $0.id == id }
        XCTAssertNotNil(found, "缺少内置模板 \(id)")
        return found ?? PromptTemplateEngine.builtInSpecs[0]
    }

    /// 最小自定义模板：纯文本 + 仅复制，便于逐项断言渲染 / 守卫结果。
    private func custom(_ id: String, promptTemplate: String, pinnedSlot: Int? = nil, enabled: Bool = true) -> PromptTemplateSpec {
        PromptTemplateSpec(id: id, name: id, subtitle: "", icon: "star", group: "自定义", enabled: enabled, pinnedSlot: pinnedSlot,
                           promptTemplate: promptTemplate, outputFormat: .plainText, delivery: .copyOnly, updatedAt: epoch)
    }

    // MARK: - 内置变量注入与脱敏

    func testBuiltInVariablesInjectContextAndMaskSecrets() {
        let link = PromptClipboardContext.from(text: "hello world", sourceApp: "Cursor", url: "https://example.com/p?utm_source=x&id=1",
                                               activeApp: "Antigravity", date: epoch)
        XCTAssertEqual(link.kind, .link)
        XCTAssertEqual(link.cleanedURL, "https://example.com/p?id=1")
        let template = "{{clipboard}}|{{clipboard:masked}}|{{clip.app}}|{{clip.kind}}|{{clip.url}}|{{clip.url:无}}|{{activeApp}}|{{date}} {{time}}"
        let fields = PromptTemplateEngine.renderInput(custom("link", promptTemplate: template), context: link).components(separatedBy: "|")
        XCTAssertEqual(fields.count, 8, fields.joined(separator: "‖"))
        XCTAssertEqual(Array(fields.prefix(7)), ["hello world", "hello world", "Cursor", "链接", "https://example.com/p?id=1", "https://example.com/p?id=1", "Antigravity"])
        XCTAssertNotNil(fields[7].range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$"#, options: .regularExpression), fields[7])

        let secret = PromptClipboardContext.from(text: "OPENAI_API_KEY=" + token + "\nNEXT=line", date: epoch)
        XCTAssertEqual(secret.maskedText, "OPENAI_API_KEY=sk-p••••cdef\nNEXT=line")
        XCTAssertEqual(PromptTemplateEngine.renderInput(custom("secret", promptTemplate: "{{clipboard:masked}} / {{clip.url}} / {{clip.url:无}}"), context: secret),
                       "OPENAI_API_KEY=sk-p••••cdef\nNEXT=line /  / 无")
    }

    // MARK: - 运行时变量

    func testRuntimeVariablesExcludeBuiltInsAndHonorDefaults() {
        let directive = builtIn("builtin.agentDirective")
        XCTAssertEqual(PromptTemplateEngine.runtimeVariables(in: directive).map(\.name), ["补充要求"])
        XCTAssertEqual(PromptTemplateEngine.runtimeVariables(in: directive).map(\.defaultValue), ["请先分析再改动"])
        XCTAssertTrue(PromptTemplateEngine.runtimeVariables(in: builtIn("builtin.agentPrompt")).isEmpty, "内置变量不算运行时变量")

        let context = PromptClipboardContext.from(text: "修复登录崩溃", date: epoch)
        // 留空 → 用默认值；填值 → 覆盖默认值
        XCTAssertEqual(PromptTemplateEngine.renderInput(directive, context: context), "补充要求：请先分析再改动\n\n【原文开始】\n修复登录崩溃\n【原文结束】")
        XCTAssertEqual(PromptTemplateEngine.renderInput(directive, context: context, runtimeValues: ["补充要求": "只改 Auth.swift"]),
                       "补充要求：只改 Auth.swift\n\n【原文开始】\n修复登录崩溃\n【原文结束】")
        // 无默认值且留空 → 占位符原样保留；剪贴板原文里的 {{x:默认}} 不被二次解析
        let draft = custom("draft", promptTemplate: "{{语言}}\n{{clipboard}}")
        XCTAssertEqual(PromptTemplateEngine.runtimeVariables(in: draft).map(\.name), ["语言"])
        XCTAssertEqual(PromptTemplateEngine.renderInput(draft, context: PromptClipboardContext.from(text: "用 {{lang:中文}} 回答", date: epoch), runtimeValues: ["lang": "英文"]),
                       "{{语言}}\n用 {{lang:中文}} 回答")
    }

    // MARK: - 输出守卫

    func testValidateOutputAppliesGuards() {
        let summary = builtIn("builtin.summarize")
        XCTAssertEqual(PromptTemplateEngine.validateOutput("  \n", against: summary, inputSource: "x").issues, ["输出为空"])
        XCTAssertEqual(PromptTemplateEngine.validateOutput("好的。", against: summary, inputSource: "x").issues, ["输出为空"], "只剩寒暄等同空输出")
        let stripped = PromptTemplateEngine.validateOutput("好的，以下是总结：\n一、核心结论：项目下周上线", against: summary, inputSource: "x")
        XCTAssertEqual(stripped.output, "一、核心结论：项目下周上线")
        XCTAssertTrue(stripped.isValid)
        XCTAssertEqual(PromptTemplateEngine.validateOutput("Sure! Here's the polished version:\n\nHello", against: summary, inputSource: "x").output, "Hello")
        XCTAssertEqual(PromptTemplateEngine.validateOutput("好的，我明天发报告。", against: builtIn("builtin.polish"), inputSource: "x").output, "好的，我明天发报告。", "润色稿不剥寒暄")

        var json = summary
        json.outputFormat = .json
        XCTAssertEqual(PromptTemplateEngine.validateOutput(#"{"a":1}"#, against: json, inputSource: "").output, #"{"a":1}"#)
        let fenced = PromptTemplateEngine.validateOutput("好的，以下是 JSON：\n```json\n{\"a\": [1, 2]}\n```\n以上。", against: json, inputSource: "")
        XCTAssertEqual(fenced.output, "{\"a\": [1, 2]}", "围栏里的 JSON 应被提取")
        XCTAssertTrue(fenced.isValid)
        let broken = PromptTemplateEngine.validateOutput(#"{"a":}"#, against: json, inputSource: "")
        XCTAssertFalse(broken.isValid)
        XCTAssertEqual(broken.issues.count, 1)
        XCTAssertTrue(broken.issues[0].hasPrefix("JSON 语法错误"), broken.issues[0])

        let agent = builtIn("builtin.agentPrompt")
        let input = "【原文开始】\n用 {{language}} 写登录页\n【原文结束】"
        XCTAssertEqual(PromptTemplateEngine.validateOutput("【目标】做个登录页", against: agent, inputSource: input).issues, ["丢失占位符：{{language}}"])
        XCTAssertTrue(PromptTemplateEngine.validateOutput("【目标】用 {{language}} 写登录页", against: agent, inputSource: input).isValid)
    }

    // MARK: - 内置 delivery 协议与推荐

    func testBuiltInDeliveryProtocolAndRecommendation() {
        XCTAssertEqual(builtIn("builtin.summarize").delivery, .showInDetail)
        XCTAssertEqual(builtIn("builtin.agentPrompt").delivery, .insertTopAndCopy)
        XCTAssertEqual(builtIn("builtin.agentDirective").delivery, .autoPaste)
        XCTAssertEqual(builtIn("builtin.agentDirective").execution, .localRender)
        XCTAssertEqual(PromptTemplateEngine.builtInSpecs.filter { $0.execution == .localRender }.map(\.id), ["builtin.agentDirective"])
        XCTAssertEqual(PromptDeliveryPolicy.allCases.map(\.badge), ["置顶", "预览", "键入", "复制"])

        let ids = PromptTemplateEngine.recommendedTemplates(for: .errorLog, from: PromptTemplateEngine.builtInSpecs).map(\.id)
        XCTAssertEqual(Array(ids.prefix(3)), ["builtin.summarize", "builtin.agentPrompt", "builtin.diagnose"])
        XCTAssertFalse(ids.contains("builtin.explainCode"), "不适用报错日志的模板不推荐")
        XCTAssertTrue(PromptTemplateEngine.recommendedTemplates(for: .text, from: [custom("off", promptTemplate: "x", enabled: false)]).isEmpty)
    }

    // MARK: - 槽位互斥与 JSON 往返

    func testPinToSlotIsExclusiveAndJSONRoundTrips() throws {
        let specs = PromptTemplateEngine.builtInSpecs
        XCTAssertEqual(specs.map(\.pinnedSlot).compactMap { $0 }, [1, 2])
        let pinned = PromptTemplateStore.pinToSlot(2, for: "builtin.translate", in: specs)
        XCTAssertNil(pinned.first { $0.id == "builtin.agentPrompt" }?.pinnedSlot, "同槽位自动让位")
        XCTAssertEqual(pinned.first { $0.id == "builtin.translate" }?.pinnedSlot, 2)
        XCTAssertEqual(pinned.first { $0.id == "builtin.summarize" }?.pinnedSlot, 1, "其他槽位不受影响")
        XCTAssertNil(PromptTemplateStore.pinToSlot(5, for: "builtin.translate", in: pinned).first { $0.id == "builtin.translate" }?.pinnedSlot, "越界即取消固定")

        let json = try PromptTemplateEngine.exportJSON(pinned)
        XCTAssertTrue(json.contains("\"builtin.translate\""))
        XCTAssertTrue(json.contains("\"2026-01-01T00:00:00Z\""))
        XCTAssertEqual(try PromptTemplateEngine.importJSON(json), pinned, "导出再导入应逐字段一致")
        XCTAssertThrowsError(try PromptTemplateEngine.importJSON(#"[{"id":1}]"#))
        XCTAssertThrowsError(try PromptTemplateEngine.importJSON("not json"))

        let entry = custom("custom.x", promptTemplate: "{{clipboard}}")
        let upserted = PromptTemplateStore.upsert(entry, in: pinned)
        XCTAssertEqual(upserted, pinned + [entry])
        var renamed = entry
        renamed.name = "改名"
        XCTAssertEqual(PromptTemplateStore.upsert(renamed, in: upserted).last, renamed, "同 id 原位替换")
        XCTAssertEqual(PromptTemplateStore.remove(id: "custom.x", from: upserted), pinned)
        XCTAssertFalse(PromptTemplateStore.toggleEnabled(id: "builtin.summarize", in: pinned).first?.enabled ?? true)
        XCTAssertTrue(pinned[0].enabled, "纯函数不改动入参")
    }

    // MARK: - 仓库持久化

    func testStorePersistsToInjectedSuiteAndFallsBackToBuiltIns() throws {
        let suite = "cf.promptProtocolTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PromptTemplateStore(defaults: defaults)
        XCTAssertEqual(store.specs, PromptTemplateEngine.builtInSpecs, "未持久化时回退内置模板")

        let entry = custom("custom.only", promptTemplate: "{{clipboard}}")
        store.save([entry])
        XCTAssertEqual(store.specs, [entry])
        XCTAssertNotNil(defaults.string(forKey: PromptTemplateStore.storageKey))

        defaults.set("corrupted", forKey: PromptTemplateStore.storageKey)
        XCTAssertEqual(store.specs, PromptTemplateEngine.builtInSpecs, "解码失败时回退内置模板")
    }
}
