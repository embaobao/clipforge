import Foundation
import CoreGraphics
import SwiftUI

// MARK: - 场景 / 枚举

enum CompanionMode: String, CaseIterable, Identifiable, Sendable {
    case preview
    case edit
    case dispatch

    var id: String { rawValue }

    /// 三态平滑形变宽度：392 / 512 / 416
    var width: CGFloat {
        switch self {
        case .preview: return 392
        case .edit: return 512
        case .dispatch: return 416
        }
    }

    /// 顶栏眉题（保持短小克制）
    var eyebrow: String {
        switch self {
        case .preview: return "PREVIEW"
        case .edit: return "EDIT"
        case .dispatch: return "OPTIMIZE"
        }
    }

    var title: String {
        switch self {
        case .preview: return "预览"
        case .edit: return "编辑"
        case .dispatch: return "优化"
        }
    }
}

enum AppScene: String, CaseIterable, Sendable {
    case quick
    case notes
    case prefs
}

/// 设置中心分组：4 组，侧栏按组展示小灰标分组头。
enum PrefsGroup: String, CaseIterable, Identifiable, Sendable {
    case clipboard
    case security
    case data
    case extensions

    var id: String { rawValue }

    /// 侧栏分组小标题。
    var title: String {
        switch self {
        case .clipboard: return "剪贴板"
        case .security: return "权限与安全"
        case .data: return "数据与外观"
        case .extensions: return "扩展与 AI"
        }
    }

    /// 该分组下的设置页（顺序与 `PrefsTab.allCases` 一致）。
    var tabs: [PrefsTab] {
        PrefsTab.allCases.filter { $0.group == self }
    }
}

/// 设置中心页签：4 组 9 项，含彩色 Squircle SF Symbol 图标、分组与兼容旧引用。
enum PrefsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case capture
    case groups
    case permissions
    case privacy
    case storage
    case appearance
    case gateway
    case agents

    var id: String { rawValue }

    /// 兼容旧 `sync` 引用：提醒事项 + 备忘录已统一归入「权限中心」。
    static var sync: PrefsTab { .permissions }
    /// 兼容旧 `reminders` 引用。
    static var reminders: PrefsTab { .permissions }
    /// 兼容旧 `notes` 引用。
    static var notes: PrefsTab { .permissions }
    /// 兼容旧 `accessibility` 引用。
    static var accessibility: PrefsTab { .permissions }
    /// 兼容旧 `autostart` 引用。
    static var autostart: PrefsTab { .permissions }

    /// 兼容旧 rawValue 迁移：未知值回退 nil，旧权限相关值映射到「权限中心」。
    init?(rawValue: String) {
        switch rawValue {
        case "sync", "reminders", "notes", "accessibility", "autostart":
            self = .permissions
        default:
            guard let match = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
            self = match
        }
    }

    /// 侧栏与窗口头栏展示标题。
    var title: String {
        switch self {
        case .general: return "通用与热键"
        case .capture: return "采集与格式"
        case .groups: return "分组与规则"
        case .permissions: return "权限中心"
        case .privacy: return "隐私与黑名单"
        case .storage: return "存储与备份"
        case .appearance: return "外观与材质"
        case .gateway: return "网关与模型"
        case .agents: return "Agent 与 MCP"
        }
    }

    /// 所属设置分组。
    var group: PrefsGroup {
        switch self {
        case .general, .capture, .groups: return .clipboard
        case .permissions, .privacy: return .security
        case .storage, .appearance: return .data
        case .gateway, .agents: return .extensions
        }
    }

    /// 彩色 Squircle 徽章内使用的 SF Symbol 名称。
    var icon: String {
        switch self {
        case .general: return "keyboard"
        case .capture: return "doc.on.clipboard"
        case .groups: return "folder"
        case .permissions: return "lock.shield"
        case .privacy: return "eye.slash"
        case .storage: return "externaldrive"
        case .appearance: return "paintbrush"
        case .gateway: return "bolt.horizontal"
        case .agents: return "slider.horizontal.3"
        }
    }

    /// 图标别名（与 `icon` 等价，便于按 symbol 语义读取）。
    var symbol: String { icon }

    /// 徽章底色十六进制（不含 #）。
    var tintHex: String {
        switch self {
        case .general: return "64748B"
        case .capture: return "0071E3"
        case .groups: return "5856D6"
        case .permissions: return "16A34A"
        case .privacy: return "D97706"
        case .storage: return "0D9488"
        case .appearance: return "E11D48"
        case .gateway: return "7C3AED"
        case .agents: return "334155"
        }
    }

    /// 徽章底色（由 `tintHex` 转换）。
    var tint: Color {
        let hex = UInt32(tintHex, radix: 16) ?? 0
        return Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

enum NoteFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case todo
    case prompt

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部随记"
        case .todo: return "待办 Todo"
        case .prompt: return "常用提示词"
        }
    }
}

enum ThemeMode: String, Sendable {
    case light
    case dark
}

enum NoteCategory: String, Sendable {
    case todo
    case prompt
}

// MARK: - 剪贴板模型

struct ClipField: Equatable, Identifiable, Sendable {
    let k: String
    let v: String
    var id: String { "\(k)=\(v)" }
}

struct SenseHint: Equatable, Sendable {
    let text: String
    let cta: String
    let mode: CompanionMode
    let warn: Bool
}

struct ClipItem: Identifiable, Equatable, Sendable {
    var id: String
    var kind: String
    var groupID: String?
    var app: String
    var time: String
    var isFavorite: Bool
    var title: String
    var content: String
    var sense: SenseHint?
    var fields: [ClipField]
    var diffAfter: String
    /// 自定义标签（Rust 剪贴板库 / 拖放打标写入）。
    var tags: [String] = []
    /// 是否命中敏感信息预检（预览页据此提示先脱敏）。
    var isSensitive: Bool = false
    /// 链接类型条目的 URL。
    var url: String? = nil
    /// 全局搜索时是否命中当前分组 / 收藏优先级（Rust 排序结果标记）。
    var isInPriorityGroup: Bool = false
    /// 媒体与富文本附件（图片本地路径或单张图片文件 / 文件引用 / HTML / RTF），原格式回贴、缩略图与 OCR 使用。
    var imageFile: String? = nil
    var filePaths: [String] = []
    var html: String? = nil
    var rtf: String? = nil

    /// 列表类型微章：统一收敛为 TEXT / CODE / LINK / FILE / IMG / JSON / MD。
    var kindBadge: String {
        let upper = kind.uppercased()
        switch upper {
        case "CODE", "JSON", "LINK", "FILE", "MD": return upper
        case "IMAGE", "IMG": return "IMG"
        case "MARKDOWN": return "MD"
        default: return "TEXT"
        }
    }
}

struct ClipGroup: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var rule: String
}

// MARK: - 随记 / Todo 模型

struct TodoItem: Identifiable, Equatable, Sendable {
    let id: UUID
    var text: String
    var done: Bool
    var synced: Bool

    init(id: UUID = UUID(), text: String, done: Bool = false, synced: Bool = false) {
        self.id = id
        self.text = text
        self.done = done
        self.synced = synced
    }
}

struct NoteItem: Identifiable, Equatable, Sendable {
    var id: String
    var category: NoteCategory
    var title: String
    var updated: String
    var syncedNotes: Bool
    var preview: String
    var body: String
    var todos: [TodoItem]
}

// MARK: - 网关 / 派发模型

struct GatewayItem: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var model: String
    var url: String
    var isDefault: Bool
    var requiresKey: Bool
    var latency: String
}

struct DispatchResult: Equatable, Sendable {
    var head: String
    var body: String
    /// 外部 Agent 不可用或失败时提供的脱敏回退载荷；有值时结果卡展示「复制载荷回退」。
    var fallbackPayload: String?

    init(head: String, body: String, fallbackPayload: String? = nil) {
        self.head = head
        self.body = body
        self.fallbackPayload = fallbackPayload
    }
}

struct DispatchOutcome: Equatable, Sendable {
    var success: Bool
    var head: String
    var body: String
    var toast: String
}

/// 单次原子动作（零对话派发）
enum AtomicAction: String, CaseIterable, Identifiable, Sendable {
    case structure
    case todo
    case compact
    case redact

    var id: String { rawValue }

    var title: String {
        switch self {
        case .structure: return "结构化提示词"
        case .todo: return "提炼 Todo → 提醒事项"
        case .compact: return "压缩为单行"
        case .redact: return "密钥脱敏"
        }
    }

    var subtitle: String {
        switch self {
        case .structure: return "保留 {{变量}}"
        case .todo: return "EventKit 双向"
        case .compact: return "本地零延迟"
        case .redact: return "拦截 sk- / Bearer"
        }
    }
}

/// 外部 Agent 直连目标
enum ExternalAgent: String, CaseIterable, Identifiable, Hashable, Sendable {
    case ompACP
    case piCLI
    case claudeCode
    case cursor
    case codexCLI
    case appleNotes

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ompACP: return "omp (ACP)"
        case .piCLI: return "pi"
        case .claudeCode: return "Claude Code"
        case .cursor: return "Cursor"
        case .codexCLI: return "Codex CLI"
        case .appleNotes: return "Apple 备忘录"
        }
    }

    var subtitle: String {
        switch self {
        case .ompACP: return "ACP over stdio"
        case .piCLI: return "pi -p 单次"
        case .claudeCode: return "MCP 41 工具"
        case .cursor: return "DeepLink"
        case .codexCLI: return "stdin 单次"
        case .appleNotes: return "按需归档"
        }
    }

    var showsDot: Bool {
        switch self {
        case .ompACP, .piCLI, .claudeCode, .cursor, .codexCLI: return true
        case .appleNotes: return false
        }
    }

    /// 是否走真实本地 CLI 进程（ACP / pi）执行。
    var runsLiveCLI: Bool {
        self == .ompACP || self == .piCLI
    }
}

/// 顶部撤销吐司状态
struct ToastState: Identifiable {
    let id = UUID()
    let message: String
    /// 右侧动作回调（可撤销操作的「撤销」，或权限引导等自定义动作；nil 不展示按钮）与自定义标题（nil → 「撤销」，此时 ⌘Z 也可触发）。
    let undo: (() -> Void)?
    var actionTitle: String? = nil
    let duration: TimeInterval
}

// MARK: - NativeClip → UI 模型映射

extension NativeClip {
    /// 映射为 UI 层 `ClipItem`：解析附件（老库只读回退 / 绝对路径自动识别 / 单张图片文件缩略图）、易读标题、类型微章、相对时间与提取字段。
    func toClipItem(now: Date = Date()) -> ClipItem {
        let badge = ClipStyle.badge(kind: kind, url: url)
        let paths = ClipAttachments.resolveFilePaths(stored: filePaths, content: content, kind: kind)
        let image = ClipAttachments.resolveImageFile(imageFile) ?? ClipAttachments.singleImagePath(paths)
        let derivedTitle = ClipAttachments.displayTitle(stored: title, content: content, filePaths: paths, imageFile: image)
        let timestamp = createdAt > 0 ? createdAt : lastSeenAt
        return ClipItem(
            id: id,
            kind: badge,
            groupID: groupId,
            app: appName.isEmpty ? "剪贴板" : appName,
            time: ClipStyle.relativeTime(timestamp, now: now),
            isFavorite: favorite,
            title: derivedTitle,
            content: content,
            sense: nil,
            fields: ClipStyle.extractFields(content: content, url: url),
            diffAfter: "",
            tags: tags,
            isSensitive: isSensitive,
            url: url,
            isInPriorityGroup: inPriorityGroup ?? false,
            imageFile: image, filePaths: paths, html: html, rtf: rtf
        )
    }
}

/// 剪贴板展示辅助：类型微章、相对时间、首行标题与字段提取。
enum ClipStyle {
    private static let fieldRegex = try? NSRegularExpression(
        pattern: #"^\s*([A-Za-z_][A-Za-z0-9_ \-]{0,18})\s*[:=]\s*(.{2,80})$"#
    )
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    /// 类型归一到 TEXT / CODE / LINK / FILE / IMAGE / MD（列表展示层再收敛 IMAGE → IMG）。
    static func badge(kind: String, url: String?) -> String {
        let upper = kind.uppercased()
        switch upper {
        case "CODE", "JSON", "LINK", "IMAGE", "FILE", "MD": return upper
        case "MARKDOWN": return "MD"
        case "TEXT": return url == nil ? "TEXT" : "LINK"
        default: return url == nil ? "TEXT" : "LINK"
        }
    }

    /// 取正文第一条非空行作为标题（最多 80 字符）。
    static func firstLine(_ content: String) -> String {
        let line = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? ""
        return String(line.prefix(80))
    }

    /// 相对时间：兼容秒 / 毫秒时间戳；超一周回退日期。
    static func relativeTime(_ raw: Int64, now: Date = Date()) -> String {
        guard raw > 0 else { return "" }
        let seconds = raw > 10_000_000_000 ? Double(raw) / 1000 : Double(raw)
        let delta = max(0, now.timeIntervalSince1970 - seconds)
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(Int(delta / 60)) 分钟前" }
        if delta < 86_400 { return "\(Int(delta / 3600)) 小时前" }
        if delta < 86_400 * 7 { return "\(Int(delta / 86_400)) 天前" }
        return dateFormatter.string(from: Date(timeIntervalSince1970: seconds))
    }

    /// 从 URL 与 `key: value` / `key=value` 行提取可点即复制的字段（最多 5 项）。
    static func extractFields(content: String, url: String?) -> [ClipField] {
        var fields: [ClipField] = []
        if let url, !url.isEmpty {
            fields.append(ClipField(k: "LINK", v: url))
        }
        for rawLine in content.components(separatedBy: .newlines).prefix(24) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.count <= 140, let regex = Self.fieldRegex,
                  let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let keyRange = Range(match.range(at: 1), in: line),
                  let valueRange = Range(match.range(at: 2), in: line) else { continue }
            let key = String(line[keyRange]).trimmingCharacters(in: .whitespaces).uppercased()
            let value = String(line[valueRange]).trimmingCharacters(in: .whitespaces)
            guard !fields.contains(where: { $0.k == key || $0.v == value }) else { continue }
            fields.append(ClipField(k: key, v: value))
            if fields.count >= 5 { break }
        }
        return fields
    }
}
