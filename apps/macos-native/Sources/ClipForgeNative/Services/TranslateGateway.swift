import Foundation

/// 原生翻译网关：Rust 单源安全管线（prepare 缓存 → 逐档降级 → finish 守卫写缓存）+
/// 本机小模型 / 已配置兼容网关 / Edge+Google GTX 在线联合 / Translation 框架检测。
actor TranslateGateway {
    static let shared = TranslateGateway()
    static let defaultModelKey = "local"
    static let edgeEndpoint = "https://edge.microsoft.com/translate/translatetext"
    static let googleEndpoint = "https://translate.googleapis.com/translate_a/single"
    /// 非末位在线通道的短超时（秒），用于快速切换下一通道。
    static let shortTimeout: TimeInterval = 4.5
    /// 在线成功通道粘性时长（秒）。
    static let stickyTTL: TimeInterval = 600

    /// 免登录在线联合通道的单个提供方。
    enum FreeProvider: String {
        case edge
        case google
    }

    /// 单个通道执行结果（成功译文或短失败原因）。
    enum ChannelAttempt {
        case success(text: String, channel: String)
        case failure(String)
    }

    private enum PreparedStage {
        case early(TranslateOutcome)
        case ready(TranslatePrepareResult)
    }

    private enum FinishStage {
        case success(TranslateOutcome)
        case failure(String)
    }

    /// 一次翻译执行上下文（与 `app-config.json` / UserDefaults 同步）。
    struct Runtime: Sendable {
        var targetLang: String
        var translateCodeComments: Bool
        var cacheTtlDays: Int
        var proxyURL: String?
        var channels: [TranslateChannelConfig]
        var gateways: [GatewayConfigModel]
        var primaryGatewayId: String
        var fallbackGatewayId: String
    }

    var stickyProvider: FreeProvider?
    var stickyAt: Date?

    // MARK: - 对外入口

    /// 单条翻译：prepare 查询缓存 → `single_flight` 调度 → 按启用顺序逐档降级 → finish 守卫写缓存。
    func translate(_ text: String, targetLang: String? = nil) async -> TranslateOutcome {
        let runtime = loadRuntime()
        let lang = resolveLang(targetLang, runtime)
        let started = Date()
        switch prepare(text: text, lang: lang, runtime: runtime, started: started) {
        case .early(let outcome):
            return outcome
        case .ready(let prepared):
            let key = prepared.cacheKey ?? TranslateScheduler.cacheKey(
                model: Self.defaultModelKey, targetLang: lang,
                translateCode: runtime.translateCodeComments, text: text
            )
            return await TranslateScheduler.shared.run(key: key) { [self] in
                await self.execute(
                    text: text, lang: lang, runtime: runtime, prepared: prepared, started: started
                )
            }
        }
    }

    /// 不经过调度器的直通执行（供 `TranslateScheduler.translateBatch` 默认执行器使用，避免嵌套调度）。
    func translateDirect(_ text: String, targetLang: String? = nil) async -> TranslateOutcome {
        let runtime = loadRuntime()
        let lang = resolveLang(targetLang, runtime)
        let started = Date()
        switch prepare(text: text, lang: lang, runtime: runtime, started: started) {
        case .early(let outcome):
            return outcome
        case .ready(let prepared):
            return await execute(text: text, lang: lang, runtime: runtime, prepared: prepared, started: started)
        }
    }

    /// 保序批量翻译：逐条复用单飞调度与并发上限。
    func translateBatch(_ texts: [String], targetLang: String) async -> [TranslateOutcome] {
        guard !texts.isEmpty else { return [] }
        let runtime = loadRuntime()
        let lang = resolveLang(targetLang, runtime)
        var results = [TranslateOutcome?](repeating: nil, count: texts.count)
        await withTaskGroup(of: (Int, TranslateOutcome).self) { group in
            for (index, text) in texts.enumerated() {
                group.addTask { [self] in (index, await self.translate(text, targetLang: lang)) }
            }
            for await (index, outcome) in group { results[index] = outcome }
        }
        return results.map { $0 ?? .failed("批量翻译未返回结果") }
    }

    /// 描述四类通道当前可用事实（供设置页状态灯与 planFact 展示）。
    func probeChannels() async -> [TranslateChannelKind: String] {
        let runtime = loadRuntime()
        var facts: [TranslateChannelKind: String] = [:]
        let local = await LocalGatewayProbe.probeAll(proxyURL: nil).first(where: { $0.online })
        facts[.localLLM] = local.map { "\($0.label) · \($0.latencyMs ?? 0)ms" } ?? "无在线本机网关"
        let configured = runtime.gateways.filter {
            GatewayPreferences.isEnabled(GatewayPreferences.configuredRowID($0.id))
        }
        if configured.isEmpty {
            facts[.configuredGateway] = "未配置网关"
        } else if let primary = configured.first(where: { $0.isDefault }) ?? configured.first {
            let hasKey = KeychainStore().hasAPIKey(for: primary.id)
            facts[.configuredGateway] = primary.requiresKey && !hasKey
                ? "\(primary.name) · 缺 Key" : "\(primary.name) · Keychain"
        }
        facts[.freeOnline] = "Edge + Google GTX"
        facts[.systemTranslation] = AppleCapabilities.translationFrameworkLabel
        return facts
    }

    /// 清理过期翻译缓存（系统 sqlite3 CLI），返回删除条数；库文件不存在时返回 0。
    nonisolated static func pruneExpiredCache(
        ttlDays: UInt64 = 30,
        dbPath: String = RustCoreClient.defaultTranslateCachePath
    ) -> Int {
        guard FileManager.default.fileExists(atPath: dbPath) else { return 0 }
        let cutoffMs = Int64(Date().timeIntervalSince1970 * 1000) - Int64(ttlDays) * 86_400_000
        let sql = "DELETE FROM translate_cache WHERE created_at <= \(cutoffMs); SELECT changes();"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [dbPath, sql]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return 0 }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Int(text) ?? 0
        } catch {
            return 0
        }
    }

    // MARK: - Rust 管线准备 / 收尾

    private func prepare(
        text: String, lang: String, runtime: Runtime, started: Date
    ) -> PreparedStage {
        do {
            let prepared = try RustCoreClient.shared.translatePrepare(
                text: text, targetLang: lang, model: Self.defaultModelKey,
                translateCodeComments: runtime.translateCodeComments,
                cacheTtlDays: runtime.cacheTtlDays,
                cacheDbPath: RustCoreClient.defaultTranslateCachePath,
                useCache: true
            )
            if prepared.skip {
                audit(lang: lang, channel: "pipeline", status: "skipped", started: started,
                      detail: "skip=\(prepared.skipReason ?? "unknown")")
                return .early(.skipped(Self.skipReasonLabel(prepared.skipReason)))
            }
            if prepared.cacheHit == true, let cached = prepared.cachedResult {
                audit(lang: lang, channel: "cache", status: "ok", started: started,
                      cacheHit: true, detail: "chars=\(cached.count)")
                return .early(.cached(cached))
            }
            return .ready(prepared)
        } catch {
            audit(lang: lang, channel: "pipeline", status: "error", started: started,
                  errorCode: "prepare_failed", detail: "chars=\(text.count)")
            return .early(.failed("翻译准备失败：\(error.localizedDescription)"))
        }
    }

    private func execute(
        text: String, lang: String, runtime: Runtime,
        prepared: TranslatePrepareResult, started: Date
    ) async -> TranslateOutcome {
        let masked = prepared.masked ?? text
        let wrapped = prepared.wrapped ?? text
        let placeholders = prepared.placeholders ?? []
        var errors: [String] = []
        for config in runtime.channels where config.enabled {
            let attempt: ChannelAttempt
            switch config.kind {
            case .localLLM:
                attempt = await attemptLocalLLM(prompt: wrapped, targetLang: lang)
            case .configuredGateway:
                attempt = await attemptConfiguredGateway(prompt: wrapped, targetLang: lang, runtime: runtime)
            case .freeOnline:
                attempt = await attemptFreeOnline(masked: masked, targetLang: lang, runtime: runtime)
            case .systemTranslation:
                attempt = attemptSystemTranslation()
            }
            switch attempt {
            case .failure(let reason):
                errors.append("\(config.kind.title)：\(reason)")
            case .success(let raw, let channel):
                switch finish(text: text, raw: raw, placeholders: placeholders, lang: lang,
                              prepared: prepared, channel: channel, started: started) {
                case .success(let outcome):
                    return outcome
                case .failure(let reason):
                    errors.append("\(channel)：\(reason)")
                }
            }
        }
        let message = errors.isEmpty ? "没有启用的翻译通道" : errors.joined(separator: "；")
        audit(lang: lang, channel: "none", status: "error", started: started,
              errorCode: "all_failed", detail: "chars=\(text.count)")
        return .failed(message)
    }

    private func finish(
        text: String, raw: String, placeholders: [String], lang: String,
        prepared: TranslatePrepareResult, channel: String, started: Date
    ) -> FinishStage {
        do {
            let finished = try RustCoreClient.shared.translateFinish(
                translated: raw, original: text, placeholders: placeholders,
                model: prepared.model, targetLang: lang, cacheKey: prepared.cacheKey,
                cacheDbPath: RustCoreClient.defaultTranslateCachePath, writeCache: true
            )
            if finished.valid {
                audit(lang: lang, channel: channel, status: "ok", started: started,
                      detail: "chars=\(finished.text.count)")
                return .success(.ok(finished.text, channel: channel))
            }
            let missing = finished.missingPlaceholders.joined(separator: ",")
            let reason = finished.refusal
                ? "模型拒答"
                : (missing.isEmpty ? "译文守卫未通过" : "丢失占位符 \(missing)")
            return .failure(reason)
        } catch {
            return .failure("译文收尾失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 配置 / 审计 / 小工具

    private func loadRuntime() -> Runtime {
        let cfg = (try? RustCoreClient.shared.loadAppConfig().config)
        let translate = cfg?.translate ?? TranslateConfigModel()
        let target = translate.targetLang.trimmingCharacters(in: .whitespacesAndNewlines)
        let proxy = cfg?.proxyUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Runtime(
            targetLang: target.isEmpty ? "zh-CN" : target,
            translateCodeComments: translate.translateCodeComments,
            cacheTtlDays: Int(translate.cacheTtlDays) > 0 ? Int(translate.cacheTtlDays) : 30,
            proxyURL: (proxy?.isEmpty ?? true) ? nil : proxy,
            channels: TranslateChannelStore.load(),
            gateways: cfg?.gateways ?? [],
            primaryGatewayId: translate.primaryGatewayId.trimmingCharacters(in: .whitespacesAndNewlines),
            fallbackGatewayId: translate.fallbackGatewayId.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func resolveLang(_ targetLang: String?, _ runtime: Runtime) -> String {
        let trimmed = targetLang?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? runtime.targetLang : trimmed
    }

    /// 写审计元数据：只记录插件 / 通道 / 耗时 / 字符数，绝不记录原文或密钥。
    private func audit(
        lang: String, channel: String, status: String, started: Date,
        cacheHit: Bool = false, errorCode: String? = nil, detail: String
    ) {
        let ms = UInt64(max(0, Date().timeIntervalSince(started) * 1000))
        _ = try? RustCoreClient.shared.logAppend(
            plugin: "translate", action: "translate", engine: channel, status: status,
            durationMs: ms, cacheHit: cacheHit, errorCode: errorCode,
            detail: "\(lang) \(detail)"
        )
    }

    private static func skipReasonLabel(_ reason: String?) -> String {
        switch reason {
        case "short": return "文本过短"
        case "already_target": return "已是目标语言"
        case "no_words": return "没有足够可翻译词"
        case "too_long": return "超过单段长度上限"
        default: return reason ?? "策略跳过"
        }
    }
}
