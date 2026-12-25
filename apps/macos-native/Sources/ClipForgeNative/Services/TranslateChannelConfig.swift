import Foundation

/// 四类可配置翻译通道（顺序与启停持久化到 `cf.translate.channels`，并与 `app-config.json` 翻译配置同步）。
enum TranslateChannelKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case localLLM
    case configuredGateway
    case freeOnline
    case systemTranslation

    var id: String { rawValue }

    /// 设置页展示名。
    var title: String {
        switch self {
        case .localLLM: return "本机小模型"
        case .configuredGateway: return "已配置兼容网关"
        case .freeOnline: return "免登录在线联合"
        case .systemTranslation: return "macOS 系统翻译"
        }
    }

    /// 一句话说明（来源 / 代理 / 降级策略）。
    var detail: String {
        switch self {
        case .localLLM: return "Ollama / LM Studio / Magpie 回环直连，<source_text> 防注入"
        case .configuredGateway: return "主 → 备兼容网关，Keychain 取 Key，支持代理"
        case .freeOnline: return "Edge + Google GTX，10 分钟粘性，非末位 4.5s 快切"
        case .systemTranslation: return "Translation 框架标记；无图形会话时自动降级"
        }
    }
}

/// 单通道配置：顺序由数组下标表达，启停独立。
struct TranslateChannelConfig: Codable, Equatable, Identifiable, Sendable {
    var kind: TranslateChannelKind
    var enabled: Bool = true
    var id: String { kind.rawValue }
}

/// 翻译通道持久化（UserDefaults `cf.translate.channels`），加载时自动补齐缺失通道并去重。
enum TranslateChannelStore {
    static let defaultsKey = "cf.translate.channels"

    /// 默认优先级：本机小模型 → 已配置网关 → 免登录在线 → 系统翻译。
    static let defaults: [TranslateChannelConfig] = [
        TranslateChannelConfig(kind: .localLLM, enabled: true),
        TranslateChannelConfig(kind: .configuredGateway, enabled: true),
        TranslateChannelConfig(kind: .freeOnline, enabled: true),
        TranslateChannelConfig(kind: .systemTranslation, enabled: true)
    ]

    static func load(from defaults: UserDefaults = .standard) -> [TranslateChannelConfig] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([TranslateChannelConfig].self, from: data),
              !decoded.isEmpty else { return Self.defaults }
        return normalized(decoded)
    }

    static func save(_ channels: [TranslateChannelConfig], to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(normalized(channels)) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    /// 归一化：保证 4 类通道各出现一次且保留用户顺序；缺失项按默认顺序追加。
    static func normalized(_ channels: [TranslateChannelConfig]) -> [TranslateChannelConfig] {
        var seen = Set<TranslateChannelKind>()
        var result: [TranslateChannelConfig] = []
        for item in channels where !seen.contains(item.kind) {
            seen.insert(item.kind)
            result.append(item)
        }
        for item in Self.defaults where !seen.contains(item.kind) {
            result.append(item)
        }
        return result
    }
}
