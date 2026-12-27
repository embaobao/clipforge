import XCTest
@testable import ClipForgeNative

/// 「生成新快捷提示词」M2：五类内容的启发式 delivery / outputFormat / 脱敏保护、`{{变量}}` 抽取，以及 AI 生成结果的安全解析。
final class PromptDraftGeneratorTests: XCTestCase {
    private let secret = "sk-" + "p1234567890" + "cdef"

    private func clip(_ content: String, kind: String = "TEXT", title: String = "", sensitive: Bool = false, url: String? = nil) -> ClipItem {
        ClipItem(id: "c", kind: kind, groupID: nil, app: "Safari", time: "", isFavorite: false, title: title, content: content,
                 sense: nil, fields: [], diffAfter: "", isSensitive: sensitive, url: url)
    }

    private func draft(_ content: String, kind: String = "TEXT", title: String = "", sensitive: Bool = false, url: String? = nil) -> PromptTemplateSpec {
        PromptDraftGenerator.buildHeuristicDraft(from: clip(content, kind: kind, title: title, sensitive: sensitive, url: url))
    }

    // MARK: - 启发式协议推断

    func testErrorLogCodeAndJSONDraftsShowInDetailAsMarkdown() {
        let error = draft("Exception Type: EXC_BREAKPOINT (SIGTRAP)\n  at main.swift:12")
        XCTAssertEqual(error.delivery, .showInDetail)
        XCTAssertEqual(error.outputFormat, .markdown)
        XCTAssertEqual(error.icon, "stethoscope")
        XCTAssertEqual(error.acceptedKinds, [.errorLog])
        XCTAssertEqual(error.promptTemplate, "请诊断以下报错的根因：\n\n【原文开始】\n{{clipboard}}\n【原文结束】")
        for (content, kind, icon, name) in [
            ("func main() {\n  let x = 1\n}", "CODE", "chevron.left.forwardslash.chevron.right", "代码解释"),
            (#"{"name":"clipforge","count":2}"#, "JSON", "curlybraces.square", "JSON 解读")
        ] {
            let spec = draft(content, kind: kind)
            XCTAssertEqual(spec.delivery, .showInDetail)
            XCTAssertEqual(spec.outputFormat, .markdown)
            XCTAssertEqual(spec.icon, icon)
            XCTAssertEqual(spec.name, name, "无标题时按类别命名")
        }
    }

    func testLinkAndPlainTextDraftsInsertTopAndCopy() {
        let link = draft("https://example.com/docs", kind: "LINK", url: "https://example.com/docs")
        XCTAssertEqual(link.delivery, .insertTopAndCopy)
        XCTAssertEqual(link.outputFormat, .plainText)
        XCTAssertEqual(link.acceptedKinds, [.link])
        XCTAssertTrue(link.promptTemplate.hasSuffix("：\n\n【原文开始】\n{{clipboard}}\n【原文结束】"))
        let text = draft("今天天气不错，适合散步。")
        XCTAssertEqual(text.delivery, .insertTopAndCopy)
        XCTAssertEqual(text.outputFormat, .plainText)
        XCTAssertEqual(text.promptTemplate, "{{clipboard}}")
        XCTAssertEqual(text.name, "新快捷提示词")
    }

    func testSecretTokenDraftMasksKeyEverywhereAndOnlyCopies() {
        let spec = draft("OPENAI_API_KEY=" + secret + "\nNEXT=line", title: secret)
        XCTAssertEqual(spec.delivery, .copyOnly, "密钥材料绝不自动键入 / 置顶")
        XCTAssertEqual(spec.outputFormat, .plainText)
        XCTAssertEqual(spec.acceptedKinds, [.secretToken])
        XCTAssertEqual(spec.name, "sk-p••••cdef", "标题里的密钥同样脱敏")
        XCTAssertEqual(spec.promptTemplate, "OPENAI_API_KEY=sk-p••••cdef\nNEXT=line\n\n【原文开始】\n{{clipboard:masked}}\n【原文结束】")
        XCTAssertTrue(spec.subtitle.contains("已脱敏"))
        XCTAssertFalse(spec.promptTemplate.contains(secret))

        // Rust 侧标记敏感的无空白短句：先脱敏且只用脱敏变量；未标记时保留原文（不被 maskEdges 当成单个密钥串整体打码）
        let flagged = draft("翻译成英文", kind: "PROMPT", sensitive: true).promptTemplate
        XCTAssertEqual(flagged, "翻译••••英文\n\n【原文开始】\n{{clipboard:masked}}\n【原文结束】")
        XCTAssertEqual(draft("翻译成英文", kind: "PROMPT").promptTemplate, "翻译成英文\n\n【原文开始】\n{{clipboard}}\n【原文结束】")
    }

    func testPromptWithExistingPlaceholdersIsKeptVerbatim() {
        let body = "把{{文本}}翻译成{{目标语言:英文}}，只输出译文"
        let spec = draft(body)
        XCTAssertEqual(spec.delivery, .insertTopAndCopy)
        XCTAssertEqual(spec.outputFormat, .promptBlock)
        XCTAssertTrue(spec.guards.preservePlaceholders, "输出不得弄丢运行时变量")
        XCTAssertEqual(spec.acceptedKinds, [.prompt])
        XCTAssertEqual(spec.promptTemplate, body)
        XCTAssertEqual(PromptTemplateEngine.runtimeVariables(in: spec).map(\.name), ["文本", "目标语言"])
    }

    func testPromptVariablesAreExtractedWithOriginalAsDefault() {
        let body = "帮我总结 https://example.com/docs/123 的要点，写成 200 字，参考 /Users/emo/notes.md 与 GPT-4 的 3.14 约定"
        let spec = draft(body)
        XCTAssertEqual(spec.promptTemplate, "帮我总结 {{链接:https://example.com/docs/123}} 的要点，写成 {{数字:200}} 字，参考 {{路径:/Users/emo/notes.md}} 与 GPT-4 的 3.14 约定")
        XCTAssertEqual(PromptTemplateEngine.runtimeVariables(in: spec).map(\.name), ["链接", "数字", "路径"])
        XCTAssertEqual(PromptTemplateEngine.renderInput(spec, context: PromptClipboardContext.from(text: "x")), body, "默认值即原文，不填变量可原样还原")
        XCTAssertTrue(spec.subtitle.contains("已抽取 3 个变量"))
        XCTAssertTrue(spec.guards.preservePlaceholders)
        // 无可变段的提示词：原文即指令，追加 {{clipboard}} 对当前剪贴板生效
        XCTAssertEqual(draft("帮我写一个简洁专业的周报，突出量化成果").promptTemplate,
                       "帮我写一个简洁专业的周报，突出量化成果\n\n【原文开始】\n{{clipboard}}\n【原文结束】")
    }

    // MARK: - AI 生成结果解析

    private var fallback: PromptTemplateSpec { draft("帮我写周报") }

    func testParseGeneratedSpecAcceptsPlainAndFencedJSON() {
        let json = #"{"name":"周报助手","subtitle":"量化成果周报","icon":"doc.text","group":"工作","promptTemplate":"根据{{clipboard}}写周报","systemPrompt":"只输出周报","outputFormat":"markdown","delivery":"showInDetail","acceptedKinds":["text","prompt"]}"#
        let base = fallback
        let plain = PromptDraftGenerator.parseGeneratedSpec(raw: json, fallback: base)
        XCTAssertEqual(plain.name, "周报助手")
        XCTAssertEqual(plain.subtitle, "量化成果周报")
        XCTAssertEqual(plain.icon, "doc.text")
        XCTAssertEqual(plain.group, "工作")
        XCTAssertEqual(plain.promptTemplate, "根据{{clipboard}}写周报")
        XCTAssertEqual(plain.systemPrompt, "只输出周报")
        XCTAssertEqual(plain.outputFormat, .markdown)
        XCTAssertEqual(plain.delivery, .showInDetail)
        XCTAssertEqual(plain.acceptedKinds, [.text, .prompt])
        let fenced = PromptDraftGenerator.parseGeneratedSpec(raw: "好的，以下是结果：\n```json\n" + json + "\n```\n希望有帮助", fallback: base)
        XCTAssertEqual(fenced, plain)
    }

    func testParseGeneratedSpecFallsBackPerFieldAndNeverCrashes() {
        let base = fallback
        let partial = PromptDraftGenerator.parseGeneratedSpec(
            raw: #"{"name":"  ","promptTemplate":"提炼{{clipboard}}要点","outputFormat":"yaml","delivery":"autoPaste","acceptedKinds":["robot","errorLog"]}"#,
            fallback: base
        )
        XCTAssertEqual(partial.name, base.name, "空名称回退")
        XCTAssertEqual(partial.promptTemplate, "提炼{{clipboard}}要点")
        XCTAssertEqual(partial.outputFormat, base.outputFormat, "非法枚举回退")
        XCTAssertEqual(partial.delivery, .autoPaste)
        XCTAssertEqual(partial.acceptedKinds, [.errorLog], "只保留合法类型")
        XCTAssertEqual(partial.id, base.id)
        XCTAssertEqual(partial.guards, base.guards)
        XCTAssertEqual(PromptDraftGenerator.parseGeneratedSpec(raw: #"{"acceptedKinds":[]}"#, fallback: base).acceptedKinds, [], "空数组 = 全部适用")
        for raw in ["", "不是 JSON", "{broken", #"["a"]"#, #"{"promptTemplate":""}"#, "null"] {
            XCTAssertEqual(PromptDraftGenerator.parseGeneratedSpec(raw: raw, fallback: base), base, raw)
        }
    }

    func testGeneratorRequestMasksSecretsAndSystemPromptCoversEveryEnumValue() {
        let prompt = PromptDraftGenerator.generatorUserPrompt(for: clip("OPENAI_API_KEY=" + secret), kind: .secretToken)
        XCTAssertEqual(prompt, "内容类别：密钥 / Token\n\n【内容开始】\nOPENAI_API_KEY=sk-p••••cdef\n【内容结束】")
        XCTAssertFalse(prompt.contains(secret))
        for value in PromptOutputFormat.allCases.map(\.rawValue) + PromptDeliveryPolicy.allCases.map(\.rawValue) + SmartContentKind.allCases.map(\.rawValue) {
            XCTAssertTrue(PromptDraftGenerator.generatorSystemPrompt.contains(value), value)
        }
    }
}
