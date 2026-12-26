import AppKit

/// 悬浮动作条的键盘路由：⌥1–⌥4 直触发对应槽位（主面板与悬浮胶囊内通用），文本编辑态自动让位不干扰输入。
extension PanelManager {
    /// 处理 ⌥1–⌥4 悬浮条槽位快捷键；命中返回 true 并消费事件。
    func handleSmartActionShortcut(
        keyCode: UInt16,
        command: Bool,
        shift: Bool,
        option: Bool,
        control: Bool,
        focus: FocusKind
    ) -> Bool {
        guard option, !command, !shift, !control else { return false }
        guard focus != .multiLineEditor, focus != .inlineGroupEditor, focus != .dispatchInput else { return false }
        guard let number = Self.smartActionNumber(forKeyCode: keyCode) else { return false }
        model.triggerSpotlightSlotNumber(number)
        return true
    }

    /// 物理数字键 1–4（含小键盘）的 keyCode 映射，避免 Option 修饰改变字符。
    static func smartActionNumber(forKeyCode keyCode: UInt16) -> Int? {
        guard let number = KeyboardSemantics.digit(forKeyCode: keyCode), (1...4).contains(number) else { return nil }
        return number
    }
}
