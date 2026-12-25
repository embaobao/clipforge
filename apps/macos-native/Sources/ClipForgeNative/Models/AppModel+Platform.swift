import Foundation
import AppKit
import UniformTypeIdentifiers

/// 平台能力编排：本机模型 / OCR 探测、监听暂停、回收站 / 备份 / 导入导出、翻译管线、
/// 审计日志与插件体检；全部经 `RustCoreClient` 单源 C ABI 与原生服务层完成。
extension AppModel {
    // MARK: - 本机能力探测与监听暂停

    /// 当前是否暂停剪贴板监听（`appConfig.listenPaused` 优先，兼容 `cf.listenPaused`）。
    var isListenPaused: Bool {
        appConfig?.listenPaused ?? UserDefaults.standard.bool(forKey: "cf.listenPaused")
    }

    /// 刷新 Ollama / LM Studio / Magpie 在线态（并发探测不重叠）。
    func refreshLocalCapabilities(force: Bool = false) {
        guard force || !isProbingLocalCapabilities else { return }
        isProbingLocalCapabilities = true
        let proxy = appConfig?.proxyUrl
        Task { @MainActor [weak self] in
            let statuses = await LocalGatewayProbe.probeAll(proxyURL: proxy)
            guard let self else { return }
            self.localGatewayStatuses = statuses
            var cache = self.localModelsByEndpoint
            for status in statuses where !status.models.isEmpty {
                cache[status.baseURL] = Array(Set(status.models)).sorted()
            }
            self.localModelsByEndpoint = cache
            if self.localModelName.isEmpty,
               let preferred = statuses.first(where: { $0.id == self.localModelEndpointID && $0.online })
                    ?? statuses.first(where: { $0.online }),
               let first = (cache[preferred.baseURL] ?? preferred.models).first {
                self.localModelEndpointID = preferred.id
                self.localModelName = first
                UserDefaults.standard.set(preferred.id, forKey: GatewayPreferences.localEndpointKey)
                UserDefaults.standard.set(first, forKey: GatewayPreferences.localModelKey)
            }
            self.isProbingLocalCapabilities = false
            self.bump()
        }
    }

    /// 取第一个在线的本地模型网关（必要时实时探测一次）。
    func onlineLocalGateway() async -> LocalGatewayStatus? {
        if let online = localGatewayStatuses.first(where: { $0.online }) { return online }
        let probed = await LocalGatewayProbe.probeAll(proxyURL: appConfig?.proxyUrl)
        localGatewayStatuses = probed
        return probed.first(where: { $0.online })
    }

    /// 设置 / 恢复剪贴板监听，持久化到 `cf.listenPaused` 与 `appConfig.listenPaused`。
    func setListenPaused(_ paused: Bool) {
        UserDefaults.standard.set(paused, forKey: "cf.listenPaused")
        _ = patchAppConfig(["listenPaused": paused])
        onListenPausedChanged?(paused)
        showToast(paused ? "已暂停监听剪贴板" : "已恢复监听剪贴板")
    }

    /// 菜单栏快捷切换监听暂停态。
    func toggleListenPaused() {
        setListenPaused(!isListenPaused)
    }

    /// 列表右键 / 快捷回贴入口：优先交给 PanelManager 走原格式或纯文本回贴，未接线时安全复制。
    func requestPasteClip(_ clip: ClipItem, plainText: Bool = false) {
        if let onPasteClip {
            onPasteClip(clip, plainText)
        } else {
            _ = copyToPasteboardMarked(clip.content)
            showToast(plainText ? "已复制纯文本" : "已复制")
        }
    }

    /// 把 appConfig 的监听开关同步到 UserDefaults 与菜单栏状态。
    func applyConfigSideEffects() {
        let paused = isListenPaused
        UserDefaults.standard.set(paused, forKey: "cf.listenPaused")
        onListenPausedChanged?(paused)
    }

    /// 合并 appConfig 与 UserDefaults 得到监听器当前配置快照。
    func currentWatcherSettings() -> ClipboardWatcherSettings {
        let defaults = UserDefaults.standard
        let names = defaults.string(forKey: "cf.privacy.appBlacklist")?
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? ClipboardPrivacy.defaultExcludedAppNames
        let config = appConfig
        return ClipboardWatcherSettings(
            isPaused: config?.listenPaused ?? defaults.bool(forKey: "cf.listenPaused"),
            captureSensitive: config?.captureSensitiveEnabled
                ?? (defaults.object(forKey: "cf.captureSensitiveEnabled") as? Bool ?? false),
            ignoreConcealed: defaults.object(forKey: "cf.privacy.ignoreConcealed") as? Bool ?? true,
            captureImages: config?.captureImagesEnabled
                ?? (defaults.object(forKey: "cf.capture.images") as? Bool ?? true),
            captureFiles: config?.captureFilesEnabled
                ?? (defaults.object(forKey: "cf.capture.files") as? Bool ?? true),
            captureRichText: config?.captureRichTextEnabled
                ?? (defaults.object(forKey: "cf.capture.richText") as? Bool ?? true),
            maxTextChars: defaults.object(forKey: "cf.capture.maxTextChars") as? Int ?? 100_000,
            excludedBundleIDs: config?.excludedBundleIds ?? ClipboardPrivacy.defaultExcludedBundleIDs,
            excludedAppNames: names
        )
    }

    // MARK: - 系统状态 / 审计日志

    /// 刷新插件体检与最近审计日志摘要（设置页「系统状态与日志摘要」卡片使用）。
    func refreshSystemStatus() {
        let client = RustCoreClient.shared
        pluginDoctor = try? client.pluginsDoctor()
        if let plugins = try? client.pluginsList() { capabilityPlugins = plugins }
        if let recent = try? client.logRecent(limit: 1000) {
            auditEntries = recent.entries
            auditStats = recent.stats
        }
    }

    /// 追加一条脱敏审计日志（后台落盘，不阻塞 UI）。
    func logAudit(
        plugin: String,
        action: String,
        engine: String = "",
        status: String = "ok",
        durationMs: UInt64 = 0,
        cacheHit: Bool = false,
        errorCode: String? = nil,
        detail: String? = nil
    ) {
        let client = RustCoreClient.shared
        DispatchQueue.global(qos: .utility).async {
            _ = try? client.logAppend(
                plugin: plugin, action: action, engine: engine, status: status,
                durationMs: durationMs, cacheHit: cacheHit, errorCode: errorCode, detail: detail
            )
        }
    }

    // MARK: - 启动平台服务

    /// 启动时应用监听开关、探测本机能力并刷新系统状态（单测环境跳过网络探测）。
    func installPlatformServices() {
        applyConfigSideEffects()
        guard !Self.isRunningUnitTests else { return }
        refreshLocalCapabilities()
        refreshSystemStatus()
    }

    // MARK: - OCR / 截图

    /// 对条目图片执行 OCR：默认离线 Vision（后台线程），可选用户配置的 OpenAI 兼容多模态网关；成功时记录审计日志。
    func recognizeImageText(imageFile: String) async -> String? {
        let url = URL(fileURLWithPath: imageFile)
        guard FileManager.default.fileExists(atPath: url.path) else {
            showToast("图片文件不存在")
            return nil
        }
        if ocrMode == .multimodalGateway {
            return await recognizeViaMultimodalGateway(url: url)
        }
        let text = await Task.detached(priority: .userInitiated) {
            AppleCapabilities.recognizeText(imageURL: url)
        }.value
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("未识别到文字")
            return nil
        }
        logAudit(plugin: "ocr", action: "recognize", engine: "vision", detail: "识别 \(text.count) 字")
        return text
    }

    /// 走用户配置的默认兼容多模态网关 OCR：Keychain 取 Key、可走代理；失败给出中文提示不静默降级。
    private func recognizeViaMultimodalGateway(url: URL) async -> String? {
        let gateways = (appConfig?.gateways ?? []).filter {
            GatewayPreferences.isEnabled(GatewayPreferences.configuredRowID($0.id))
                && !$0.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard let gateway = gateways.first(where: { $0.isDefault }) ?? gateways.first else {
            showToast("请先在设置 → 网关与模型 配置支持图片的多模态网关")
            return nil
        }
        let apiKey = keychain.apiKey(for: gateway.id)
        if gateway.requiresKey && (apiKey?.isEmpty ?? true) {
            showToast("多模态网关「\(gateway.name)」缺少 Keychain API Key")
            return nil
        }
        let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
        guard let data, !data.isEmpty else {
            showToast("读取图片失败")
            return nil
        }
        let mime = Self.imageMimeType(for: url.pathExtension)
        do {
            let text = try await MultimodalOCR.recognize(
                imageData: data,
                mimeType: mime,
                gateway: gateway,
                apiKey: apiKey,
                proxyURL: appConfig?.proxyUrl
            )
            logAudit(plugin: "ocr", action: "recognize", engine: "multimodal", detail: "识别 \(text.count) 字")
            return text
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            showToast(message)
            return nil
        }
    }

    /// 按文件扩展名推断 data URL 的 MIME 类型。
    private static func imageMimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        default: return "image/png"
        }
    }

    /// 把 OCR 结果追加到条目正文并切到编辑态，便于用户微调后保存。
    func appendOCRText(_ text: String, to clipID: String) {
        guard let clip = clips.first(where: { $0.id == clipID }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let merged = clip.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? trimmed : clip.content + "\n" + trimmed
        saveClipContent(clipID: clipID, content: merged)
        companionOpen = true
        companionMode = .edit
        showToast("已追加 OCR 文字到正文")
    }

    /// 非阻塞区域截图到剪贴板；完成后自动触发监听捕获，可选一键 Vision OCR。
    func captureScreenRegion(ocr: Bool = false) {
        ScreenCaptureService.shared.captureRegionToClipboard(ocr: ocr) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let text):
                self.clipboardWatcher?.poll()
                if let text, !text.isEmpty {
                    _ = self.copyToPasteboardMarked(text)
                    self.showToast("截图 OCR 已复制到剪贴板")
                } else {
                    self.showToast("已截图并写入剪贴板")
                }
            case .failure(let error):
                if error != .cancelled { self.showToast(error.localizedDescription) }
            }
        }
    }

    // MARK: - 回收站 / 备份 / 导入导出 / 清理

    /// 打开回收站窗口（支持恢复 / 清空）。
    func openTrashWindow() {
        TrashWindowController.shared.show(model: self)
    }

    /// 立即生成每日 SQLite 备份并轮转保留最新 7 份。
    func backupNow() {
        do {
            let result = try RustCoreClient.shared.clipsBackup(keepCount: 7)
            let name = URL(fileURLWithPath: result.path).lastPathComponent
            logAudit(plugin: "clipboard", action: "backup", engine: "sqlite", detail: name)
            showToast("已备份 \(result.kept) 份 · \(name)")
        } catch {
            showToast("备份失败：\(error.localizedDescription)")
        }
    }

    /// 按配置保留上限与回收站天数清理超额 / 过期条目。
    func cleanupClipsNow() {
        let defaults = UserDefaults.standard
        let configMax = appConfig?.maxStoredItems ?? defaults.integer(forKey: "cf.storage.maxItems")
        let configDays = appConfig?.trashRetentionDays ?? defaults.integer(forKey: "cf.storage.trashDays")
        let maxItems = configMax > 0 ? configMax : 5000
        let days = configDays > 0 ? configDays : 30
        do {
            let result = try RustCoreClient.shared.clipsCleanup(maxItems: maxItems, retentionDays: days)
            reloadNativeClips()
            logAudit(plugin: "clipboard", action: "cleanup", engine: "sqlite",
                     detail: "soft=\(result.softDeleted) hard=\(result.hardDeleted)")
            showToast("已清理：移入回收站 \(result.softDeleted) 条，永久删除 \(result.hardDeleted) 条")
        } catch {
            showToast("清理失败：\(error.localizedDescription)")
        }
    }

    /// 弹出保存面板导出全部未删除条目 JSON。
    func exportClipsJSON() {
        let panel = NSSavePanel()
        panel.title = "导出剪贴板 JSON"
        panel.nameFieldStringValue = "clipforge-clips-\(Self.dateStamp()).json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let result = try RustCoreClient.shared.clipsExportJSON(outputPath: url.path)
            logAudit(plugin: "clipboard", action: "export", engine: "json", detail: "count=\(result.count)")
            showToast("已导出 \(result.count) 条到 \(url.lastPathComponent)")
        } catch {
            showToast("导出失败：\(error.localizedDescription)")
        }
    }

    /// 弹出打开面板导入 JSON（按内容哈希去重幂等）。
    func importClipsJSON() {
        let panel = NSOpenPanel()
        panel.title = "导入剪贴板 JSON"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let json = try? String(contentsOf: url, encoding: .utf8) else { return }
        do {
            let result = try RustCoreClient.shared.clipsImportJSON(json: json)
            reloadNativeClips()
            logAudit(plugin: "clipboard", action: "import", engine: "json",
                     detail: "imported=\(result.imported) skipped=\(result.skipped)")
            showToast("已导入 \(result.imported) 条，跳过重复 \(result.skipped) 条")
        } catch {
            showToast("导入失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 翻译管线（Rust 遮罩 / 缓存 + 本机模型）

    /// 走统一翻译管线：prepare 遮罩 / 缓存 → TranslateGateway 四通道降级 → finish 守卫 / 恢复占位符。
    @MainActor
    func translateClip(_ clip: ClipItem, targetLang: String? = nil) async -> String? {
        let outcome = await TranslateGateway.shared.translate(clip.content, targetLang: targetLang)
        switch outcome.status {
        case .cached:
            showToast("翻译缓存命中")
            return outcome.text
        case .ok:
            return outcome.text
        case .skipped:
            showToast("已跳过翻译：\(outcome.error ?? "策略限制")")
            return nil
        case .failed:
            showToast("翻译失败：\(outcome.error ?? "未知错误")")
            return nil
        }
    }

    /// 设置远端代理地址（拒绝回环地址，本地模型始终直连）。
    func setProxyURL(_ raw: String?) {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty, (try? RustCoreClient.shared.isLoopbackURL(trimmed)) == true {
            showToast("代理地址不能是本机回环地址")
            return
        }
        _ = patchAppConfig(["proxyUrl": trimmed])
        showToast(trimmed.isEmpty ? "已关闭远端代理" : "已设置远端代理")
    }

    private static func dateStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
