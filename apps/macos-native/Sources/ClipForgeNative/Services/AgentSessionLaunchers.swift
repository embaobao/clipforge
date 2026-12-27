import AppKit
import Foundation

/// GitHub 链接解析结果：`owner/repo` 与页面类型（仓库 / Issue / PR / 文件），供「最后一米」Agent 会话直达生成分析指令。
struct GitHubRepoRef: Equatable, Sendable {
    /// 页面类型；仓库下其它子路径（releases / actions 等）归为 unknown。
    enum Kind: String, Equatable, Sendable { case repo, issue, pull, blob, unknown }

    let owner: String
    let repo: String
    /// `owner/repo`。
    let slug: String
    /// 可直接 `git clone`：SSH 形态输入保留 SSH，其余归一为 `https://github.com/owner/repo.git`。
    let cloneURL: String
    let kind: Kind
    /// PR / Issue 编号；其它类型为 nil。
    let number: Int?

    /// GitHub 保留的顶层路由名：命中即视为非仓库页面（如 notifications / settings）。
    private static let reserved: Set<String> = ["about", "apps", "collections", "contact", "dashboard", "enterprise", "explore", "features", "import", "login", "marketplace", "new", "notifications", "orgs", "organizations", "pricing", "search", "security", "settings", "signup", "site", "sponsors", "topics", "trending"]

    /// 解析 `https://github.com/owner/repo(/...)`、`git@github.com:owner/repo.git`、`github.com/owner/repo`；非 GitHub 域、非仓库页面或格式非法返回 nil。
    static func parse(_ raw: String) -> GitHubRepoRef? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>[](){}.,;:!?"))
        let lower = text.lowercased()
        let isSSH = lower.hasPrefix("git@github.com:") || lower.hasPrefix("ssh://git@github.com/")
        for prefix in ["git@github.com:", "ssh://git@github.com/"] where lower.hasPrefix(prefix) {
            text = "https://github.com/" + String(text.dropFirst(prefix.count))
        }
        if lower.hasPrefix("github.com/") || lower.hasPrefix("www.github.com/") { text = "https://" + text }
        guard let components = URLComponents(string: text), ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              ["github.com", "www.github.com"].contains(components.host?.lowercased() ?? "") else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        let isName = { (part: String) in part != "." && part != ".." && part.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil }
        guard parts.count >= 2, isName(parts[0]), !reserved.contains(parts[0].lowercased()), isName(parts[1]) else { return nil }
        var repo = parts[1]
        if repo.hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        guard !repo.isEmpty else { return nil }
        let tail = Array(parts.dropFirst(2))
        var kind = Kind.repo
        var number: Int? = nil
        if let section = tail.first {
            kind = ["blob", "tree", "raw", "blame"].contains(section) ? .blob : .unknown
            if ["pull", "issues"].contains(section), tail.count > 1, let parsed = Int(tail[1]) {
                kind = section == "pull" ? .pull : .issue
                number = parsed
            }
        }
        let slug = "\(parts[0])/\(repo)"
        return GitHubRepoRef(owner: parts[0], repo: repo, slug: slug, cloneURL: isSSH ? "git@github.com:\(slug).git" : "https://github.com/\(slug).git",
                             kind: kind, number: number)
    }
}

/// 启动上下文：占位符取值来源，全部可选；`dir` 为本地项目目录（支持 `~`），缺失值的占位符参数在展开时整体丢弃。
struct AgentLaunchContext: Equatable, Sendable {
    var prompt: String? = nil
    var url: String? = nil
    var dir: String? = nil
    var repo: GitHubRepoRef? = nil
}

/// 外部 Agent 会话启动器声明：应用 + 参数数组模板，统一注册到 `AgentSessionLaunchers.builtins`，不在面板堆砌按钮。
struct AgentLauncherSpec: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var name: String
    var systemImage: String
    /// 应用 `.app` 路径或 bundle id：含 `/` 按路径探测，否则按 bundle id 查找；空串表示系统默认（浏览器 / 终端）。
    var appPathOrBundleID: String
    /// 参数模板：每个元素即一个 argv 参数，绝不拼成 shell 字符串；占位符 `{prompt}` `{url}` `{repo}` `{repo_url}` `{dir}`。
    var argumentTemplate: [String]
    var description: String
    /// 仅对 GitHub 链接条目推荐。
    var supportsGitHubOnly: Bool
}

/// M3 · 外部 Agent 会话直达（纯函数）：预置「最后一米」启动器、参数数组安全展开、按内容推荐、GitHub 分析提示词与安装探测；零 shell、零阻塞。
enum AgentSessionLaunchers {
    /// 预置 6 个会话模板；终端类 CLI 模板首元素为命令名，宿主 iTerm2（由启动方按需回退 Terminal.app）。
    static let builtins: [AgentLauncherSpec] = [
        AgentLauncherSpec(id: "codex-cli", name: "Codex CLI（iTerm2 / 终端）", systemImage: "terminal", appPathOrBundleID: "com.googlecode.iterm2", argumentTemplate: ["codex", "{prompt}"], description: "在终端用 Codex 开启会话，自动带上分析指令或优化后的提示词", supportsGitHubOnly: false),
        AgentLauncherSpec(id: "claude-code", name: "Claude Code", systemImage: "chevron.left.forwardslash.chevron.right", appPathOrBundleID: "com.googlecode.iterm2", argumentTemplate: ["claude", "{prompt}"], description: "在终端用 Claude Code 开启会话，自动带上提示词或 GitHub 仓库总结", supportsGitHubOnly: false),
        AgentLauncherSpec(id: "antigravity", name: "Antigravity", systemImage: "sparkles", appPathOrBundleID: "com.google.antigravity", argumentTemplate: ["{prompt}"], description: "直开 Antigravity 会话并带上提示词", supportsGitHubOnly: false),
        AgentLauncherSpec(id: "cursor", name: "Cursor", systemImage: "cursorarrow.rays", appPathOrBundleID: "com.todesktop.230313mzl4w4u92", argumentTemplate: ["{dir}"], description: "打开本地项目目录继续处理（无目录时仅拉起应用）", supportsGitHubOnly: false),
        AgentLauncherSpec(id: "vscode", name: "VS Code", systemImage: "curlybraces", appPathOrBundleID: "com.microsoft.VSCode", argumentTemplate: ["{dir}"], description: "打开本地项目目录继续处理（无目录时仅拉起应用）", supportsGitHubOnly: false),
        AgentLauncherSpec(id: "github-browser", name: "GitHub 浏览器分析", systemImage: "globe", appPathOrBundleID: "", argumentTemplate: ["{url}"], description: "在默认浏览器打开 GitHub 页面查看 PR / Issue / 代码", supportsGitHubOnly: true)
    ]

    /// 逐项展开参数模板：`{prompt}` 先经 `SmartActions.maskEdges` 脱敏，`{dir}` 展开 `~`；含缺失占位符的参数整体丢弃，返回值直接作为参数数组使用。
    static func expandArguments(_ spec: AgentLauncherSpec, context: AgentLaunchContext) -> [String] {
        let values: [String: String?] = [
            "{prompt}": context.prompt.map(SmartActions.maskEdges), "{url}": context.url, "{repo}": context.repo?.slug,
            "{repo_url}": context.repo?.cloneURL, "{dir}": context.dir
        ]
        return spec.argumentTemplate.compactMap { template -> String? in
            var out = template
            for (token, value) in values {
                guard out.contains(token) else { continue }
                guard let value, !value.isEmpty else { return nil }
                // 仅 `~` 开头的目录做家目录展开（expandingTildeInPath 会把链接的 `//` 压成 `/`，不能对链接用）
                out = out.replacingOccurrences(of: token, with: token == "{dir}" && value.hasPrefix("~") ? (value as NSString).expandingTildeInPath : value)
            }
            return out
        }
    }

    /// 推荐顺序：GitHub 链接 → 仓库 / PR / Issue 分析优先；报错 / 代码 / 提示词 → Codex / Claude Code / Antigravity / Cursor；其余 → 编辑器优先。敏感条目不外发，返回空。
    static func recommendedLaunchers(for clip: ClipItem) -> [AgentLauncherSpec] {
        let kind = SmartActions.detectKind(clip.content, kind: clip.kind, url: clip.url)
        guard !clip.isSensitive, kind != .secretToken else { return [] }
        let link = clip.url ?? AppModel.firstURL(in: clip.content) ?? clip.content
        let order = GitHubRepoRef.parse(link) != nil ? ["codex-cli", "claude-code", "antigravity", "github-browser", "cursor", "vscode"]
            : [.errorLog, .code, .prompt].contains(kind) ? ["codex-cli", "claude-code", "antigravity", "cursor"] : ["cursor", "vscode", "codex-cli", "claude-code", "antigravity"]
        return order.compactMap { id in builtins.first { $0.id == id } }
    }

    /// 生成结构化仓库 / PR / Issue / 文件分析提示词（含 slug、地址与 clone 命令），可直接交给任意 Agent。
    static func buildGitHubAnalysisPrompt(for ref: GitHubRepoRef, rawURL: String) -> String {
        let target: String, outline: String
        switch ref.kind {
        case .repo: (target, outline) = ("仓库整体分析", "1. 仓库概览（用途 / 成熟度 / 许可证）\n2. 目录结构与核心模块\n3. 技术栈与关键依赖\n4. 活跃度、贡献指南与已知问题\n5. 本地快速上手步骤")
        case .pull: (target, outline) = ("Pull Request #\(ref.number ?? 0) 审查", "1. PR 目的与变更范围\n2. 逐文件变更要点\n3. 风险点与回归测试建议\n4. 审查结论（可合并 / 需修改）")
        case .issue: (target, outline) = ("Issue #\(ref.number ?? 0) 分析", "1. 问题现象与复现步骤\n2. 根因分析（定位到文件 / 函数）\n3. 关联 PR / 提交 / 相似 Issue\n4. 建议修复方案")
        case .blob: (target, outline) = ("文件内容解读", "1. 文件职责与调用方\n2. 关键逻辑逐段解读\n3. 潜在缺陷与改进建议")
        case .unknown: (target, outline) = ("页面内容分析", "1. 页面要点\n2. 与当前任务的关系\n3. 可执行的下一步")
        }
        return """
        你是资深开源项目分析助手。请基于下面的 GitHub 链接完成「\(target)」，输出中文 Markdown；只依据可核实的信息，不确定处明确标注。
        【仓库】\(ref.slug)
        【地址】\(rawURL)
        【克隆】git clone \(ref.cloneURL)

        请按以下结构输出：
        \(outline)
        """
    }

    /// 安装探测（零阻塞、不起进程）：路径存在或 LaunchServices 能按 bundle id 定位即视为已安装；空目标（系统默认）恒为 true。
    static func isInstalled(_ spec: AgentLauncherSpec) -> Bool {
        let target = spec.appPathOrBundleID
        if target.isEmpty { return true }
        return target.contains("/") ? FileManager.default.fileExists(atPath: (target as NSString).expandingTildeInPath) : NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) != nil
    }
}
