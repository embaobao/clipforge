import XCTest
@testable import ClipForgeNative

/// 「最后一米」M3 / M4 / M5 单测：GitHub 链接解析、参数数组安全展开与脱敏、推荐排序与分析提示词、进度总结脱敏跳过、离线习惯统计与建议。
final class AgentLastMileTests: XCTestCase {
    private let secret = "sk-" + "p1234567890" + "cdef"
    private let error = "HTTP 500 Internal Server Error"

    private func clip(_ id: String, _ content: String, app: String = "Cursor", kind: String = "TEXT", sensitive: Bool = false, url: String? = nil) -> ClipItem {
        ClipItem(id: id, kind: kind, groupID: nil, app: app, time: "", isFavorite: false, title: "", content: content,
                 sense: nil, fields: [], diffAfter: "", isSensitive: sensitive, url: url)
    }

    private func expand(_ id: String, _ context: AgentLaunchContext) -> [String] { AgentSessionLaunchers.expandArguments(AgentSessionLaunchers.builtins.first { $0.id == id }!, context: context) }

    private func ids(_ clip: ClipItem) -> [String] { AgentSessionLaunchers.recommendedLaunchers(for: clip).map(\.id) }

    // MARK: - M3 · GitHub 链接解析

    func testGitHubRepoRefParsesRepoPullIssueBlobSSHAndRejectsNonGitHub() {
        let codex = GitHubRepoRef(owner: "openai", repo: "codex", slug: "openai/codex", cloneURL: "https://github.com/openai/codex.git", kind: .repo, number: nil)
        XCTAssertEqual(GitHubRepoRef.parse("https://github.com/openai/codex"), codex)
        XCTAssertEqual(GitHubRepoRef.parse("https://github.com/openai/codex/pull/123#discussion_r1"), GitHubRepoRef(owner: "openai", repo: "codex", slug: "openai/codex", cloneURL: "https://github.com/openai/codex.git", kind: .pull, number: 123))
        XCTAssertEqual(GitHubRepoRef.parse("https://github.com/openai/codex/issues/42"), GitHubRepoRef(owner: "openai", repo: "codex", slug: "openai/codex", cloneURL: "https://github.com/openai/codex.git", kind: .issue, number: 42))
        XCTAssertEqual(GitHubRepoRef.parse("https://github.com/openai/codex/blob/main/README.md"), GitHubRepoRef(owner: "openai", repo: "codex", slug: "openai/codex", cloneURL: "https://github.com/openai/codex.git", kind: .blob, number: nil))
        XCTAssertEqual(GitHubRepoRef.parse("git@github.com:openai/codex.git"), GitHubRepoRef(owner: "openai", repo: "codex", slug: "openai/codex", cloneURL: "git@github.com:openai/codex.git", kind: .repo, number: nil))
        for invalid in ["https://gitlab.com/a/b", "https://github.com/openai", "https://github.com/notifications", "hello world", ""] {
            XCTAssertNil(GitHubRepoRef.parse(invalid), invalid)
        }
    }

    // MARK: - M3 · 参数数组安全展开

    func testExpandArgumentsKeepsArrayShapeMasksSecretsAndDropsMissingValues() {
        let prompt = "Fix \"quoted\" path with spaces; rm -rf $(whoami) `pwd`"
        let context = AgentLaunchContext(prompt: prompt, url: "https://github.com/a/b", dir: "~/proj x")
        XCTAssertEqual(expand("codex-cli", context), ["codex", prompt], "含空格 / 引号 / shell 元字符的提示词必须保持单个参数")
        XCTAssertEqual(expand("codex-cli", AgentLaunchContext(prompt: "API_KEY=" + secret)), ["codex", "API_KEY=sk-p••••cdef"], "密钥必须先脱敏再进入参数数组")
        XCTAssertEqual(expand("cursor", context), [NSHomeDirectory() + "/proj x"], "`~` 目录展开后仍是单个参数")
        XCTAssertEqual(expand("cursor", AgentLaunchContext(prompt: "x")), [], "缺失 {dir} 的参数整体丢弃")
        let repo = GitHubRepoRef.parse("https://github.com/a/b/pull/3")!
        let custom = AgentLauncherSpec(id: "t", name: "t", systemImage: "t", appPathOrBundleID: "", argumentTemplate: ["{repo}", "{repo_url}", "{url}", "{prompt}"], description: "", supportsGitHubOnly: false)
        XCTAssertEqual(AgentSessionLaunchers.expandArguments(custom, context: AgentLaunchContext(prompt: "p", url: "https://x.dev", repo: repo)), ["a/b", "https://github.com/a/b.git", "https://x.dev", "p"])
        XCTAssertTrue(AgentSessionLaunchers.isInstalled(custom), "空目标 = 系统默认，恒为已安装")
        XCTAssertFalse(AgentSessionLaunchers.isInstalled(AgentLauncherSpec(id: "t2", name: "t2", systemImage: "t", appPathOrBundleID: "/Nonexistent/App.app", argumentTemplate: [], description: "", supportsGitHubOnly: false)))
    }

    // MARK: - M3 · 推荐排序与分析提示词

    func testRecommendedLaunchersPrefersRepoAnalysisForGitHubAndAgentsForErrors() {
        let link = "https://github.com/openai/codex/pull/9"
        let githubOrder = ["codex-cli", "claude-code", "antigravity", "github-browser", "cursor", "vscode"]
        XCTAssertEqual(ids(clip("1", link, kind: "LINK", url: link)), githubOrder)
        XCTAssertEqual(ids(clip("2", "see https://github.com/a/b/pull/7 here")), githubOrder, "正文内嵌 GitHub 链接同样识别")
        XCTAssertEqual(ids(clip("3", "git@github.com:openai/codex.git")), githubOrder)
        let prompt = AgentSessionLaunchers.buildGitHubAnalysisPrompt(for: GitHubRepoRef.parse(link)!, rawURL: link)
        XCTAssertTrue(prompt.contains("Pull Request #9 审查") && prompt.contains("【仓库】openai/codex") && prompt.contains("git clone https://github.com/openai/codex.git"))
        XCTAssertEqual(ids(clip("4", error)), ["codex-cli", "claude-code", "antigravity", "cursor"])
        let text = AgentSessionLaunchers.recommendedLaunchers(for: clip("5", "今天天气不错，适合散步。"))
        XCTAssertEqual(text.map(\.id), ["cursor", "vscode", "codex-cli", "claude-code", "antigravity"])
        XCTAssertFalse(text.contains { $0.supportsGitHubOnly }, "非 GitHub 内容不推荐仅 GitHub 可用的启动器")
        XCTAssertTrue(ids(clip("6", secret, sensitive: true)).isEmpty, "敏感内容不外发")
        XCTAssertEqual(AgentSessionLaunchers.builtins.count, 6)
    }

    // MARK: - M4 · 进度总结提示词

    func testProgressSummaryPromptSkipsSensitiveAndGroupsByAppAndKind() {
        let clips = [
            clip("1", error, app: "Xcode"), clip("2", error, app: "Xcode"),
            clip("3", "https://example.com/pr/1", app: "Safari", kind: "LINK", url: "https://example.com/pr/1"),
            clip("4", secret, sensitive: true), clip("5", "token: " + "abcd" + "1234" + "efgh"), clip("6", "   ")
        ]
        let result = ClipInsightsEngine.buildProgressSummaryPrompt(clips: clips, windowTitle: "今天")
        XCTAssertEqual(result.skippedSensitive, 2, "预检标记与密钥形态的条目都要跳过")
        for expected in ["【时间窗】今天", "### Xcode · 报错日志（2 条）", "1. HTTP 500 Internal Server Error（×2）", "### Safari · 链接（1 条）",
                         "### 本周进展", "### 关键决策", "### 遗留风险", "### 下一步计划"] {
            XCTAssertTrue(result.prompt.contains(expected), expected)
        }
        XCTAssertFalse(result.prompt.contains("p1234567890") || result.prompt.contains("abcd1234efgh"), "密钥原文不得进入提示词")
        XCTAssertEqual(ClipInsightsEngine.buildProgressSummaryPrompt(clips: [], windowTitle: "今天").skippedSensitive, 0)
        XCTAssertEqual(InsightTimeWindow.allCases.map(\.title), ["最近 2 小时", "今天", "最近 3 天", "最近 7 天", "当前选中"])
    }

    // MARK: - M5 · 离线习惯洞察

    func testAnalyzeHabitsCountsAppsRepeatsErrorsAndSuggests() {
        let link = "https://example.com"
        let report = ClipInsightsEngine.analyzeHabits(clips: [
            clip("1", error), clip("2", error), clip("3", error),
            clip("4", "git status"), clip("5", "git status"),
            clip("6", link, app: "Safari", kind: "LINK", url: link), clip("7", link, app: "Safari", kind: "LINK", url: link),
            clip("8", secret, app: "Terminal", sensitive: true), clip("9", "   ")
        ])
        XCTAssertEqual(report.totalClips, 8, "忽略空串；敏感条目计入总数但不参与统计")
        XCTAssertEqual(report.sensitiveCount, 1)
        XCTAssertEqual(report.topApps.map { "\($0.name)×\($0.count)" }, ["Cursor×5", "Safari×2"])
        XCTAssertEqual(report.topKinds.first?.kind, "报错日志")
        XCTAssertEqual(report.errorCount, 3)
        XCTAssertEqual(report.repeatedSnippets.map { "\($0.preview)×\($0.count)" }, ["\(error)×3", "git status×2", "\(link)×2"])
        XCTAssertEqual(report.suggestedPrompts, ["把「\(error)」沉淀为快捷提示词（已复制 3 次）", "把「git status」沉淀为快捷提示词（已复制 2 次）"], "链接不沉淀为提示词")
        XCTAssertEqual(report.suggestedRuleHints.count, 3)
        for keyword in ["漏斗规则", "应用规则", "脱敏"] {
            XCTAssertTrue(report.suggestedRuleHints.contains { $0.contains(keyword) }, keyword)
        }
    }
}
