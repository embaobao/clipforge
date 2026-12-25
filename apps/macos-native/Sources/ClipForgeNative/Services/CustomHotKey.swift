import AppKit
import Carbon.HIToolbox
import Foundation

/// 自定义全局快捷键：Carbon 键码 + 修饰键掩码 + 展示符号串（如 `⌃⇧V` / `⌥⌘Space`）。
/// 持久化到 `UserDefaults("cf.customHotkey")`（JSON Data），绝不写入任何外部文件。
struct CustomHotKey: Codable, Equatable, Sendable {
    /// Carbon 虚拟键码（`kVK_*`）。
    var keyCode: UInt32
    /// Carbon 修饰键掩码（`cmdKey` / `controlKey` / `optionKey` / `shiftKey`）。
    var carbonModifiers: UInt32
    /// 展示用符号串，如 `⌃⇧V`。
    var display: String

    /// `UserDefaults` 持久化键。
    static let defaultsKey = "cf.customHotkey"
    /// 允许的修饰键并集：必须至少包含一个，防止裸单键劫持全局输入。
    static let allowedModifiers: UInt32 = UInt32(cmdKey | controlKey | optionKey | shiftKey)
    /// 纯修饰键键码（⌘ / ⇧ / ⌥ / ⌃ / Caps / Fn），不可作为触发主键。
    private static let modifierKeyCodes: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    /// 常用键位键码 → 展示名称（ANSI 布局）。
    private static let keyNames: [UInt32: String] = [
        UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C", UInt32(kVK_ANSI_D): "D",
        UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F", UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H",
        UInt32(kVK_ANSI_I): "I", UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
        UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O", UInt32(kVK_ANSI_P): "P",
        UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R", UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T",
        UInt32(kVK_ANSI_U): "U", UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
        UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
        UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4",
        UInt32(kVK_ANSI_5): "5", UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8",
        UInt32(kVK_ANSI_9): "9", UInt32(kVK_ANSI_0): "0",
        UInt32(kVK_ANSI_Minus): "-", UInt32(kVK_ANSI_Equal): "=", UInt32(kVK_ANSI_LeftBracket): "[",
        UInt32(kVK_ANSI_RightBracket): "]", UInt32(kVK_ANSI_Backslash): "\\", UInt32(kVK_ANSI_Semicolon): ";",
        UInt32(kVK_ANSI_Quote): "'", UInt32(kVK_ANSI_Comma): ",", UInt32(kVK_ANSI_Period): ".",
        UInt32(kVK_ANSI_Slash): "/", UInt32(kVK_ANSI_Grave): "`",
        UInt32(kVK_Space): "Space", UInt32(kVK_Tab): "Tab", UInt32(kVK_Return): "↵",
        UInt32(kVK_Escape): "Esc", UInt32(kVK_Delete): "⌫", UInt32(kVK_ForwardDelete): "⌦",
        UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→", UInt32(kVK_DownArrow): "↓", UInt32(kVK_UpArrow): "↑",
        UInt32(kVK_Home): "Home", UInt32(kVK_End): "End", UInt32(kVK_PageUp): "PageUp", UInt32(kVK_PageDown): "PageDown",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12"
    ]

    /// 由 Carbon 键码与修饰键构造，自动生成展示符号串。
    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = modifiers
        self.display = Self.format(keyCode: keyCode, modifiers: modifiers)
    }

    /// 生成 `⌃⇧V` / `⌥⌘Space` 等清晰符号串（修饰键按 ⌃⌥⇧⌘ 顺序）。
    static func format(keyCode: UInt32, modifiers: UInt32) -> String {
        var prefix = ""
        if modifiers & UInt32(controlKey) != 0 { prefix += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { prefix += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { prefix += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { prefix += "⌘" }
        let name = keyNames[keyCode] ?? "Key\(keyCode)"
        return prefix + name
    }

    /// 合法性校验：至少一个修饰键、无未知修饰位、主键不可为纯修饰键且需为已知键位。
    static func isValid(keyCode: UInt32, modifiers: UInt32) -> Bool {
        guard modifiers & allowedModifiers != 0, modifiers & ~allowedModifiers == 0 else { return false }
        guard !modifierKeyCodes.contains(keyCode) else { return false }
        return keyNames[keyCode] != nil
    }

    /// 常见系统 / 高频快捷键冲突提示表；无冲突返回 nil。
    static func conflictHint(keyCode: UInt32, modifiers: UInt32) -> String? {
        guard modifiers == UInt32(cmdKey) else { return nil }
        switch keyCode {
        case UInt32(kVK_ANSI_C): return "⌘C 是系统复制快捷键，录制后会抢占文本复制，请换一个组合键"
        case UInt32(kVK_ANSI_V): return "⌘V 是系统粘贴快捷键，录制后会抢占文本粘贴，请换一个组合键"
        case UInt32(kVK_ANSI_X): return "⌘X 是系统剪切快捷键，录制后会抢占文本剪切，请换一个组合键"
        case UInt32(kVK_ANSI_A): return "⌘A 是系统全选快捷键，录制后会抢占文本全选，请换一个组合键"
        case UInt32(kVK_ANSI_Z): return "⌘Z 是系统撤销快捷键，录制后会抢占文本撤销，请换一个组合键"
        case UInt32(kVK_ANSI_Q): return "⌘Q 通常用于退出当前应用，录制后可能意外退出其他 App，请换一个组合键"
        case UInt32(kVK_ANSI_W): return "⌘W 是关闭窗口快捷键，录制后会抢占窗口关闭，请换一个组合键"
        case UInt32(kVK_Tab): return "⌘Tab 是系统应用切换器快捷键，无法被普通全局热键安全覆盖，请换一个组合键"
        case UInt32(kVK_Space): return "⌘Space 通常由 Spotlight 搜索占用，录制后可能冲突或被系统拒绝，请换一个组合键"
        default: return nil
        }
    }

    /// 把 AppKit 修饰键标志转换为 Carbon 修饰键掩码。
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        return result
    }

    /// 从 `UserDefaults` 读取并校验自定义快捷键；缺省 / 脏数据 / 非法值返回 nil。
    static func load(from defaults: UserDefaults = .standard) -> CustomHotKey? {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(CustomHotKey.self, from: data),
              isValid(keyCode: decoded.keyCode, modifiers: decoded.carbonModifiers) else { return nil }
        return decoded
    }

    /// 写入 `UserDefaults`（JSON Data），供下次启动恢复。
    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
