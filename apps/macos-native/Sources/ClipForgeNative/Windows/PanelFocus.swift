import AppKit

/// 面板直接寻焦目标：搜索框 / 派发输入框 / 多行编辑器。
enum PanelFocusTarget {
    case searchField
    case dispatchInput
    case editor
}

/// AppKit 直接寻焦 helper：makeKeyAndOrderFront 后 2-tick async 把 firstResponder 落到目标输入控件，
/// 同时广播 SwiftUI `@FocusState` 通知，保证切 tab / ⌘K / 唤起主面板后可直接打字。
extension PanelManager {
    /// 安装搜索框 / Companion 焦点通知监听：搜索框聚焦请求来自列表行点击（归还键盘焦点给悬浮胶囊）；
    /// Companion 焦点通知（tab 点击 / ⌘K / ⌘E / openDispatch 共用）。
    func installFocusObservers() {
        let center = NotificationCenter.default
        focusObservers.append(center.addObserver(
            forName: .cfFocusSearchRequest, object: nil, queue: .main
        ) { [weak self] note in
            self?.focusSearchField(
                selectAll: note.userInfo?[FocusSearchRequest.selectAllKey] as? Bool ?? false,
                syncsView: false
            )
        })
        focusObservers.append(center.addObserver(
            forName: .cfFocusDispatchInput, object: nil, queue: .main
        ) { [weak self] _ in
            self?.focusCompanionWindow(target: .dispatchInput, notification: nil)
        })
        focusObservers.append(center.addObserver(
            forName: .cfBeginNoteEditing, object: nil, queue: .main
        ) { [weak self] _ in
            self?.focusCompanionWindow(target: .editor, notification: nil)
        })
    }

    /// 移除焦点通知监听。
    func removeFocusObservers() {
        for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        focusObservers.removeAll()
    }

    /// 搜索框直接寻焦（带 selectAll 语义）：搜索输入已上移到悬浮胶囊，动作条已挂载时把 key 交给动作条窗口，
    /// 否则回退主面板内首个输入框。`syncsView` 为 true 时再广播聚焦请求让 SwiftUI `@FocusState` 同步
    /// （由视图发起的请求传 false，避免回环）。
    func focusSearchField(selectAll: Bool, syncsView: Bool = true) {
        guard let window = actionBar?.panel ?? mainPanel else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async {
            window.makeKey()
            DispatchQueue.main.async {
                if let responder = Self.targetResponder(in: window, target: .searchField) {
                    window.makeFirstResponder(responder)
                }
                if selectAll {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                        (window.firstResponder as? NSTextView)?.selectAll(nil)
                    }
                }
                guard syncsView else { return }
                NotificationCenter.default.post(
                    name: .cfFocusSearchRequest, object: nil,
                    userInfo: [FocusSearchRequest.selectAllKey: selectAll]
                )
            }
        }
    }

    /// Companion 派发输入框直接寻焦。
    func focusCompanionDispatchInput() {
        focusCompanionWindow(target: .dispatchInput, notification: .cfFocusDispatchInput)
    }

    /// Companion 多行编辑器直接寻焦。
    func focusCompanionEditor() {
        focusCompanionWindow(target: .editor, notification: .cfBeginNoteEditing)
    }

    private func focusCompanionWindow(target: PanelFocusTarget, notification: Notification.Name?) {
        guard let window = companionPanel else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async {
            window.makeKey()
            DispatchQueue.main.async {
                if let responder = Self.targetResponder(in: window, target: target) {
                    window.makeFirstResponder(responder)
                }
                if let notification {
                    NotificationCenter.default.post(name: notification, object: nil)
                }
            }
        }
    }

    /// 在窗口视图树里定位目标输入控件（递归查找可编辑 NSTextField / NSTextView）。
    static func targetResponder(in window: NSWindow, target: PanelFocusTarget) -> NSResponder? {
        guard let root = window.contentView else { return nil }
        switch target {
        case .searchField, .dispatchInput:
            return firstTextField(in: root) ?? firstEditableTextView(in: root)
        case .editor:
            return firstEditableTextView(in: root) ?? firstTextField(in: root)
        }
    }

    private static func firstTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable, !field.isHiddenOrHasHiddenAncestor {
            return field
        }
        for sub in view.subviews {
            if let hit = firstTextField(in: sub) { return hit }
        }
        return nil
    }

    private static func firstEditableTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView,
           textView.isEditable, !textView.isFieldEditor, !textView.isHiddenOrHasHiddenAncestor {
            return textView
        }
        for sub in view.subviews {
            if let hit = firstEditableTextView(in: sub) { return hit }
        }
        return nil
    }
}
