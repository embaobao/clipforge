import Foundation

/// 单条应用规则：按 bundleID 对指定应用启用「不采集 / 强制纯文本回贴 / 禁用全局热键」。
/// 由 `AppRuleMatcher` 纯函数匹配、`AppRulesStore` 持久化；构造时 bundleID 即归一化（trim + 小写）。
struct AppRule: Identifiable, Codable, Equatable, Sendable {
    var id: String
    /// 应用 bundleID；`*` 结尾表示前缀通配（如 `com.jetbrains.*` 命中 `com.jetbrains.intellij`）。
    var bundleID: String
    /// 展示名；未知应用与 bundleID 相同。
    var appName: String
    /// 命中应用内复制的内容不进入剪贴板历史（与内置密码管理器黑名单取并集）。
    var ignoreCapture: Bool
    /// 向命中应用回贴时剥离富文本，只写纯文本。
    var forcePlainTextPaste: Bool
    /// 命中应用在前台时跳过全局唤起热键（菜单栏手动打开仍可用）。
    var disableHotKey: Bool
    /// 总开关：关闭后该规则不参与匹配。
    var enabled: Bool
    /// 备注（来源 / 用途说明）。
    var note: String
    /// 最近一次写入时间；upsert / 启停时刷新。
    var updatedAt: Date

    init(
        id: String = UUID().uuidString,
        bundleID: String,
        appName: String,
        ignoreCapture: Bool = false,
        forcePlainTextPaste: Bool = false,
        disableHotKey: Bool = false,
        enabled: Bool = true,
        note: String = "",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.bundleID = AppRuleMatcher.normalizeBundleID(bundleID)
        self.appName = appName
        self.ignoreCapture = ignoreCapture
        self.forcePlainTextPaste = forcePlainTextPaste
        self.disableHotKey = disableHotKey
        self.enabled = enabled
        self.note = note
        self.updatedAt = updatedAt
    }
}

/// 规则匹配纯函数：只考虑 `enabled` 规则；大小写不敏感精确匹配优先于 `*` 后缀通配，多个通配命中取最长前缀。
/// 同一 bundleID 只由一条命中规则决定三个开关（存储层按 bundleID 去重，保证规则唯一）。
enum AppRuleMatcher {
    /// 归一化 bundleID / 规则模式：去首尾空白 + 小写。
    static func normalizeBundleID(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 手工输入是否可作为规则模式：至少含一个非 `*` 字符，且 `*` 只允许在结尾出现一次（如 `com.example.*`）。
    static func isValidPattern(_ raw: String) -> Bool {
        let pattern = normalizeBundleID(raw)
        return pattern.contains(where: { $0 != "*" }) && pattern.dropLast().allSatisfy { $0 != "*" }
    }

    /// 返回命中的规则；bundleID 为空或无命中返回 nil。单独的 `*` 前缀为空即匹配全部应用（设置页输入已拦截）。
    static func match(bundleID: String?, in rules: [AppRule]) -> AppRule? {
        guard let bundleID else { return nil }
        let target = normalizeBundleID(bundleID)
        guard !target.isEmpty else { return nil }
        var exact: AppRule?
        var wildcard: (length: Int, rule: AppRule)?
        for rule in rules where rule.enabled {
            let pattern = normalizeBundleID(rule.bundleID)
            if pattern.hasSuffix("*") {
                let prefix = pattern.dropLast()
                if target.hasPrefix(prefix), prefix.count > (wildcard?.length ?? -1) {
                    wildcard = (prefix.count, rule)
                }
            } else if pattern == target, exact == nil {
                exact = rule
            }
        }
        return exact ?? wildcard?.rule
    }

    /// 命中应用内复制的内容是否不采集。
    static func shouldIgnoreCapture(bundleID: String?, rules: [AppRule]) -> Bool {
        match(bundleID: bundleID, in: rules)?.ignoreCapture ?? false
    }

    /// 向命中应用回贴是否强制纯文本。
    static func shouldForcePlainTextPaste(bundleID: String?, rules: [AppRule]) -> Bool {
        match(bundleID: bundleID, in: rules)?.forcePlainTextPaste ?? false
    }

    /// 命中应用在前台时是否跳过全局热键。
    static func shouldDisableHotKey(bundleID: String?, rules: [AppRule]) -> Bool {
        match(bundleID: bundleID, in: rules)?.disableHotKey ?? false
    }
}

/// 应用规则持久化：`UserDefaults` 中的 JSON 数组（key 默认 `cf.appRules`），注入独立 suite 即可单测。
/// 增删启停为静态纯函数（返回新数组，调用方再交回 `save`），`shared` 供设置页与运行时读取共用。
struct AppRulesStore {
    static let shared = AppRulesStore()
    static let defaultsKey = "cf.appRules"

    let defaults: UserDefaults
    let key: String

    init(defaults: UserDefaults = .standard, key: String = AppRulesStore.defaultsKey) {
        self.defaults = defaults
        self.key = key
    }

    /// 读取全部规则；无数据或解码失败返回空数组。
    func load() -> [AppRule] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([AppRule].self, from: data)) ?? []
    }

    /// 整体覆盖写入。
    func save(_ rules: [AppRule]) {
        if let data = try? JSONEncoder().encode(rules) { defaults.set(data, forKey: key) }
    }

    /// 新增规则，或按归一化 bundleID 原位替换（同一应用只保留一条），并刷新 `updatedAt`。
    static func upsert(_ rule: AppRule, into rules: [AppRule]) -> [AppRule] {
        var next = rule
        next.updatedAt = Date()
        let target = AppRuleMatcher.normalizeBundleID(rule.bundleID)
        guard let index = rules.firstIndex(where: { AppRuleMatcher.normalizeBundleID($0.bundleID) == target }) else {
            return rules + [next]
        }
        var updated = rules
        updated[index] = next
        return updated
    }

    /// 删除指定 id 的规则；id 不存在时原样返回。
    static func remove(id: String, from rules: [AppRule]) -> [AppRule] {
        rules.filter { $0.id != id }
    }

    /// 翻转指定 id 规则的总开关并刷新 `updatedAt`；id 不存在时原样返回。
    static func toggleEnabled(id: String, in rules: [AppRule]) -> [AppRule] {
        rules.map { rule in
            guard rule.id == id else { return rule }
            var next = rule
            next.enabled.toggle()
            next.updatedAt = Date()
            return next
        }
    }

    /// 推荐预设：仅供设置页一键添加，默认不写入、不替用户启用任何拦截。
    static let suggestedPresets: [AppRule] = [
        AppRule(id: "preset-terminal", bundleID: "com.apple.Terminal", appName: "Terminal", forcePlainTextPaste: true, note: "推荐预设"),
        AppRule(id: "preset-iterm2", bundleID: "com.googlecode.iterm2", appName: "iTerm2", forcePlainTextPaste: true, note: "推荐预设"),
        AppRule(id: "preset-1password", bundleID: "com.1password.1password", appName: "1Password", ignoreCapture: true, note: "推荐预设"),
        AppRule(id: "preset-jetbrains", bundleID: "com.jetbrains.*", appName: "JetBrains 系列", forcePlainTextPaste: true, note: "推荐预设"),
        AppRule(id: "preset-rdc", bundleID: "com.microsoft.rdc.macos", appName: "Microsoft Remote Desktop", disableHotKey: true, note: "推荐预设")
    ]

    /// 从 `.app` 路径提取规则（`NSOpenPanel` 选择用）：读取 Info.plist 的 bundle id 与显示名；非应用包返回 nil。
    static func ruleFromAppURL(_ url: URL) -> AppRule? {
        guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else { return nil }
        let displayName = (bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
            ?? (bundle.infoDictionary?["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return AppRule(bundleID: bundleID, appName: displayName)
    }
}
