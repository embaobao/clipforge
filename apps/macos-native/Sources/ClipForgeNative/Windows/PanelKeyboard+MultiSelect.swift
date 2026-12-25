import AppKit

/// 多选键盘路由：⌘A 全选当前页（搜索框无焦点时）与 ⇧↑ / ⇧↓ 区间扩展。
/// 从 `PanelKeyboard.swift` 拆出，保证单文件 ≤ 500 行并保持路由分级清晰。
extension PanelManager {
    /// ⌘A：搜索框有输入或位于多行编辑时交还 AppKit 原生全选；
    /// 列表态（搜索框无焦点，或搜索框为空时）选中当前页全部条目并进入多选。
    func handleSelectAllShortcut(
        command: Bool,
        shift: Bool,
        option: Bool,
        control: Bool,
        key: String,
        focus: FocusKind
    ) -> Bool {
        guard command, !shift, !option, !control, key == "a" else { return false }
        let listState = focus == .none || (focus == .searchField && model.query.isEmpty)
        guard listState else { return false }
        model.selectAllOnPage()
        return true
    }

    /// ⇧↑ / ⇧↓：从锚点向相邻行扩展多选（纯修饰键组合不触发）。
    func handleShiftArrowMultiSelect(
        keyCode: UInt16,
        shift: Bool,
        command: Bool,
        option: Bool,
        control: Bool
    ) -> Bool {
        guard !command, !option, !control, shift, keyCode == 125 || keyCode == 126 else { return false }
        model.extendSelectionByDelta(keyCode == 125 ? 1 : -1)
        return true
    }
}
