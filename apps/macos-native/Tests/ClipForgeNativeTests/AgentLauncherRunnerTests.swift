import XCTest
@testable import ClipForgeNative

/// M3 · Agent 会话直达接线单测：启动上下文的 GitHub 分析提示词、本地目录取值、敏感脱敏与普通文本填充。
final class AgentLauncherRunnerTests: XCTestCase {
    private let secret = "sk-" + "p1234567890" + "cdef"

    private func clip(_ id: String, _ content: String, kind: String = "TEXT", sensitive: Bool = false, url: String? = nil, filePaths: [String] = []) -> ClipItem {
        ClipItem(id: id, kind: kind, groupID: nil, app: "Safari", time: "", isFavorite: false, title: "", content: content,
                 sense: nil, fields: [], diffAfter: "", isSensitive: sensitive, url: url, filePaths: filePaths)
    }

    private func context(_ clip: ClipItem) -> AgentLaunchContext { AgentLauncherRunner.buildLaunchContext(for: clip) }

    /// 自定义占位符模板（空目标 = 系统默认）。
    private func spec(_ template: [String]) -> AgentLauncherSpec {
        AgentLauncherSpec(id: "t", name: "t", systemImage: "t", appPathOrBundleID: "", argumentTemplate: template, description: "", supportsGitHubOnly: false)
    }

    // MARK: - GitHub 链接 → 结构化分析提示词

    func testGitHubLinkBuildsStructuredAnalysisPromptAndRepoPlaceholders() {
        let link = "https://github.com/openai/codex/pull/9?access_token=" + secret + "#discussion_r1"
        let context = context(clip("1", "帮我看看这个 PR " + link, url: link))
        let ref = GitHubRepoRef.parse(link)!
        XCTAssertEqual(context.repo, ref)
        XCTAssertEqual(context.url, link, "{url} 保留完整链接交给浏览器")
        XCTAssertEqual(context.prompt, AgentSessionLaunchers.buildGitHubAnalysisPrompt(for: ref, rawURL: "https://github.com/openai/codex/pull/9"))
        XCTAssertTrue(context.prompt?.contains("Pull Request #9 审查") ?? false, "PR 链接生成审查提示词")
        XCTAssertTrue(context.prompt?.contains("【地址】https://github.com/openai/codex/pull/9") ?? false, "仓库地址完整保留，不被兜底遮蔽抹成 ••••")
        XCTAssertTrue(context.prompt?.contains("git clone https://github.com/openai/codex.git") ?? false, "提示词含可直接执行的 clone 命令")
        XCTAssertFalse(context.prompt?.contains(secret) ?? true, "链接查询串里的 token 绝不进入提示词")
        XCTAssertEqual(
            AgentSessionLaunchers.expandArguments(spec(["{repo}", "{repo_url}", "{url}"]), context: context),
            ["openai/codex", "https://github.com/openai/codex.git", link], "{repo} / {repo_url} / {url} 逐项展开为独立参数"
        )
    }

    func testSSHRepoRefNormalizesBrowserURL() {
        let context = context(clip("2", "git@github.com:openai/codex.git"))
        XCTAssertEqual(context.repo?.slug, "openai/codex")
        XCTAssertEqual(context.repo?.kind, .repo)
        XCTAssertEqual(context.url, "https://github.com/openai/codex", "SSH 形态的 {url} 归一为仓库网页地址，可直接交给浏览器")
    }

    // MARK: - 本地文件 / 目录 → {dir}

    func testLocalPathFillsDirectoryAndFileUsesParent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cf-launcher-\(UUID().uuidString)").path
        let project = root + "/proj"
        let file = project + "/main.swift"
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        try "print(1)".write(toFile: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: root) }
        XCTAssertEqual(context(clip("3", "", filePaths: [file])).dir, project, "文件取父目录")
        XCTAssertEqual(context(clip("4", "", filePaths: [project])).dir, project, "目录取自身")
        XCTAssertEqual(context(clip("5", file)).dir, project, "正文中的本地路径同样识别")
        XCTAssertNil(context(clip("6", "/nonexistent/cf-dir-x")).dir, "不存在的路径不填 {dir}")
    }

    // MARK: - 敏感脱敏 / 普通文本

    func testSecretTokenIsMaskedBeforeBecomingPrompt() {
        let context = context(clip("7", "API_KEY=" + secret, sensitive: true))
        XCTAssertEqual(context.prompt, "API_KEY=sk-p••••cdef")
        XCTAssertFalse(context.prompt?.contains("p1234567890") ?? true, "提示词绝不泄露密钥明文")
        XCTAssertNil(context.repo)
        XCTAssertNil(context.url)
    }

    func testPlainTextFillsPromptVerbatimAsSingleArgument() {
        let text = "HTTP 500 Internal Server Error\n    at UserService.fetch (UserService.swift:42)"
        let context = context(clip("8", text))
        XCTAssertEqual(context.prompt, text, "普通多行文本原样填充 {prompt}")
        XCTAssertNil(context.repo)
        XCTAssertNil(context.url)
        XCTAssertNil(context.dir)
        XCTAssertEqual(AgentSessionLaunchers.expandArguments(spec(["{prompt}"]), context: context), [text], "多行提示词保持单个参数")
    }
}
