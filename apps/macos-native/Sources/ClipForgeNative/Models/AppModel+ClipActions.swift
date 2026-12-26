import Foundation

/// 预览态底部 `<1ms` 剪贴板快捷操作胶囊（点击秒拷 / 收藏，不消耗 Token）。
enum ClipQuickAction: String, CaseIterable, Identifiable, Sendable {
    case compact
    case stripBlankLines
    case formatJSON
    case redact
    case extractURL
    case translate
    case favorite

    var id: String { rawValue }

    /// 胶囊文案。
    var title: String {
        switch self {
        case .compact: return "压缩单行"
        case .stripBlankLines: return "去空行"
        case .formatJSON: return "格式化 JSON"
        case .redact: return "脱敏"
        case .extractURL: return "提取链接"
        case .translate: return "翻译"
        case .favorite: return "收藏"
        }
    }

    /// 悬浮说明。
    var help: String {
        switch self {
        case .compact: return "压缩为单行并复制"
        case .stripBlankLines: return "移除空行并复制"
        case .formatJSON: return "美化 JSON 并复制"
        case .redact: return "拦截 sk- / Bearer / AKIA / ghp_ 并复制"
        case .extractURL: return "提取第一条链接并复制"
        case .translate: return "走统一翻译管线自动降级（本机小模型 / 网关 / 在线）"
        case .favorite: return "收藏 / 取消收藏 ⌘⇧F"
        }
    }
}

extension ClipQuickAction {
    /// 详情预览态单键直达提示（T 翻译 / F 收藏）；无单键的动作为 nil，键帽提示保持克制。
    var singleKeyHint: String? {
        switch self {
        case .translate: return "T"
        case .favorite: return "F"
        default: return nil
        }
    }
}

/// 预览态快捷操作实现：确定性变换后秒写剪贴板，并标记自身写回避免重复采集。
extension AppModel {
    /// 执行单次原子动作（结构化 / 提炼 Todo / 压缩单行 / 脱敏），结果写入 Companion。
    func runAtomicAction(_ action: AtomicAction) {
        guard let clip = currentClip else { return }
        let result: DispatchResult
        switch action {
        case .structure:
            result = DispatchResult(
                head: "结构化结果 · 变量完整",
                body: clip.diffAfter.isEmpty ? clip.content : clip.diffAfter
            )
        case .todo:
            let source = clip.diffAfter.isEmpty ? clip.content : clip.diffAfter
            let titles = core.extractTodos(from: source)
            let body = titles.isEmpty ? source : titles.map { "- [ ] \($0)" }.joined(separator: "\n")
            result = DispatchResult(head: "已提炼 TODO · 可直写提醒事项", body: body)
        case .compact:
            result = DispatchResult(head: "单行紧凑", body: core.compactSingleLine(clip.content))
        case .redact:
            result = DispatchResult(head: "脱敏结果", body: core.redactSecrets(clip.content))
        }
        lastTemplateLabel = action.title
        lastInputPreview = SmartActions.inputPreview(for: clip.content, isSensitive: clip.isSensitive)
        lastPromptPreview = "本地确定性变换 · \(action.title)"
        outputValidation = nil; autoCopyStatus = nil; editingResult = false
        dispatchResult = result
        activeKey = action.rawValue
        bump()
    }

    /// 执行预览态快捷操作；失败时给出克制提示，不静默覆盖剪贴板。
    func performQuickAction(_ action: ClipQuickAction, clip: ClipItem) {
        switch action {
        case .favorite:
            toggleFavorite(clipID: clip.id)
        case .compact:
            copyAndToast(core.compactSingleLine(clip.content), message: "已复制单行")
        case .stripBlankLines:
            let stripped = clip.content
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .joined(separator: "\n")
            copyAndToast(stripped, message: "已复制去空行文本")
        case .formatJSON:
            guard let formatted = Self.prettyJSON(clip.content) else {
                showToast("当前内容不是有效 JSON")
                return
            }
            copyAndToast(formatted, message: "已复制格式化 JSON")
        case .redact:
            copyAndToast(core.redactSecrets(clip.content), message: "已复制脱敏文本")
        case .extractURL:
            guard let link = Self.firstURL(in: clip.content) else {
                showToast("未找到链接")
                return
            }
            copyAndToast(link, message: "已复制链接")
        case .translate:
            Task { @MainActor [weak self] in
                guard let self else { return }
                let outcome = await TranslateGateway.shared.translate(clip.content)
                switch outcome.status {
                case .ok, .cached:
                    let tag = outcome.status == .cached ? "缓存命中" : "已翻译"
                    let head = "翻译结果 · \(outcome.channel ?? "自动") · \(tag)"
                    self.outputValidation = nil
                    self.autoCopyStatus = nil
                    self.editingResult = false
                    self.editingResultDraft = outcome.text
                    self.dispatchResult = DispatchResult(head: head, body: outcome.text)
                    self.activeKey = "local-translate"
                    self.companionOpen = true
                    self.companionMode = .dispatch
                    self.bump()
                    self.showToast("翻译完成 · 可复制 / 替换 / 编辑")
                case .skipped:
                    self.showToast("已跳过翻译：\(outcome.error ?? "策略限制")")
                case .failed:
                    self.showToast("翻译失败：\(outcome.error ?? "未知错误")")
                }
            }
        }
    }

    /// 用当前翻译 / 派发结果替换来源剪贴条目正文（同步锚定快照），供预览快捷翻译「替换原文」使用。
    func replaceClipWithDispatchResult() {
        guard let clip = displayedCompanionClip ?? currentClip, let result = dispatchResult else {
            showToast("没有可替换的结果")
            return
        }
        let text = editingResult ? editingResultDraft : result.body
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("结果为空，无法替换")
            return
        }
        editingResult = false
        saveClipContent(clipID: clip.id, content: text)
        bump()
        showToast("已用结果替换原文")
    }

    /// 把离线格式化 / 变量填充结果存为新条（原条目绝不覆盖）：复用实时采集的写入路径——Rust SQLite 按内容哈希去重并置顶，
    /// 无 DB 环境回退内存列表；敏感标记取来源条目与结果检测的并集。
    func saveAsNewClip(_ text: String, source: ClipItem) {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            showToast("结果为空，无法存为新条")
            return
        }
        let url = ClipboardKind.detectURL(in: content, isURLType: false)
        handleClipboardCapture(ClipboardCapture(
            content: content,
            kind: ClipboardKind.classify(content: content, isURL: url != nil),
            url: url,
            appName: source.app,
            isSensitive: source.isSensitive || ClipboardPrivacy.isSensitive(content)
        ))
        showToast("已存为新条 · 原条目保留")
    }

    /// 统一复制并 Toast；写回剪贴板时标记自身写回。
    private func copyAndToast(_ text: String, message: String) {
        _ = copyToPasteboardMarked(text)
        showToast(message)
    }

    /// 美化 JSON：仅对象 / 数组视为有效，保持键排序与斜杠可读。
    static func prettyJSON(_ source: String) -> String? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              object is [String: Any] || object is [Any],
              let pretty = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else { return nil }
        return String(data: pretty, encoding: .utf8)
    }

    /// 提取文本中第一条 http(s) 链接。
    static func firstURL(in text: String) -> String? {
        let pattern = #"https?://[^\s<>"'）)\]]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }
}
