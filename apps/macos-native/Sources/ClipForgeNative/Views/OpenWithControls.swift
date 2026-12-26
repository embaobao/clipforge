import SwiftUI

/// 「打开」控件：主按钮（系统默认一键打开）+ 极轻下拉（Finder / VS Code / Cursor / iTerm2 / Terminal / 自定义应用）。
/// 链接主按钮为「在浏览器打开 ⌘O」，文件 / 文件夹为「打开 ⌘O」；空间紧张处可只保留下拉（此时下拉内含系统默认）。
struct OpenWithControl: View {
    let subject: OpenSubject
    /// 是否显示主按钮；false 时仅保留下拉。
    var showsPrimary = true
    var primaryKind: CFButtonKind = .standard
    var height: CGFloat = 25
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = OpenTargetStore.shared

    var body: some View {
        let targets = store.menuTargets(for: subject.scope, includingDefault: !showsPrimary)
        HStack(spacing: 4) {
            if showsPrimary {
                CFButton(OpenTargets.defaultActionTitle(for: subject), kind: primaryKind, height: height) {
                    model.openSubject(subject, with: nil)
                }
                .help("用系统默认应用打开（⌘O）")
            }
            if !targets.isEmpty {
                Menu {
                    ForEach(targets) { target in
                        Button(target.name) { model.openSubject(subject, with: target) }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(CFColor.ink2)
                        .frame(width: 20, height: height)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well))
                }
                .menuStyle(BorderlessButtonMenuStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .help("打开方式")
            }
        }
    }
}

/// 右键菜单「打开」项：默认一键打开 + 「打开方式」子菜单；仅链接 / 本地文件（夹）条目渲染。
struct OpenWithMenuItems: View {
    let clip: ClipItem
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = OpenTargetStore.shared

    var body: some View {
        if let subject = OpenTargets.subject(for: clip) {
            Button(OpenTargets.defaultActionTitle(for: subject)) { model.openSubject(subject, with: nil) }
            let targets = store.menuTargets(for: subject.scope, includingDefault: false)
            if !targets.isEmpty {
                Menu("打开方式") {
                    ForEach(targets) { target in
                        Button(target.name) { model.openSubject(subject, with: target) }
                    }
                }
            }
        }
    }
}
