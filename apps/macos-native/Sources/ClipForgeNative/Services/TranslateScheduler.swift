import Foundation

/// 单次翻译结果：状态、译文、命中通道与脱敏错误（绝不携带原文或密钥）。
struct TranslateOutcome: Equatable, Sendable {
    /// 结果状态：成功 / 缓存命中 / 策略跳过 / 失败。
    enum Status: String, Sendable {
        case ok
        case cached
        case skipped
        case failed
    }

    var status: Status
    var text: String
    var channel: String?
    var error: String?

    /// 是否可直接展示译文。
    var isSuccess: Bool { status == .ok || status == .cached }

    /// 构造成功结果。
    static func ok(_ text: String, channel: String) -> TranslateOutcome {
        TranslateOutcome(status: .ok, text: text, channel: channel, error: nil)
    }

    /// 构造缓存命中结果。
    static func cached(_ text: String) -> TranslateOutcome {
        TranslateOutcome(status: .cached, text: text, channel: "cache", error: nil)
    }

    /// 构造策略跳过结果。
    static func skipped(_ reason: String) -> TranslateOutcome {
        TranslateOutcome(status: .skipped, text: "", channel: nil, error: reason)
    }

    /// 构造失败结果。
    static func failed(_ error: String) -> TranslateOutcome {
        TranslateOutcome(status: .failed, text: "", channel: nil, error: error)
    }
}

/// 调度器执行单条翻译的闭包（默认走 `TranslateGateway.shared`，测试可注入替身）。
typealias TranslateRunner = @Sendable (_ text: String, _ targetLang: String) async -> TranslateOutcome

/// 高并发 + `single_flight` 去重调度器：
/// 1) 有界并发（默认 6，范围 1...16，持久化到 `cf.translate.maxConcurrency`）；
/// 2) 同 `cache_key` 在途请求合并为一个共享 Task，避免重复击穿上游；
/// 3) `translateBatch` 保序批量翻译，内部复用去重与并发上限。
actor TranslateScheduler {
    /// 默认并发上限。
    static let defaultMaxConcurrency = 6
    /// 并发上限持久化键。
    static let concurrencyKey = "cf.translate.maxConcurrency"

    /// 全局共享调度器：默认执行器直连 `TranslateGateway` 统一安全管线。
    static let shared = TranslateScheduler(
        maxConcurrency: configuredMaxConcurrency(),
        runner: { text, lang in await TranslateGateway.shared.translateDirect(text, targetLang: lang) }
    )

    private let defaultRunner: TranslateRunner
    private var limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var inFlight: [String: Task<TranslateOutcome, Never>] = [:]

    /// 创建调度器；`maxConcurrency` 会钳制在 1...16。
    init(maxConcurrency: Int = TranslateScheduler.defaultMaxConcurrency, runner: @escaping TranslateRunner) {
        self.limit = Self.clamp(maxConcurrency)
        self.defaultRunner = runner
    }

    /// 读取并钳制持久化并发上限。
    static func configuredMaxConcurrency(from defaults: UserDefaults = .standard) -> Int {
        let raw = defaults.object(forKey: concurrencyKey) as? Int ?? defaultMaxConcurrency
        return clamp(raw)
    }

    /// 把并发上限钳制到 1...16。
    static func clamp(_ value: Int) -> Int {
        min(max(value, 1), 16)
    }

    /// 运行时调整并发上限（设置页 stepper 调用），并唤醒等待中的任务。
    func updateMaxConcurrency(_ value: Int) {
        limit = Self.clamp(value)
        while active < limit, !waiters.isEmpty {
            active += 1
            let next = waiters.removeFirst()
            next.resume()
        }
    }

    /// 同键在途合并：已有任务直接复用，新任务受并发上限约束。
    func run(key: String, operation: @escaping @Sendable () async -> TranslateOutcome) async -> TranslateOutcome {
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task<TranslateOutcome, Never> { [weak self] in
            guard let self else { return .failed("翻译调度器已释放") }
            await self.acquire()
            let outcome = await operation()
            await self.release()
            await self.settle(key: key)
            return outcome
        }
        inFlight[key] = task
        return await task.value
    }

    /// 保序批量翻译：按原文去重键合并同键请求，结果顺序与入参完全一致。
    func translateBatch(_ texts: [String], targetLang: String) async -> [TranslateOutcome] {
        await translateBatch(texts, targetLang: targetLang, runner: defaultRunner)
    }

    /// 可注入执行器的保序批量翻译（测试专用重载）。
    func translateBatch(
        _ texts: [String],
        targetLang: String,
        runner: @escaping TranslateRunner
    ) async -> [TranslateOutcome] {
        guard !texts.isEmpty else { return [] }
        let keys = texts.map {
            Self.cacheKey(model: "local", targetLang: targetLang, translateCode: false, text: $0)
        }
        var results = [TranslateOutcome?](repeating: nil, count: texts.count)
        await withTaskGroup(of: (Int, TranslateOutcome).self) { group in
            for (index, text) in texts.enumerated() {
                let key = keys[index]
                group.addTask { [self] in
                    let outcome = await self.run(key: key) { await runner(text, targetLang) }
                    return (index, outcome)
                }
            }
            for await (index, outcome) in group {
                results[index] = outcome
            }
        }
        return results.map { $0 ?? .failed("批量翻译未返回结果") }
    }

    // MARK: - 并发闸门与在途表

    private func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    private func release() {
        active -= 1
        while active < limit, !waiters.isEmpty {
            active += 1
            let next = waiters.removeFirst()
            next.resume()
        }
    }

    private func settle(key: String) {
        inFlight[key] = nil
    }

    /// 与 Rust `translate_cache_key` 同构的确定性缓存键（v1 + 双 FNV-1a 64 位）。
    static func cacheKey(model: String, targetLang: String, translateCode: Bool, text: String) -> String {
        let mode = translateCode ? "c" : "b"
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = "v1\u{0}\(model)\u{0}\(targetLang)\u{0}\(mode)\u{0}\(trimmed)"
        let bytes = Array(payload.utf8)
        let first = fnv1a(bytes, seed: 0xcbf29ce484222325)
        let second = fnv1a(
            bytes,
            seed: 0x84222325cbf29ce4 ^ (UInt64(bytes.count) &* 0x9e3779b97f4a7c15)
        )
        return "v1-\(hex(first))\(hex(second))"
    }

    private static func fnv1a(_ bytes: [UInt8], seed: UInt64) -> UInt64 {
        var hash = seed
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }

    private static func hex(_ value: UInt64) -> String {
        let raw = String(value, radix: 16)
        return String(repeating: "0", count: max(0, 16 - raw.count)) + raw
    }
}
