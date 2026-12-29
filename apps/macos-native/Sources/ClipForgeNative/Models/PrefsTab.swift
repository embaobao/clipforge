import SwiftUI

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

/// 设置中心页签：4 组 10 项，含彩色 Squircle SF Symbol 图标、分组与兼容旧引用。
enum PrefsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case capture
    case groups
    case permissions
    case privacy
    case storage
    case appearance
    case gateway
    case hosts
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
        case .hosts: return "Hosts 管理"
        case .agents: return "Agent 与 MCP"
        }
    }

    /// 所属设置分组。
    var group: PrefsGroup {
        switch self {
        case .general, .capture, .groups: return .clipboard
        case .permissions, .privacy: return .security
        case .storage, .appearance: return .data
        case .gateway, .hosts, .agents: return .extensions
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
        case .hosts: return "network"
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
        case .hosts: return "0EA5E9"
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
