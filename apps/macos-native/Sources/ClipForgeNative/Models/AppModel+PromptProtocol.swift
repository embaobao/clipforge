import AppKit

extension Notification.Name {
    /// 快捷提示词 `.autoPaste` 落点：`object` 为已写入剪贴板的文本，PanelManager 据此走统一回贴通道（激活原应用并 ⌘V）。
    static let cfPasteTextBack = Notification.Name("dev.clipforge.pasteTextBack")
}

/// 编排器直达请求：AppModel 写入待选模板 id（`*` 表示只展开不选中），设置页 `SettingsOnboardSection` 消费后清空。
/// 经 `UserDefaults` 承载：设置窗口尚未创建时 `onAppear` 读得到，已打开时 `@AppStorage` 实时响应。
enum PromptEditorLaunch {
    static let key = "cf.promptTemplates.openEditor"

    /// 请求展开编排器并选中指定模板（nil 仅展开）。
    static func request(selecting templateID: String?) {
        UserDefaults.standard.set(templateID ?? "*", forKey: key)
    }
}

/// 快捷提示词协议执行接线（提案 prompt-shortcut-protocol P3）：模板读写、剪贴板上下文拼装、按 `delivery` 协议分流落点，
/// 以及「存为快捷提示词」草稿。纯本地模板 0ms 直接落点；AI 模板复用悬浮条直达生成的流式 / 收尾链路
/// （`SpotlightRunRequest.promptSpec`），输出经模板守卫校验，未通过绝不写剪贴板并给出带「重试」的提示。
/// 入口：主面板胶囊 `/` 前缀与悬浮条「更多」（选择面板见 `PromptPaletteOverlay`）、设置页编排器「试跑一次」、列表右键「存为快捷提示词」。
extension AppModel {
    // MARK: - 读写与上下文

    /// 当前快捷提示词模板（每次读仓库：设置页编排器与主面板下钻共享同一份）。
    var promptTemplates: [PromptTemplateSpec] { PromptTemplateStore.shared.specs }

    /// 收起主面板时调用：清掉 `/` 下钻指令（它不是搜索词），避免面板隐藏后下钻面板的键盘监听继续接管 ↑↓ / ↵ / Esc。
    func dismissPromptPalette() {
        if query.hasPrefix("/") { query = "" }
    }

    /// 执行模板时的剪贴板上下文：优先当前条目，无条目时读系统剪贴板最新文本；脱敏文本 / 内容类型 / 清洗链接由
    /// `PromptClipboardContext.from` 派生，`{{activeApp}}` 取唤起面板前的前台应用。
    var activeClipboardContext: PromptClipboardContext {
        let clip = currentClip
        return PromptClipboardContext.from(
            text: clip?.content ?? NSPasteboard.general.string(forType: .string) ?? "",
            sourceApp: clip?.app ?? "",
            url: clip?.url,
            activeApp: spotlightSourceApp ?? ""
        )
    }

    // MARK: - 执行

    /// 按协议执行一条模板：`renderInput` 注入变量后，纯本地模板立即按 `delivery` 落点；AI 模板交给流式链路，收尾再校验并落点。
    /// `preRenderedInput` 为 `TemplateVarFillView` 填好运行时变量后的完整输入（内置变量已替换），传入时不再渲染。
    func executePromptTemplate(_ spec: PromptTemplateSpec, runtimeValues: [String: String] = [:], preRenderedInput: String? = nil) {
        let context = activeClipboardContext
        let input = preRenderedInput ?? PromptTemplateEngine.renderInput(spec, context: context, runtimeValues: runtimeValues)
        if spec.execution == .localRender {
            deliverPromptOutput(input, spec: spec, source: currentClip, pinsResult: false)
        } else {
            startPromptTemplateRun(spec, input: input, fallbackContent: context.text)
        }
    }

    /// 发起 AI 模板生成：复用悬浮条直达生成的请求 / 流式 / 收尾链路；`actionID` 取模板 id（不对应任何圆钮，故无呼吸态）。
    /// 通道被同步拦截（未选模型 / 网关缺失）时运行尚未开始，立即复位运行态。
    private func startPromptTemplateRun(_ spec: PromptTemplateSpec, input: String, fallbackContent: String) {
        if let message = dispatchReadinessError() {
            showToast(message)
            return
        }
        guard !isDispatchRunning else {
            showToast("正在生成中，可稍候再试")
            return
        }
        let clip = currentClip ?? makeClip(fallbackContent, title: spec.name)
        spotlightRequest = SpotlightRunRequest(
            actionID: spec.id, clip: clip, systemPrompt: spec.systemPrompt, userPrompt: input, promptSpec: spec
        )
        spotlightRunningActionID = spec.id
        startDispatch(
            clip: clip, original: clip.content, instruction: spec.name,
            systemPrompt: spec.systemPrompt, templateLabel: spec.name, userPrompt: input
        )
        if !isDispatchRunning { spotlightRunningActionID = nil }
    }

    /// AI 模板收尾（由 `completeSpotlightRun` 转入）：执行失败或核心守卫阻断一律不落点；否则按模板守卫与输出格式校验
    /// （`inputSource` 为渲染后的输入，用来核对占位符有没有丢），通过才按 `delivery` 分流。失败提示带「重试」。
    func completePromptTemplateRun(_ spec: PromptTemplateSpec, request: SpotlightRunRequest, text: String, failed: Bool, failure: String) {
        guard !failed else {
            failSpotlightRun(request, message: failure)
            return
        }
        let result = PromptTemplateEngine.validateOutput(text, against: spec, inputSource: request.userPrompt)
        guard result.isValid else {
            failSpotlightRun(request, message: result.issues.joined(separator: "；"))
            return
        }
        deliverPromptOutput(result.output, spec: spec, source: request.clip, pinsResult: true)
    }

    /// 协议落点分流（纯本地渲染与 AI 校验通过后共用）：`.copyOnly` 仅写剪贴板；`.showInDetail` 新条置顶后展开详情回显；
    /// `.insertTopAndCopy` 新条置顶第 1 条（原稿保留第 2 条）并写剪贴板；`.autoPaste` 写剪贴板并回贴原应用，AI 结果同时置顶留存。
    /// 写剪贴板一律经 `copyToPasteboardMarked`，先标记自身写回防止被再次采集。
    private func deliverPromptOutput(_ text: String, spec: PromptTemplateSpec, source: ClipItem?, pinsResult: Bool) {
        let copied = "已按「\(spec.name)」复制 · 可直接 ⌘V 键入"
        switch spec.delivery {
        case .copyOnly:
            // 流式收尾会紧随其后用 `autoCopyStatus` 提示同一句话；本地路径没有收尾，直接提示。
            autoCopyStatus = copied
            showToast(copied)
            _ = copyToPasteboardMarked(text)
        case .showInDetail:
            pinResult(text, original: source, source: spec.name) { [weak self] clip in
                guard let self else { return }
                self.didPinSpotlightResult(clip, message: "已按「\(spec.name)」生成新条 · 原稿保留")
                if let clip { self.openPreview(clipID: clip.id) }
            }
        case .insertTopAndCopy, .autoPaste:
            _ = copyToPasteboardMarked(text)
            if spec.delivery == .autoPaste { NotificationCenter.default.post(name: .cfPasteTextBack, object: text) }
            // 纯本地键入不留存；置顶并复制与 AI 键入结果都作为新条留存（原稿保留第 2 条）。
            if spec.delivery == .insertTopAndCopy || pinsResult {
                pinResult(text, original: source, source: spec.name) { [weak self] in
                    self?.didPinSpotlightResult($0, message: copied)
                }
            }
        }
    }

    // MARK: - 存为快捷提示词

    /// 右键「存为快捷提示词」：预填草稿写入仓库，并打开设置页「AI 助手与模板」的可视化编排器定位到该模板。
    func saveClipAsPromptTemplate(_ clip: ClipItem) {
        let spec = draftTemplate(from: clip)
        PromptTemplateStore.shared.save(PromptTemplateStore.upsert(spec, in: promptTemplates))
        PromptEditorLaunch.request(selecting: spec.id)
        NotificationCenter.default.post(name: .cfOpenSettingsAgents, object: nil)
        showToast("已存为快捷提示词「\(spec.name)」")
    }

    /// 由条目预填草稿：提示词类条目本身就是指令，正文 = 条目原文 + `{{clipboard}}`（对当前剪贴板生效）；其余内容只放
    /// `{{clipboard}}`，由用户在编排器里补充说法。适用类型取该条目的内容类型，默认 AI 生成 · 仅复制。
    func draftTemplate(from clip: ClipItem) -> PromptTemplateSpec {
        let kind = smartKind(for: clip)
        let body = clip.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return PromptTemplateSpec(
            id: "custom.\(UUID().uuidString.prefix(8))",
            name: clip.title.isEmpty ? "新快捷提示词" : String(clip.title.prefix(18)),
            subtitle: "来自剪贴板 · \(kind.title)",
            icon: "sparkles",
            group: "自定义",
            acceptedKinds: [kind],
            promptTemplate: kind == .prompt ? body + "\n\n【原文开始】\n{{clipboard}}\n【原文结束】" : "{{clipboard}}",
            outputFormat: .plainText,
            delivery: .copyOnly
        )
    }
}
