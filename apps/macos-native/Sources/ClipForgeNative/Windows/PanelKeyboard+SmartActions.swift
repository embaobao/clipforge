import AppKit

/// 顶部智能快捷按钮的键盘路由：⌥1–⌥4 直触发，文本编辑态自动让位不干扰输入。
extension PanelManager {
    /// 处理 ⌥1–⌥4 智能按钮快捷键；命中返回 true 并消费事件。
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
        model.triggerSmartActionShortcut(number)
        return true
    }

    /// 物理数字键 1–4（含小键盘）的 keyCode 映射，避免 Option 修饰改变字符。
    static func smartActionNumber(forKeyCode keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18, 83: return 1
        case 19, 84: return 2
        case 20, 85: return 3
        case 21, 86: return 4
        default: return nil
        }
    }
}
