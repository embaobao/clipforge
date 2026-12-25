import Foundation
import CoreGraphics

/// 剪贴板列表密度：舒适 54pt / 紧凑 42pt，持久化到 `UserDefaults("cf.density")`。
enum ListDensity: String, CaseIterable, Identifiable, Sendable {
    case comfortable
    case compact

    var id: String { rawValue }
    /// `UserDefaults` 持久化键。
    static let defaultsKey = "cf.density"
    /// 默认密度：舒适 54pt。
    static let defaultDensity: ListDensity = .comfortable

    /// 设置页展示名称。
    var title: String {
        switch self {
        case .comfortable: return "舒适"
        case .compact: return "紧凑"
        }
    }

    /// 单行高度（pt）：舒适 54 / 紧凑 42。
    var rowHeight: CGFloat {
        switch self {
        case .comfortable: return 54
        case .compact: return 42
        }
    }

    /// 从 `UserDefaults` 读取；缺省或脏值回退舒适。
    static func load(from defaults: UserDefaults = .standard) -> ListDensity {
        guard let raw = defaults.string(forKey: defaultsKey), let density = ListDensity(rawValue: raw) else {
            return defaultDensity
        }
        return density
    }

    /// 写入 `UserDefaults`，下次启动与列表实时生效。
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// 图片 OCR 引擎选择：默认离线 Vision，可选用户配置的 OpenAI 兼容多模态网关。
enum OCRMode: String, CaseIterable, Identifiable, Sendable {
    case visionOffline
    case multimodalGateway

    var id: String { rawValue }
    /// `UserDefaults` 持久化键。
    static let defaultsKey = "cf.ocr.mode"

    /// 设置页 / Companion 展示名称。
    var title: String {
        switch self {
        case .visionOffline: return "离线 Vision（默认）"
        case .multimodalGateway: return "兼容多模态网关"
        }
    }

    /// 简短按钮文案。
    var shortTitle: String {
        switch self {
        case .visionOffline: return "离线 Vision"
        case .multimodalGateway: return "多模态网关"
        }
    }

    /// 从 `UserDefaults` 读取；缺省或脏值回退离线 Vision。
    static func load(from defaults: UserDefaults = .standard) -> OCRMode {
        guard let raw = defaults.string(forKey: defaultsKey), let mode = OCRMode(rawValue: raw) else {
            return .visionOffline
        }
        return mode
    }

    /// 写入 `UserDefaults`。
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}
