import Foundation

/// 顶部智能条可执行动作：涵盖脱敏、打标 / 分组、本地变换与 AI 流式生成。
enum SmartActionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case redactCopy
    case tagSensitive
    case group
    case delete
    case diagnose
    case compressKeyLines
    case tag
    case explainCode
    case compact
    case formatJSON
    case translateExplain
    case openLink
    case stripTracking
    case ocr
    case copyFilePaths
    case revealInFinder
    case translate
    case polish
    case summarize
    case extractTodos

    var id: String { rawValue }

    /// 在不同内容类别下显示的中文按钮名（如提示词用「润色改写」，文本用「润色」）。
    func title(for kind: SmartContentKind) -> String {
        switch self {
        case .redactCopy: return "脱敏复制"
        case .tagSensitive: return "打标 #敏感"
        case .group: return kind == .secretToken ? "移入分组" : "分组"
        case .delete: return "删除"
        case .diagnose: return kind == .errorLog ? "诊断报错" : "诊断"
        case .compressKeyLines: return "压缩关键行"
        case .tag: return "打标"
        case .explainCode: return "解释代码"
        case .compact: return "压缩单行"
        case .formatJSON: return "格式化 JSON"
        case .translateExplain: return "翻译字段/解释"
        case .openLink: return "打开链接"
        case .stripTracking: return "去跟踪参数"
        case .ocr: return "OCR 识别"
        case .copyFilePaths: return "复制文件路径"
        case .revealInFinder: return "在 Finder 显示"
        case .translate: return "翻译"
        case .polish: return kind == .prompt ? "润色改写" : "润色"
        case .summarize: return "精简总结"
        case .extractTodos: return "提炼待办"
        }
    }

    /// 智能条胶囊使用的 SF Symbol 名称。
    var icon: String {
        switch self {
        case .redactCopy: return "eye.slash"
        case .tagSensitive: return "tag.fill"
        case .group: return "folder"
        case .delete: return "trash"
        case .diagnose: return "stethoscope"
        case .compressKeyLines: return "arrow.down.right.and.arrow.up.left"
        case .tag: return "tag"
        case .explainCode: return "chevron.left.forwardslash.chevron.right"
        case .compact: return "text.alignleft"
        case .formatJSON: return "curlybraces"
        case .translateExplain: return "character.book.closed"
        case .openLink: return "arrow.up.right.square"
        case .stripTracking: return "link.badge.plus"
        case .ocr: return "text.viewfinder"
        case .copyFilePaths: return "doc.on.doc"
        case .revealInFinder: return "folder"
        case .translate: return "character.bubble"
        case .polish: return "wand.and.stars"
        case .summarize: return "list.bullet.rectangle"
        case .extractTodos: return "checklist"
        }
    }
}

/// 智能快捷按钮配置：`cf.smartActions.config` 持久化，可启停顶部智能条并按类别勾选最多 4 个动作。
struct SmartActionsConfig: Codable, Equatable, Sendable {
    /// 顶部智能条总开关。
    var isEnabled: Bool = true
    /// 各类别已启用动作（rawValue 为 key；缺失时回退默认值）。
    var actionsByKind: [String: [SmartActionKind]] = [:]

    static let defaultsKey = "cf.smartActions.config"
    static let maxButtonsPerKind = 4

    /// 每类别的默认高频动作组（最多 4 个）。
    static let defaultActions: [SmartContentKind: [SmartActionKind]] = [
        .secretToken: [.redactCopy, .tagSensitive, .group, .delete],
        .errorLog: [.diagnose, .compressKeyLines, .tag, .group],
        .code: [.explainCode, .compact, .tag, .group],
        .json: [.formatJSON, .compact, .translateExplain, .tag],
        .link: [.openLink, .stripTracking, .tag, .group],
        .image: [.ocr, .translate, .tag, .group],
        .file: [.copyFilePaths, .revealInFinder, .tag, .delete],
        .prompt: [.polish, .summarize, .translate, .extractTodos],
        .text: [.polish, .translate, .extractTodos, .tag]
    ]

    /// 默认配置：总开关开启 + 各类别默认动作。
    static func defaults() -> SmartActionsConfig {
        SmartActionsConfig(isEnabled: true, actionsByKind: normalized(defaultActions))
    }

    /// 读取 `cf.smartActions.config`；缺失或损坏时回退默认值。
    static func load(from defaults: UserDefaults = .standard) -> SmartActionsConfig {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(SmartActionsConfig.self, from: data) else {
            return .defaults()
        }
        return SmartActionsConfig(isEnabled: decoded.isEnabled, actionsByKind: normalized(decoded.resolvedMap))
    }

    /// 持久化到 `cf.smartActions.config`。
    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    /// 某类别当前启用的动作（缺失回退默认，最多 4 个并按默认顺序排列）。
    func enabledActions(for kind: SmartContentKind) -> [SmartActionKind] {
        let allowed = Self.defaultActions[kind] ?? []
        let raw = actionsByKind[kind.rawValue] ?? allowed
        let set = Set(raw)
        return Array(allowed.filter { set.contains($0) }.prefix(Self.maxButtonsPerKind))
    }

    /// 某类别可勾选的全部候选动作。
    static func allActions(for kind: SmartContentKind) -> [SmartActionKind] {
        defaultActions[kind] ?? []
    }

    /// 切换某类别动作勾选；超过 4 个上限时拒绝并返回 false。
    mutating func toggleAction(_ action: SmartActionKind, for kind: SmartContentKind) -> Bool {
        let allowed = Self.defaultActions[kind] ?? []
        guard allowed.contains(action) else { return false }
        var current = enabledActions(for: kind)
        if let index = current.firstIndex(of: action) {
            current.remove(at: index)
        } else {
            guard current.count < Self.maxButtonsPerKind else { return false }
            current.append(action)
        }
        actionsByKind[kind.rawValue] = current
        actionsByKind = Self.normalized(resolvedMap)
        return true
    }

    /// 恢复默认动作配置。
    mutating func resetActions() {
        actionsByKind = Self.normalized(Self.defaultActions)
    }

    // MARK: - 内部工具

    private var resolvedMap: [SmartContentKind: [SmartActionKind]] {
        var map: [SmartContentKind: [SmartActionKind]] = [:]
        for kind in SmartContentKind.allCases {
            if let list = actionsByKind[kind.rawValue] { map[kind] = list }
        }
        return map
    }

    private static func normalized(_ map: [SmartContentKind: [SmartActionKind]]) -> [String: [SmartActionKind]] {
        var result: [String: [SmartActionKind]] = [:]
        for kind in SmartContentKind.allCases {
            let allowed = defaultActions[kind] ?? []
            let chosen = Set(map[kind] ?? allowed)
            result[kind.rawValue] = Array(allowed.filter { chosen.contains($0) }.prefix(maxButtonsPerKind))
        }
        return result
    }
}
