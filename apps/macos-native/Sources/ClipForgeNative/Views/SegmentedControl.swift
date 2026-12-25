import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

// MARK: - 滑动胶囊分组条

struct SegmentItem: Identifiable, Equatable {
    let id: String
    let title: String
    var count: Int?

    /// 内置快捷筛选（全部 / 收藏 / 代码 / 链接 / 文本）：不可重命名、不可拖入。
    var isBuiltin: Bool {
        id == "all" || ["fav", "code", "link", "text"].contains(id)
    }
}

/// 自适应内容宽度的胶囊分段条：
/// 支持 `+` 外置新建、原地改名（editingID）、拖拽行投放（onDropClip）与计数跳动（bumpID）。
struct SlidingSegmentTrack: View {
    let items: [SegmentItem]
    @Binding var selection: String
    var editingID: String?
    var bumpID: String?
    var onSelect: (String) -> Void
    var onDoubleClick: ((String) -> Void)?
    var onDropClip: ((String, String) -> Void)?
    var onCommitEdit: ((String) -> Void)?
    var onCancelEdit: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(items) { item in
                        if item.id == editingID {
                            InlinePillEditor(
                                initialText: item.title,
                                placeholder: "标签名…",
                                width: 86,
                                height: 24,
                                onCommit: { onCommitEdit?($0) },
                                onCancel: { onCancelEdit?() }
                            )
                            .padding(.horizontal, 2)
                        } else {
                            SegmentPillButton(
                                item: item,
                                isActive: item.id == selection,
                                isBump: item.id == bumpID,
                                onSelect: { onSelect(item.id) },
                                onRename: { if !item.isBuiltin { onDoubleClick?(item.id) } },
                                onDropClip: item.isBuiltin ? nil : onDropClip
                            )
                            .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
            }
            .frame(height: 30)
            .background(Capsule(style: .continuous).fill(CFColor.well))
            .onChange(of: selection) { _, newValue in
                withAnimation(reduceMotion ? nil : DesignTokens.easeFast) {
                    proxy.scrollTo(newValue)
                }
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.ease, value: bumpID)
    }
}

private struct SegmentPillButton: View {
    let item: SegmentItem
    let isActive: Bool
    let isBump: Bool
    let onSelect: () -> Void
    let onRename: () -> Void
    let onDropClip: ((String, String) -> Void)?

    @State private var isTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 4) {
                Text(item.title)
                    .font(.cfSans(11.5, isActive ? .semibold : .medium))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if let count = item.count {
                    Text("\(count)")
                        .font(.cfMono(9.5, .medium))
                        .foregroundStyle(isBump ? CFColor.blue : (isTargeted ? CFColor.blueInk : CFColor.ink3))
                        .scaleEffect(isBump ? 1.3 : 1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 24)
            .contentShape(Capsule())
            .background {
                if isTargeted {
                    Capsule(style: .continuous).fill(CFColor.blueSoft)
                } else if isActive {
                    Capsule(style: .continuous).fill(CFColor.elevated)
                }
            }
        }
        .buttonStyle(NoChromeButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .simultaneousGesture(TapGesture(count: 2).onEnded { onRename() })
        .scaleEffect(isTargeted ? 1.04 : 1)
        .animation(reduceMotion ? nil : DesignTokens.ease, value: isTargeted)
        .animation(reduceMotion ? nil : DesignTokens.ease, value: isActive)
        .animation(reduceMotion ? nil : DesignTokens.ease, value: isBump)
        .help(item.isBuiltin ? "快捷筛选" : "双击改名 · 拖入条目打标")
        .onDrop(
            of: [UTType.plainText.identifier, UTType.utf8PlainText.identifier],
            isTargeted: $isTargeted
        ) { providers in
            guard let provider = providers.first else { return false }
            provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let raw = object as? String, raw.hasPrefix("clip:") else { return }
                let clipID = String(raw.dropFirst(5))
                DispatchQueue.main.async { onDropClip?(clipID, item.id) }
            }
            return true
        }
    }

    private var textColor: Color {
        isTargeted ? CFColor.blueInk : (isActive ? CFColor.ink : CFColor.ink2)
    }
}

/// 原地编辑胶囊：新分组 / 重命名共用；回车提交，Esc 取消，失焦提交。
struct InlinePillEditor: View {
    let initialText: String
    var placeholder: String = ""
    var width: CGFloat = 82
    var height: CGFloat = 26
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    @State private var text: String = ""
    @State private var committed = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundColor(CFColor.ink3))
            .textFieldStyle(.plain)
            .font(.cfSans(11.5, .medium))
            .foregroundStyle(CFColor.ink)
            .padding(.horizontal, 10)
            .frame(width: width, height: height)
            .background(Capsule(style: .continuous).fill(CFColor.elevated))
            .overlay(Capsule(style: .continuous).strokeBorder(CFColor.blueSoft, lineWidth: 2))
            .focused($focused)
            .onAppear {
                text = initialText
                DispatchQueue.main.async { focused = true }
            }
            .onSubmit { commit() }
            .onKeyPress(.escape) {
                committed = true
                onCancel()
                return .handled
            }
            .onReceive(NotificationCenter.default.publisher(for: .cfCommitInlineEditor)) { _ in
                commit()
            }
            .onChange(of: focused) { _, newValue in
                if !newValue && !committed { commit() }
            }
    }

    private func commit() {
        guard !committed else { return }
        committed = true
        onCommit(text)
    }
}

// MARK: - 富文本高亮（关键字 + {{变量}} / $ENV）

enum RichText {
    /// 原型 `hl()`：高亮代码关键字与 `{{变量}}` / `$ENV` 占位符。
    static func highlight(_ source: String) -> AttributedString {
        guard let regex = try? NSRegularExpression(
            pattern: #"\b(pub|fn|let|if|else)\b|\{\{[^}]+\}\}|\$[A-Z_]+"#
        ) else {
            return AttributedString(source)
        }
        let ns = source as NSString
        var output = AttributedString()
        var cursor = 0
        for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor {
                output += AttributedString(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            }
            let token = ns.substring(with: match.range)
            var piece = AttributedString(token)
            if token.hasPrefix("{{") || token.hasPrefix("$") {
                piece.foregroundColor = CFColor.codePh
                piece.backgroundColor = CFColor.amberSoft
            } else {
                piece.foregroundColor = CFColor.codeKw
            }
            output += piece
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            output += AttributedString(ns.substring(from: cursor))
        }
        return output
    }
}
