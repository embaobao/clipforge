import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 设置页「打开方式与应用」管理卡片：预置 + 自定义应用列表（安装状态灯 / 参数模板预览 / 启停开关）；
/// 「+ 添加应用」支持 `NSOpenPanel` 选取 `.app` 或手填路径，配置 `{path}` / `{dir}` / `{url}` 参数模板与适用范围，自定义项可编辑 / 删除。
struct SettingsOpenTargetsSection: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = OpenTargetStore.shared
    /// 编辑中的草稿（非 nil 时显示编辑卡片）。
    @State private var draft: OpenTargetApp?
    @State private var argsText = ""

    private let editableScopes: [OpenTargetScope] = [.file, .folder, .url]

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SectionLabel("打开方式与应用").padding(.horizontal, 2)
            Text("链接 / 文件 / 文件夹可一键用系统默认打开（⌘O），并在菜单中切换到其它已配置应用；未安装的预置应用标灰且不出现在菜单。")
                .font(.cfSans(11.2))
                .foregroundStyle(CFColor.ink2)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
            PreferenceGroupCard {
                ForEach(Array(store.targets.enumerated()), id: \.element.id) { index, target in
                    if index > 0 { RowDivider() }
                    targetRow(target)
                }
            }
            if let draft {
                editor(draft)
            } else {
                HStack {
                    Spacer(minLength: 0)
                    CFButton("+ 添加应用", height: 26) { beginEditing(nil) }
                }
                .padding(.horizontal, 2)
            }
        }
        .onAppear { store.refreshInstallation() }
    }

    private func targetRow(_ target: OpenTargetApp) -> some View {
        let installed = store.installedIDs.contains(target.id)
        return PreferenceRow(title: target.name, subtitle: subtitle(target), showsDot: true, dotOk: installed) {
            HStack(spacing: 6) {
                StatusPill(
                    text: installed ? "已安装" : "未安装",
                    fg: installed ? CFColor.green : CFColor.ink3,
                    bg: installed ? CFColor.greenSoft : CFColor.wellStrong
                )
                if !target.isBuiltin {
                    CFButton("编辑", kind: .ghost, height: 25) { beginEditing(target) }
                    CFButton("删除", kind: .ghost, height: 25) { store.remove(id: target.id) }
                }
                TogglePill(isOn: Binding(get: { target.enabled }, set: { store.setEnabled($0, id: target.id) }))
            }
        }
    }

    /// 参数模板预览：路径 · 参数 · 适用范围。
    private func subtitle(_ target: OpenTargetApp) -> String {
        let path = target.appPath.isEmpty ? "系统默认（NSWorkspace）" : target.appPath
        let args = target.argsTemplate.isEmpty ? "无参数" : target.argsTemplate.joined(separator: " ")
        return "\(path) · 参数：\(args) · 适用：\(target.scopes.map(\.title).joined(separator: " / "))"
    }

    // MARK: - 新增 / 编辑

    private func editor(_ target: OpenTargetApp) -> some View {
        PreferenceGroupCard {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(target.isBuiltin ? "添加应用" : "编辑应用")
                field("名称", text: Binding(get: { draft?.name ?? "" }, set: { draft?.name = $0 }))
                HStack(spacing: 6) {
                    field("应用路径（.app）", text: Binding(get: { draft?.appPath ?? "" }, set: { draft?.appPath = $0 }))
                    CFButton("选取 .app…", height: 26) { pickApp() }
                }
                field("参数模板（空格分隔，支持 {path} / {dir} / {url}）", text: $argsText)
                scopePicker
                HStack {
                    Text("示例：VS Code 填 {path}；iTerm2 / Terminal 填 {dir}")
                        .font(.cfSans(10.5))
                        .foregroundStyle(CFColor.ink3)
                    Spacer(minLength: 0)
                    CFButton("取消", kind: .ghost, height: 26) { draft = nil }
                    CFButton("保存", kind: .primary, height: 26) { saveDraft() }
                }
            }
            .padding(.vertical, 8)
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.cfSans(11.5))
                .foregroundStyle(CFColor.ink2)
                .frame(width: 200, alignment: .leading)
            TextField("", text: text)
                .textFieldStyle(.plain)
                .font(.cfSans(11.5))
                .foregroundStyle(CFColor.ink)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.well))
        }
    }

    private var scopePicker: some View {
        HStack(spacing: 10) {
            Text("适用范围")
                .font(.cfSans(11.5))
                .foregroundStyle(CFColor.ink2)
                .frame(width: 200, alignment: .leading)
            HStack(spacing: 4) {
                ForEach(editableScopes, id: \.self) { scope in
                    let active = draft?.scopes.contains(scope) ?? false
                    Button {
                        guard var current = draft else { return }
                        if let index = current.scopes.firstIndex(of: scope) {
                            current.scopes.remove(at: index)
                        } else {
                            current.scopes = current.scopes.filter { $0 != .any }
                            current.scopes.append(scope)
                        }
                        draft = current
                    } label: {
                        Text(scope.title)
                            .font(.cfSans(11.5, active ? .semibold : .medium))
                            .foregroundStyle(active ? CFColor.ink : CFColor.ink2)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? CFColor.elevated : CFColor.well))
                    }
                    .buttonStyle(NoChromeButtonStyle())
                }
            }
        }
    }

    private func beginEditing(_ target: OpenTargetApp?) {
        let target = target ?? OpenTargetApp(id: UUID().uuidString, name: "", appPath: "", argsTemplate: ["{path}"], scopes: [.file, .folder], enabled: true, isBuiltin: false)
        argsText = target.argsTemplate.joined(separator: " ")
        draft = target
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft?.appPath = url.path
        if (draft?.name ?? "").isEmpty { draft?.name = url.deletingPathExtension().lastPathComponent }
    }

    private func saveDraft() {
        guard var target = draft else { return }
        target.name = target.name.trimmingCharacters(in: .whitespaces)
        guard !target.name.isEmpty, !target.appPath.isEmpty else {
            model.showToast("请填写名称与应用路径")
            return
        }
        target.argsTemplate = OpenTargetApp.parseArgs(argsText)
        if target.scopes.isEmpty { target.scopes = [.any] }
        store.upsert(target)
        draft = nil
    }
}
