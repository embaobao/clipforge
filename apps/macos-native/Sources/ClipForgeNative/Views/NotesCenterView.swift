import SwiftUI

/// 随记与 Todo 中心（1040×540）：三栏无框布局（左分类 + 中随记卡片 + 右正文/可勾选 Todo）。
/// 左栏展示真实 EventKit 授权圆点；Todo 勾销经 RemindersSync 双向同步提醒事项，正文按需同步备忘录。
struct NotesCenterView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("cf.notes.sidebarCollapsed") private var sidebarCollapsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassWindowShell(blurRadius: model.blurPx) {
            VStack(spacing: 0) {
                AuxiliaryWindowHeader(
                    title: "随记与 Todo",
                    sidebarCollapsed: sidebarCollapsed,
                    onToggleSidebar: toggleSidebar
                )
                HStack(spacing: 0) {
                    sidebar
                        .frame(width: sidebarCollapsed ? 0 : 196, alignment: .leading)
                        .clipped()
                        .opacity(sidebarCollapsed ? 0 : 1)
                        .allowsHitTesting(!sidebarCollapsed)
                    notesMid
                    editor
                }
            }
        }
        .overlay(alignment: .top) {
            UndoToastBanner().padding(.top, 48)
        }
        .onReceive(NotificationCenter.default.publisher(for: .cfToggleNotesSidebar)) { _ in
            toggleSidebar()
        }
        .animation(reduceMotion ? nil : DesignTokens.ease, value: sidebarCollapsed)
    }

    /// 切换并持久化随记侧栏折叠状态，尊重 reduceMotion。
    private func toggleSidebar() {
        withAnimation(reduceMotion ? nil : DesignTokens.ease) { sidebarCollapsed.toggle() }
    }

    // MARK: - 左栏（196pt）

    private var promptCount: Int {
        model.notes.filter { $0.category == .prompt }.count
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            SectionLabel("随记与 TODO")
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 6)

            SidebarItemButton(title: "全部随记", trailing: "\(model.notes.count)", isActive: model.noteFilter == .all) {
                model.setNoteFilter(.all)
            }
            SidebarItemButton(title: "待办 Todo", trailing: "\(model.undoneTodoCount)", isActive: model.noteFilter == .todo) {
                model.setNoteFilter(.todo)
            }
            SidebarItemButton(title: "常用提示词", trailing: "\(promptCount)", isActive: model.noteFilter == .prompt) {
                model.setNoteFilter(.prompt)
            }

            SectionLabel("Apple 系统同步")
                .padding(.horizontal, 10)
                .padding(.top, 20)
                .padding(.bottom, 6)

            VStack(alignment: .leading, spacing: 4) {
                systemSyncRow(ok: model.reminders.isAuthorized, text: "提醒事项 · 双向")
                systemSyncRow(ok: true, text: "备忘录 · 按需归档")
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)

            Spacer(minLength: 0)
        }
        .frame(width: 196, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(CFColor.well)
    }

    private func systemSyncRow(ok: Bool, text: String) -> some View {
        HStack(spacing: 4) {
            DotIndicator(ok: ok)
            Text(text)
                .font(.cfSans(11))
                .foregroundStyle(CFColor.ink2)
                .lineLimit(1)
        }
    }

    // MARK: - 中栏（256pt）

    private var notesMid: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 6) {
                ForEach(model.filteredNotes) { note in
                    NoteCardView(note: note, isActive: model.currentNote?.id == note.id) {
                        model.selectNote(note.id)
                    }
                }
                if model.filteredNotes.isEmpty {
                    Text("暂无随记")
                        .font(.cfSans(11.5))
                        .foregroundStyle(CFColor.ink3)
                        .padding(.top, 18)
                }
            }
            .padding(.top, 14)
            .padding(.horizontal, 10)
            .padding(.bottom, 14)
        }
        .frame(width: 256)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(CFColor.hairline)
                .frame(width: 0.5)
                .allowsHitTesting(false)
        }
    }

    // MARK: - 右栏编辑区

    @ViewBuilder
    private var editor: some View {
        if let note = model.currentNote {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 13) {
                    editorHeader(note)
                    Text("\(note.updated) · Markdown 单一事实源 · 永久保护")
                        .font(.cfSans(11.5))
                        .foregroundStyle(CFColor.ink3)
                    Text(RichText.highlight(note.body))
                        .font(.cfSans(13, .regular))
                        .lineSpacing(5.5)
                        .foregroundStyle(CFColor.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background {
                            RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                                .fill(CFColor.well)
                        }
                    if !note.todos.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            SectionLabel("待办清单 · 双向同步 Apple 提醒事项 (EventKit)")
                            ForEach(note.todos) { todo in
                                TodoRowView(todo: todo) {
                                    model.toggleTodo(noteID: note.id, todoID: todo.id)
                                }
                            }
                        }
                    }
                }
                .padding(EdgeInsets(top: 22, leading: 26, bottom: 22, trailing: 26))
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            Text("暂无随记")
                .font(.cfSans(12.5))
                .foregroundStyle(CFColor.ink3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func editorHeader(_ note: NoteItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(note.title)
                .font(.cfSans(19, .semibold))
                .tracking(-0.475)
                .foregroundStyle(CFColor.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                CFButton(note.syncedNotes ? "更新到备忘录" : "同步 Apple 备忘录") {
                    model.syncNoteToAppleNotes(noteID: note.id)
                }
                CFButton("派发 Agent", kind: .blue) {
                    model.dispatchNoteToClaudeCode(noteID: note.id)
                }
            }
        }
    }
}

private struct NoteCardView: View {
    let note: NoteItem
    let isActive: Bool
    let onTap: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4) {
                Text(note.title)
                    .font(.cfSans(12.5, .semibold))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(note.preview)
                    .font(.cfSans(11, .regular))
                    .foregroundStyle(CFColor.ink2)
                    .lineSpacing(2)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(note.updated + (note.syncedNotes ? " · 已同步备忘录" : ""))
                    .font(.cfMono(10, .regular))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isActive ? CFColor.wellStrong : (hovering ? CFColor.hover : Color.clear))
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { hovering = $0 }
        .animation(DesignTokens.easeFast, value: hovering)
    }
}

private struct TodoRowView: View {
    let todo: TodoItem
    let onTap: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(todo.done ? CFColor.blue : CFColor.elevated)
                            .frame(width: 17, height: 17)
                            .shadow(color: CFColor.shadowSoft, radius: 3, x: 0, y: 1)
                        if todo.done {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                    }
                    Text(todo.text)
                        .font(.cfSans(13, .regular))
                        .foregroundStyle(CFColor.ink)
                        .strikethrough(todo.done)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                StatusPill(text: todo.synced ? "已同步 iCloud" : "仅本地")
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hovering ? CFColor.wellStrong : CFColor.well)
            }
            .opacity(todo.done ? 0.55 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { hovering = $0 }
        .animation(DesignTokens.easeFast, value: hovering)
    }
}
