import SwiftUI
import Combine

// MARK: - 编辑态：清爽 TextEditor + ⌘S 写回本地 SQLite + 按需存入备忘录

/// 编辑态：干净的原生 TextEditor；`⌘S` 直接写回本地剪贴板库，可按需存入 Apple 备忘录。
struct CompanionEditPane: View {
    let clip: ClipItem
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = ""
    @State private var draftClipID = ""
    @FocusState private var editorFocused: Bool

    private var isMono: Bool {
        clip.kind == "CODE" || clip.kind == "JSON"
    }

    private var isDirty: Bool {
        draftClipID == clip.id && draft != clip.content
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            TextEditor(text: $draft)
                .font(isMono ? .cfMono(12.5, .regular) : .cfSans(13, .regular))
                .foregroundStyle(CFColor.ink)
                .lineSpacing(4)
                .scrollContentBackground(.hidden)
                .focused($editorFocused)
                .padding(10)
                .background {
                    RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                        .fill(CFColor.well)
                }
                .padding(.horizontal, 14)
            bottomBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            draftClipID = clip.id
            draft = clip.content
            DispatchQueue.main.async { editorFocused = true }
        }
        .onChange(of: clip.id) { _, newID in
            commit(showToast: false)
            draftClipID = newID
            draft = clip.content
        }
        .onChange(of: clip.content) { _, newContent in
            guard draftClipID == clip.id, !isDirty else { return }
            draft = newContent
        }
        .onChange(of: editorFocused) { _, focused in
            model.isNoteEditing = focused
        }
        .onChange(of: model.companionOpen) { _, isOpen in
            if !isOpen { commit(showToast: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cfSaveNoteEditor)) { _ in
            commit(showToast: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .cfExitNoteEditor)) { _ in
            commit(showToast: false)
            editorFocused = false
            model.isNoteEditing = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .cfBeginNoteEditing)) { _ in
            editorFocused = false
            DispatchQueue.main.async { editorFocused = true }
        }
        .onDisappear {
            commit(showToast: false)
            model.isNoteEditing = false
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Text(clip.title)
                .font(.cfSans(12, .medium))
                .foregroundStyle(CFColor.ink2)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            Text(isDirty ? "未保存" : "已同步")
                .font(.cfMono(9.5, .medium))
                .foregroundStyle(isDirty ? CFColor.amber : CFColor.ink3)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: isDirty)
    }

    private var bottomBar: some View {
        HStack(spacing: 6) {
            CFButton("保存 ⌘S", kind: .blue) {
                commit(showToast: true)
            }
            CFButton("存入备忘录") {
                commit(showToast: false)
                model.syncCurrentClipToAppleNotes()
            }
            Spacer(minLength: 0)
            if isDirty {
                CFButton("还原", kind: .ghost) {
                    draft = clip.content
                    showToastAfterReset()
                }
                .help("放弃未保存修改")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// 写回本地库：以草稿所属条目 ID 为准，避免切条后误写；无变化静默跳过。
    private func commit(showToast: Bool) {
        let targetID = draftClipID.isEmpty ? clip.id : draftClipID
        guard let persisted = model.clips.first(where: { $0.id == targetID }) else { return }
        guard persisted.content != draft else {
            if showToast { model.showToast("内容无变化") }
            return
        }
        model.saveClipContent(clipID: targetID, content: draft)
        if showToast { model.showToast("已保存到本地剪贴板库") }
    }

    private func showToastAfterReset() {
        model.showToast("已还原为已保存内容")
    }
}
