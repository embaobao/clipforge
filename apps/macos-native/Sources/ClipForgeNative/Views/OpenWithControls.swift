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

/// 右键菜单「打开」项：默认一键打开 + 「打开方式」子菜单 + 末尾「唤起 Agent 会话」子段；打开部分仅链接 / 本地文件（夹）条目渲染。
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
        AgentSessionMenuItems(clip: clip)
    }
}

/// 「唤起 Agent 会话」子段（M3）：仅列出 `AgentSessionLaunchers.recommendedLaunchers` 中已安装的模板；
/// GitHub 链接时置顶高亮「分析仓库 / PR」提示词拉起，其余按推荐顺序。自带分隔线，可直接挂到任意右键菜单末尾。
struct AgentSessionMenuItems: View {
    let clip: ClipItem
    /// 启动结果回调；缺省时直接以 toast 展示结果文案。
    var onResult: ((AgentLaunchResult) -> Void)? = nil
    @EnvironmentObject private var model: AppModel

    private var launchers: [AgentLauncherSpec] {
        AgentSessionLaunchers.recommendedLaunchers(for: clip).filter(AgentSessionLaunchers.isInstalled)
    }

    var body: some View {
        let launchers = launchers
        // GitHub 链接：首个已安装且带提示词的启动器置顶高亮。
        let highlight = AgentLauncherRunner.buildLaunchContext(for: clip).repo.flatMap { ref in
            launchers.first { $0.argumentTemplate.contains { $0.contains("{prompt}") } }
                .map { (spec: $0, title: Self.analysisTitle(for: ref)) }
        }
        if !launchers.isEmpty {
            Divider()
            Menu("唤起 Agent 会话") {
                if let highlight {
                    Button { run(highlight.spec) } label: { Label("\(highlight.title) · \(highlight.spec.name)", systemImage: "sparkles") }
                    Divider()
                }
                ForEach(launchers.filter { $0.id != highlight?.spec.id }) { spec in
                    Button(spec.name) { run(spec) }
                }
            }
        }
    }

    /// GitHub 分析动作名（与 `buildGitHubAnalysisPrompt` 的分析目标一致）。
    private static func analysisTitle(for ref: GitHubRepoRef) -> String {
        switch ref.kind {
        case .pull: return "审查 PR"
        case .issue: return "分析 Issue"
        case .blob: return "解读文件"
        case .repo: return "分析仓库"
        case .unknown: return "分析页面"
        }
    }

    /// 拉起并把结果交给回调（缺省 toast）；LaunchServices 的异步失败同样以 toast 报出，绝不静默。
    private func run(_ spec: AgentLauncherSpec) {
        let result = AgentLauncherRunner.launch(
            spec, for: clip,
            writePrompt: { model.copyToPasteboardMarked($0) },
            onFailure: { model.showToast($0) }
        )
        if let onResult { onResult(result) } else { model.showToast(result.message) }
    }
}
