import AppKit
import Foundation
import os

/// 外部 Agent 会话启动结果：已拉起 / 已复制提示词并拉起（需用户 ⌘V 粘贴）/ 明确失败的中文原因；关联值即界面展示文案。
enum AgentLaunchResult: Equatable, Sendable {
    case launched(String)
    case copiedPromptFallback(String)
    case failed(String)

    /// 展示用状态文案。
    var message: String {
        switch self {
        case .launched(let text), .copiedPromptFallback(let text), .failed(let text): return text
        }
    }
}

/// M3 · 外部 Agent 会话直达接线：由条目构建启动上下文（纯函数），并经 LaunchServices 安全拉起——
/// 参数始终保持数组形态、零 shell 拼接、不阻塞主线程；提示词一律脱敏后先写入剪贴板，规避 CLI 参数长度与引号 / 元字符转义问题。
enum AgentLauncherRunner {
    private static let logger = Logger(subsystem: "dev.clipforge.native", category: "AgentLauncher")
    /// 终端类 CLI 宿主（iTerm2）缺失时回退的系统终端。
    private static let terminalBundleID = "com.apple.Terminal"

    /// 构建启动上下文：GitHub 引用 → 结构化分析提示词 + `{repo}` / `{repo_url}` / `{url}`（SSH 形态归一为仓库网页地址）；
    /// 本地文件 / 目录 → `{dir}`（文件取父目录）；其余 `{prompt}` 取脱敏后的正文。
    /// GitHub 提示词由校验过的 slug 与净化后的链接合成，不经 `maskEdges`——其对「长单词」的兜底遮蔽会把仓库地址抹成 `••••`。
    static func buildLaunchContext(for clip: ClipItem) -> AgentLaunchContext {
        let link = clip.url ?? AppModel.firstURL(in: clip.content) ?? clip.content
        var context = AgentLaunchContext()
        if let ref = GitHubRepoRef.parse(link) {
            context.repo = ref
            context.url = link.lowercased().hasPrefix("http") ? link : "https://github.com/\(ref.slug)"
            context.prompt = AgentSessionLaunchers.buildGitHubAnalysisPrompt(for: ref, rawURL: sanitized(link))
        } else {
            context.prompt = SmartActions.maskEdges(clip.content)
        }
        if let path = ClipAttachments.primaryPath(for: clip) { context.dir = directory(containing: path) }
        return context
    }

    /// 链接进入提示词前去掉查询串 / 锚点 / 用户信息（签名 token 常寄居于此）；非 http(s) 形态（如 SSH）原样返回。
    private static func sanitized(_ link: String) -> String {
        guard var parts = URLComponents(string: link), ["http", "https"].contains(parts.scheme?.lowercased() ?? "") else { return link }
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.string ?? link
    }

    /// 按启动器模板拉起目标，返回明确中文状态：
    /// - 系统默认（空目标）：`NSWorkspace.open(url)` 交给默认浏览器；
    /// - GUI 应用（Cursor / VS Code / Antigravity）：目录 / 链接以「打开」事件交给应用，已运行也能收到；
    /// - 带提示词的会话（Codex / Claude Code / Antigravity）：先把上下文中的提示词（正文分支已脱敏）经 `writePrompt` 写入剪贴板再拉起，
    ///   返回 `copiedPromptFallback` 提示 ⌘V 粘贴；终端类 CLI 宿主 iTerm2 缺失时回退 Terminal.app；
    /// - 未安装 / 无提示词 / 写入失败均返回 `failed`，绝不静默吞错。
    /// - Parameters:
    ///   - writePrompt: 写剪贴板并返回是否成功；由界面层注入（走 `copyToPasteboardMarked` 标记自身写回防自采），单测可替身。
    ///   - onFailure: LaunchServices 异步失败的回调（主线程）；缺省仅记日志。
    static func launch(
        _ spec: AgentLauncherSpec,
        for clip: ClipItem,
        writePrompt: (String) -> Bool,
        onFailure: ((String) -> Void)? = nil
    ) -> AgentLaunchResult {
        let context = buildLaunchContext(for: clip)
        if spec.appPathOrBundleID.isEmpty {
            guard let raw = context.url, let url = URL(string: raw) else { return .failed("当前条目没有可打开的链接") }
            return NSWorkspace.shared.open(url) ? .launched("已在默认浏览器打开") : .failed("无法用默认浏览器打开链接")
        }
        // 终端类 CLI 模板首元素为命令名（codex / claude）：宿主 iTerm2 未安装时回退 Terminal.app。
        let command = spec.argumentTemplate.first.flatMap { $0.contains("{") ? nil : $0 }
        let terminal = command == nil ? nil : NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminalBundleID)
        guard let app = appURL(for: spec) ?? terminal else { return .failed("未检测到 \(spec.name)，请确认已安装") }
        // 提示词直接取上下文（不再经 expandArguments 二次 maskEdges，避免仓库地址被兜底遮蔽）。
        let wantsPrompt = spec.argumentTemplate.contains { $0.contains("{prompt}") }
        if wantsPrompt, context.prompt?.isEmpty != false { return .failed("当前条目没有可用的提示词") }
        // 其余占位符逐项展开并分流：{dir} / {url} → 作为文件 / 链接交给应用；{repo} 等 → argv。
        var urls: [URL] = []
        var arguments: [String] = []
        var single = spec
        for template in spec.argumentTemplate where !template.contains("{prompt}") {
            single.argumentTemplate = [template]
            guard let arg = AgentSessionLaunchers.expandArguments(single, context: context).first else { continue }
            if template.contains("{dir}") { urls.append(URL(fileURLWithPath: arg)) }
            else if template.contains("{url}") { if let url = URL(string: arg) { urls.append(url) } }
            else { arguments.append(arg) }
        }
        if wantsPrompt {
            guard writePrompt(context.prompt ?? "") else { return .failed("提示词写入剪贴板失败，请重试") }
        }
        if let command {
            open(app, urls: [], arguments: [], spec: spec, onFailure: onFailure)
            let host = app.deletingPathExtension().lastPathComponent
            return wantsPrompt ? .copiedPromptFallback("已打开 \(host) 并复制提示词：输入 \(command) 后 ⌘V 粘贴") : .launched("已打开 \(host)")
        }
        open(app, urls: urls, arguments: arguments, spec: spec, onFailure: onFailure)
        return wantsPrompt ? .copiedPromptFallback("已拉起 \(spec.name) 并复制提示词，在会话输入框 ⌘V 粘贴")
            : .launched(urls.isEmpty ? "已拉起 \(spec.name)" : "已在 \(spec.name) 打开")
    }

    /// 目标应用地址：含 `/` 按 `.app` 路径探测，否则按 bundle id 查找；未安装返回 nil。
    private static func appURL(for spec: AgentLauncherSpec) -> URL? {
        let target = spec.appPathOrBundleID
        if target.contains("/") {
            let path = (target as NSString).expandingTildeInPath
            return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: target)
    }

    /// 路径可作为工作目录时的取值：目录取自身，文件取父目录；不存在返回 nil。
    private static func directory(containing raw: String) -> String? {
        let path = (raw as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        return isDirectory.boolValue ? path : (path as NSString).deletingLastPathComponent
    }

    /// 经 LaunchServices 拉起应用：有文件 / 链接时以「打开」事件交付，否则直接启动。
    /// 异步失败不阻塞主线程等待：记日志并回到主线程回调 `onFailure`，由界面报出中文原因。
    private static func open(_ app: URL, urls: [URL], arguments: [String], spec: AgentLauncherSpec, onFailure: ((String) -> Void)?) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        let completion: (NSRunningApplication?, Error?) -> Void = { _, error in
            guard let error else { return }
            let reason = "拉起\(spec.name)失败：\(error.localizedDescription)"
            logger.error("\(reason, privacy: .public)")
            DispatchQueue.main.async { onFailure?(reason) }
        }
        if urls.isEmpty {
            NSWorkspace.shared.openApplication(at: app, configuration: configuration, completionHandler: completion)
        } else {
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration, completionHandler: completion)
        }
    }
}
