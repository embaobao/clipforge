import Foundation
import AppKit

/// AI 智能动作对应的模板 / 指令 / 系统提示词。
private struct SmartAISpec {
    let label: String
    let instruction: String
    let systemPrompt: String
    let presetID: String?
}

/// 顶部内容感知智能按钮组：配置持久化、动作分发、AI 流式直达与标签 / 分组 / 脱敏闭环。
extension AppModel {
    /// 当前条目对应的智能内容类别（正文为真实存在的本地路径时按文件处理）。
    func smartKind(for clip: ClipItem) -> SmartContentKind {
        SmartActions.detectKind(
            clip.content, kind: clip.kind, url: clip.url,
            hasImage: clip.imageFile != nil, hasFile: !clip.filePaths.isEmpty,
            hasLocalPath: ClipAttachments.localPath(in: clip.content) != nil
        )
    }

    /// 当前条目启用的智能动作（总开关关闭或多选态时为空）。
    func smartActions(for clip: ClipItem) -> [SmartActionKind] {
        guard smartActionsConfig.isEnabled, selectedClipIDs.isEmpty else { return [] }
        return smartActionsConfig.enabledActions(for: smartKind(for: clip))
    }

    /// 密钥类条目的琥珀提示预览（前后脱敏，绝不展示原密钥）。
    func smartSecretPreview(for clip: ClipItem) -> String? {
        guard smartKind(for: clip) == .secretToken else { return nil }
        let masked = SmartActions.maskEdges(clip.content)
        let firstLine = masked.split(separator: "\n").first.map(String.init) ?? masked
        guard !firstLine.isEmpty else { return nil }
        return firstLine.count > 28 ? String(firstLine.prefix(28)) + "…" : firstLine
    }

    /// 启停顶部智能条并持久化。
    func setSmartActionsEnabled(_ enabled: Bool) {
        guard smartActionsConfig.isEnabled != enabled else { return }
        smartActionsConfig.isEnabled = enabled
        smartActionsConfig.save()
    }

    /// 勾选 / 取消某类别动作；超过每类 4 个上限时提示并拒绝。
    @discardableResult
    func toggleSmartAction(_ action: SmartActionKind, for kind: SmartContentKind) -> Bool {
        var config = smartActionsConfig
        guard config.toggleAction(action, for: kind) else {
            showToast("每类最多 \(SmartActionsConfig.maxButtonsPerKind) 个快捷按钮")
            return false
        }
        smartActionsConfig = config
        smartActionsConfig.save()
        return true
    }

    /// 恢复智能条默认动作配置并持久化。
    func resetSmartActions() {
        var config = smartActionsConfig
        config.resetActions()
        smartActionsConfig = config
        smartActionsConfig.save()
        showToast("已恢复默认智能快捷按钮")
    }

    /// ⌥1–⌥4 直触发顶部第 N 个智能按钮；无该按钮或输入态时安全忽略。
    func triggerSmartActionShortcut(_ number: Int) {
        guard (1...SmartActionsConfig.maxButtonsPerKind).contains(number),
              let clip = currentClip else { return }
        let actions = smartActions(for: clip)
        let index = number - 1
        guard actions.indices.contains(index) else { return }
        performSmartAction(actions[index], clip: clip)
    }

    /// 执行智能动作：脱敏 / 打标 / 分组 / 删除 / 本地变换 / AI 流式直达。
    func performSmartAction(_ action: SmartActionKind, clip overrideClip: ClipItem? = nil) {
        guard let clip = overrideClip ?? currentClip else {
            showToast("没有可操作的条目")
            return
        }
        switch action {
        case .redactCopy:
            _ = copyToPasteboardMarked(SmartActions.maskEdges(clip.content))
            showToast("已复制脱敏内容")
        case .tagSensitive:
            addTag("敏感", to: clip.id)
        case .tag, .group:
            openSmartPicker(for: clip, tagMode: action == .tag)
        case .delete:
            _ = deleteClip(clip.id)
        case .formatJSON:
            guard let formatted = Self.prettyJSON(clip.content) else {
                showToast("当前内容不是有效 JSON")
                return
            }
            _ = copyToPasteboardMarked(formatted)
            showToast("已复制格式化 JSON")
        case .compact:
            _ = copyToPasteboardMarked(core.compactSingleLine(clip.content))
            showToast("已复制压缩单行")
        case .compressKeyLines:
            _ = copyToPasteboardMarked(SmartActions.compressKeyLines(clip.content))
            showToast("已复制关键行")
        case .stripTracking:
            let source = clip.url ?? clip.content
            let cleaned = SmartActions.stripTrackingParams(source)
            guard cleaned != source.trimmingCharacters(in: .whitespacesAndNewlines) else {
                showToast("未发现跟踪参数")
                return
            }
            _ = copyToPasteboardMarked(cleaned)
            showToast("已复制去跟踪参数链接")
        case .openLink:
            let link = clip.url ?? Self.firstURL(in: clip.content)
            guard let link, let url = URL(string: link) else {
                showToast("未找到可打开的链接")
                return
            }
            NSWorkspace.shared.open(url)
            showToast("已打开链接")
        case .ocr:
            runSmartOCR(clip)
        case .copyFilePaths:
            copyFilePaths(clip)
        case .revealInFinder:
            revealClipInFinder(clip)
        case .diagnose, .explainCode, .translateExplain, .translate, .polish, .summarize, .extractTodos:
            startSmartAIDispatch(action: action, clip: clip)
        }
    }

    // MARK: - 内部实现

    /// 打开现有极简打标 / 归组浮层，并预定位到标签或分组的第一项。
    private func openSmartPicker(for clip: ClipItem, tagMode: Bool) {
        if currentClip?.id != clip.id {
            selectClip(clip.id, openCompanion: false)
        }
        let options = pickerOptions
        guard !options.isEmpty else {
            showToast(tagMode ? "暂无标签 · 可在搜索框输入 #标签 筛选" : "暂无分组 · 点筛选条右侧 + 新建")
            return
        }
        let candidates = options.enumerated().filter { tagMode ? $0.element.isTag : !$0.element.isTag }
        groupPickerIndex = candidates.first?.offset ?? 0
        overlayHostOnCompanion = false
        showShortcutHelp = false
        showGroupPicker = true
    }

    /// 图片条目：后台 OCR 后直接复制识别文本，失败保留原有提示。
    private func runSmartOCR(_ clip: ClipItem) {
        guard let imageFile = clip.imageFile else {
            showToast("当前条目不是图片")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let text = await self.recognizeImageText(imageFile: imageFile) else { return }
            _ = self.copyToPasteboardMarked(text)
            self.showToast("OCR 已识别并复制 \(text.count) 字")
        }
    }

    /// 展开 Companion 优化态并立刻按匹配模板 / 指令发起真实流式生成。
    private func startSmartAIDispatch(action: SmartActionKind, clip: ClipItem) {
        let kind = smartKind(for: clip)
        let spec = Self.smartAISpec(for: action, kind: kind)
        if let presetID = spec.presetID,
           promptPresets.contains(where: { $0.id == presetID }) {
            selectedPresetID = presetID
        } else if let match = promptPresets.first(where: { $0.label == spec.label }) {
            selectedPresetID = match.id
        }
        dispatchPrompt = spec.instruction
        lastTemplateLabel = spec.label
        lastInputPreview = SmartActions.inputPreview(
            for: clip.content, isSensitive: clip.isSensitive || kind == .secretToken
        )
        companionOpen = true
        companionMode = .dispatch
        dispatchInputFocused = false
        startDispatch(
            clip: clip, original: clip.content, instruction: spec.instruction,
            systemPrompt: spec.systemPrompt, templateLabel: spec.label
        )
    }

    /// 智能动作到常用模板 / 专用提示词的路由表。
    private static func smartAISpec(for action: SmartActionKind, kind: SmartContentKind) -> SmartAISpec {
        switch action {
        case .diagnose:
            return SmartAISpec(
                label: "诊断报错",
                instruction: "诊断这段报错：定位根因、证据与修复步骤",
                systemPrompt: "你是资深故障诊断工程师。分析用户给出的报错日志、堆栈与 HTTP 状态，按「根因 / 证据 / 修复步骤 / 验证方式」输出；保留原始错误码与关键堆栈行，只依据可见内容作答，不臆测。",
                presetID: nil
            )
        case .translateExplain:
            return SmartAISpec(
                label: "翻译字段/解释",
                instruction: "翻译并逐字段解释这段 JSON",
                systemPrompt: "你是 API 与数据解释助手。把 JSON 中的字段名和值翻译成中文，并逐字段解释含义，保持原结构清晰，只输出结果，不要寒暄。",
                presetID: nil
            )
        case .explainCode:
            return spec(templateID: "cf_code_explain", label: "代码解释", fallbackInstruction: "逐段解释代码用途、关键步骤与注意事项")
        case .polish:
            return spec(templateID: "cf_polish", label: kind == .prompt ? "润色改写" : "润色", fallbackInstruction: "润色改写这段内容，保持原意与格式")
        case .summarize:
            return spec(templateID: "cf_summarize", label: "精简总结", fallbackInstruction: "精简总结这段内容，保留关键事实与结论")
        case .translate:
            return spec(templateID: "cf_translate_zh", label: "翻译成中文", fallbackInstruction: "翻译成自然流畅的简体中文，保持格式")
        case .extractTodos:
            return spec(templateID: "cf_todo", label: "提炼待办", fallbackInstruction: "提炼可执行待办，每条一行以「- 」开头")
        default:
            return SmartAISpec(
                label: "AI 生成",
                instruction: "请给出简洁可用结果",
                systemPrompt: "直接给出可用结果，不要寒暄，保留原文中的 {{变量}} 占位符。",
                presetID: nil
            )
        }
    }

    /// 从常用模板构造 AI 规格；找不到时回退克制默认指令。
    private static func spec(templateID: String, label: String, fallbackInstruction: String) -> SmartAISpec {
        let template = CommonTemplates.template(id: templateID)
        return SmartAISpec(
            label: label,
            instruction: template?.subtitle ?? fallbackInstruction,
            systemPrompt: template?.systemPrompt ?? "直接给出可用结果，不要寒暄，保留原文中的 {{变量}} 占位符。",
            presetID: templateID
        )
    }
}
