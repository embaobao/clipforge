import Foundation

/// 一次悬浮动作条直达生成请求：槽位动作 + 原稿 + 拼装好的提示词。运行中据此接管收尾；结束后保留供「重试」与 ⌘R 再生成。
struct SpotlightRunRequest: Sendable {
    /// 槽位动作标识：`summarize`（⌥1）或 `agentPrompt`（⌥2）。
    let actionID: String
    /// 原稿条目（绝不覆盖；完成后位于列表第 2 条）。
    let clip: ClipItem
    let systemPrompt: String
    let userPrompt: String
    /// 快捷提示词协议模板；非 nil 时收尾改走模板守卫校验并按 `delivery` 落点（见 `AppModel+PromptProtocol.swift`）。
    var promptSpec: PromptTemplateSpec? = nil
}

/// 悬浮动作条极速闭环（提案 floating-prompt-action-bar）：槽位解析、⌥1–⌥4 路由，以及 ⌥1 / ⌥2 的无回填直达生成——
/// 复用 `startDispatch` 的通道 / 流式 / output_guard，校验通过即作为新记录置顶并写入剪贴板，失败绝不写入错误文本。
extension AppModel {
    /// 当前 4 颗槽位：跟随选中条目的内容类型与敏感标记（⌥1 / ⌥2 固定）；智能按钮总开关关闭时只保留 ⌥1 / ⌥2；
    /// 无选中条目按普通文本给默认槽位。
    var spotlightSlots: [SpotlightActionSlot] {
        guard let clip = currentClip else {
            return resolveSlots(for: SmartContentKind.text.rawValue, isSensitive: false)
        }
        let slots = resolveSlots(for: smartKind(for: clip).rawValue, isSensitive: clip.isSensitive)
        return smartActionsConfig.isEnabled ? slots : Array(slots.prefix(2))
    }

    /// ⌥1–⌥4：触发当前第 N 颗槽位；越界安全忽略。
    func triggerSpotlightSlotNumber(_ number: Int) {
        let slots = spotlightSlots
        guard slots.indices.contains(number - 1) else { return }
        triggerSpotlightSlot(slots[number - 1])
    }

    /// 执行一颗槽位：⌥1 / ⌥2 走无回填直达生成（运行中再点同一钮即停止）；文件「默认打开」复用 ⌘O；
    /// 其余动作复用 `performSmartAction`（本地变换即时零阻塞，AI 类走 Companion 结果卡）。
    func triggerSpotlightSlot(_ slot: SpotlightActionSlot) {
        guard let clip = currentClip else {
            showToast("没有可操作的条目")
            return
        }
        if spotlightRunningActionID == slot.actionID {
            cancelActiveDispatch()
            return
        }
        switch slot.actionID {
        case SpotlightPromptTemplates.summarizeSlotID, SpotlightPromptTemplates.agentPromptSlotID:
            runSpotlightTemplate(slot.actionID, clip: clip)
        case SpotlightPromptTemplates.openDefaultSlotID:
            openClip(clip, with: nil)
        default:
            guard let action = SmartActionKind(rawValue: slot.actionID) else { return }
            if isSpotlightSlotDisabled(action, kind: smartKind(for: clip)) {
                showToast("「\(slot.title)」已在设置中停用")
                return
            }
            performSmartAction(action, clip: clip)
        }
    }

    /// ⌘R：用上一次悬浮条 ⌥1 / ⌥2 的槽位对当前选中条目再生成一版（原稿在列表第 2 条时选中后即可重来）；
    /// 没有记录或正在生成时忽略并返回 false。
    @discardableResult
    func retryLastSpotlightSlot() -> Bool {
        guard let request = spotlightRequest, !isDispatchRunning, let clip = currentClip else { return false }
        runSpotlightTemplate(request.actionID, clip: clip)
        return true
    }

    /// 发起一次直达生成（⌥1 总结提炼 / ⌥2 优化 Agent 提示词）：复用 `startDispatch` 的通道 / 流式 / output_guard，
    /// 只多记一份请求供收尾置顶；不弹出 Companion（已打开的优化态会自然展示流式吐字），运行中对应圆钮呼吸。
    func runSpotlightTemplate(_ actionID: String, clip: ClipItem) {
        if let message = dispatchReadinessError() {
            showToast(message)
            return
        }
        guard !isDispatchRunning else {
            showToast("正在生成中，可稍候再试")
            return
        }
        let title = SpotlightPromptTemplates.pinnedTitle(forSlotID: actionID) ?? "AI 生成"
        let systemPrompt: String
        let userPrompt: String
        if actionID == SpotlightPromptTemplates.agentPromptSlotID {
            systemPrompt = spotlightSystemPrompt(
                templateID: SpotlightPromptTemplates.agentPromptTemplateID,
                fallback: SpotlightPromptTemplates.agentPromptSystemPrompt
            )
            userPrompt = SpotlightPromptTemplates.buildAgentUserPrompt(
                content: clip.content,
                sourceApp: spotlightSourceApp ?? clip.app,
                extraContext: spotlightExtraContext(for: clip),
                kindLabel: smartKind(for: clip).title
            )
        } else {
            systemPrompt = spotlightSystemPrompt(
                templateID: SpotlightPromptTemplates.summarizeTemplateID,
                fallback: SpotlightPromptTemplates.summarizeSystemPrompt
            )
            userPrompt = clip.content
        }
        spotlightRequest = SpotlightRunRequest(
            actionID: actionID, clip: clip, systemPrompt: systemPrompt, userPrompt: userPrompt
        )
        spotlightRunningActionID = actionID
        startDispatch(
            clip: clip, original: clip.content, instruction: title,
            systemPrompt: systemPrompt, templateLabel: title, userPrompt: userPrompt
        )
        // 通道被同步拦截（未选模型 / 网关缺失）时运行尚未开始，立即复位圆钮运行态。
        if !isDispatchRunning { spotlightRunningActionID = nil }
    }

    // MARK: - 收尾（由 finalizeDispatchOutput / applyDispatchFailure / cancelActiveDispatch 调用）

    /// 生成结束：output_guard 完全通过才把结果作为新记录置顶并写入剪贴板；执行失败 / 校验不可用 / 告警 / 阻断一律不写，仅提示可重试。
    func completeSpotlightRun(_ request: SpotlightRunRequest, text: String, validation: OutputValidationModel?, failed: Bool) {
        spotlightRunningActionID = nil
        // 快捷提示词协议：核心守卫只拦阻断项（空输出 / 报错回吐 / 密钥回泄 / 校验不可用），其余交给模板自身守卫与输出格式校验。
        if let spec = request.promptSpec {
            let blocked = validation == nil || validation?.isBlocked == true
            completePromptTemplateRun(
                spec, request: request, text: text, failed: failed || blocked,
                failure: failed ? "执行失败" : spotlightValidationMessage(validation)
            )
            return
        }
        guard !failed, let validation, validation.isOK else {
            failSpotlightRun(request, message: failed ? "执行失败" : spotlightValidationMessage(validation))
            return
        }
        pinSpotlightResult(text.trimmingCharacters(in: .whitespacesAndNewlines), request: request)
    }

    /// 生成失败：原稿与剪贴板都不动，清运行态并给出带「重试」入口的提示。
    func failSpotlightRun(_ request: SpotlightRunRequest, message: String) {
        spotlightRunningActionID = nil
        let title = request.promptSpec?.name ?? SpotlightPromptTemplates.pinnedTitle(forSlotID: request.actionID) ?? "生成"
        showToast(
            "\(title)未完成：\(message) · 未改动剪贴板",
            undo: { [weak self] in
                // 快捷提示词按同一份渲染输入重试；⌥1 / ⌥2 槽位按原条目重跑。
                if let spec = request.promptSpec {
                    self?.executePromptTemplate(spec, preRenderedInput: request.userPrompt)
                } else {
                    self?.runSpotlightTemplate(request.actionID, clip: request.clip)
                }
            },
            actionTitle: "重试",
            duration: 6
        )
    }

    // MARK: - 内部

    /// ⌥3 / ⌥4 智能槽位是否被设置页停用：多选态整体让位；在设置里对该类别取消勾选的动作不再执行（不可勾选的动作不受影响）。
    private func isSpotlightSlotDisabled(_ action: SmartActionKind, kind: SmartContentKind) -> Bool {
        guard selectedClipIDs.isEmpty else { return true }
        guard SmartActionsConfig.allActions(for: kind).contains(action) else { return false }
        return !smartActionsConfig.enabledActions(for: kind).contains(action)
    }

    /// 置顶模板当前生效的系统提示词：优先设置页编辑后的版本，配置里没有时用内置常量（单一事实源）。
    private func spotlightSystemPrompt(templateID: String, fallback: String) -> String {
        guard let template = CommonTemplates.template(id: templateID) else { return fallback }
        let prompt = templatePreset(template).systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return prompt.isEmpty ? fallback : prompt
    }

    /// ⌥2 的补充要求：悬浮胶囊里非空、且不是选中条目中已有的文字（纯检索词 / #标签 筛选不当作指令）。
    func spotlightExtraContext(for clip: ClipItem) -> String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.hasPrefix("#") else { return nil }
        return (clip.title + "\n" + clip.content).localizedCaseInsensitiveContains(text) ? nil : text
    }

    /// 结果置顶：按「结果通过检查后自动复制」开关写剪贴板（先标记自身写回，防止被再次采集），再经 `pinResult` 置顶并收尾。
    private func pinSpotlightResult(_ text: String, request: SpotlightRunRequest) {
        if appConfig?.autoCopyResult ?? true {
            clipboardWatcher?.markSelfWrite()
            _ = copyToPasteboardMarked(text)
        }
        pinResult(text, original: request.clip, source: "ClipForge") { [weak self] clip in
            self?.didPinSpotlightResult(clip, message: nil)
        }
    }

    /// 结果置顶：先重申原稿、再写入新结果（SQLite 按内容去重并置顶），保证新结果第 1 条、原稿第 2 条；
    /// `source` 为新结果的来源应用名（悬浮条直达为 ClipForge，快捷提示词为模板名），落库后回传新条目；无 DB 环境回退内存列表。
    func pinResult(_ text: String, original: ClipItem?, source: String, completion: ((ClipItem?) -> Void)? = nil) {
        if nativeClipsMode {
            DispatchQueue.global(qos: .userInitiated).async {
                if let original {
                    _ = try? RustCoreClient.shared.clipsUpsert(
                        content: original.content,
                        appName: original.app == "剪贴板" ? nil : original.app,
                        kind: original.kind,
                        url: original.url,
                        tags: original.tags,
                        isSensitive: original.isSensitive,
                        imageFile: original.imageFile,
                        html: original.html,
                        rtf: original.rtf,
                        filePaths: original.filePaths
                    )
                }
                let result = try? RustCoreClient.shared.clipsUpsert(content: text, appName: source)
                DispatchQueue.main.async { completion?(result?.clip?.toClipItem()) }
            }
        } else if let store = core as? InMemoryCoreStore {
            if let original { store.insertClip(original) }
            var item = makeSpotlightClip(text)
            item.app = source
            store.insertClip(item)
            completion?(item)
        }
    }

    /// 置顶落库后：清空检索条件让新结果与原稿同页可见，选中新结果（↵ / ⌘V 直接可用）并刷新第 1 页；
    /// `message` 缺省时按自动复制开关给文案。
    func didPinSpotlightResult(_ clip: ClipItem?, message: String? = nil) {
        if !query.isEmpty { query = "" }
        if groupFilter != "all" { setGroupFilter("all") }
        if currentPage != 0 { currentPage = 0 }
        if let id = clip?.id { selectClip(id, openCompanion: false) }
        if nativeClipsMode {
            reloadNativeClips()
        } else {
            ensureSelectionVisible()
            bump()
        }
        showToast(message ?? ((appConfig?.autoCopyResult ?? true) ? "已生成并置顶 · 可直接 ⌘V 键入" : "已生成并置顶"))
    }

    /// 校验结果 → 一句话原因（优先首条问题文案）。
    private func spotlightValidationMessage(_ validation: OutputValidationModel?) -> String {
        guard let validation else { return "输出校验不可用，已拦截" }
        return validation.issues.first?.message ?? (validation.isWarn ? "输出需要人工确认" : "输出校验未通过")
    }

    /// 生成结果转成全新条目：来源 ClipForge、标题取首行、字段按内容提取、时间「刚刚」。
    private func makeSpotlightClip(_ text: String) -> ClipItem {
        var clip = makeClip(text, title: ClipStyle.firstLine(text))
        clip.id = "spotlight-\(UUID().uuidString.prefix(8))"
        clip.time = "刚刚"
        clip.fields = ClipStyle.extractFields(content: text, url: nil)
        return clip
    }
}
