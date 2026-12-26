import AppKit

/// 打开目标的适用范围。
enum OpenTargetScope: String, Codable, CaseIterable, Sendable {
    case file
    case folder
    case url
    case any

    /// 设置页与菜单展示名。
    var title: String { [.file: "文件", .folder: "文件夹", .url: "链接", .any: "通用"][self] ?? "" }
}

/// 可打开对象：链接或本地路径（文件 / 文件夹）。
enum OpenSubject: Equatable, Sendable {
    case url(URL)
    case path(String)

    /// 主体对应的适用范围（路径按真实类型区分文件夹 / 文件）。
    var scope: OpenTargetScope {
        switch self {
        case .url: return .url
        case .path(let path):
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: (path as NSString).expandingTildeInPath, isDirectory: &isDirectory)
            return exists && isDirectory.boolValue ? .folder : .file
        }
    }
}

/// 「打开方式与应用」配置项：预置应用与自定义 `.app`，参数模板支持 `{path}` / `{dir}` / `{url}` 占位符。
struct OpenTargetApp: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var name: String
    /// 应用 `.app` 路径；「系统默认」为空（走 NSWorkspace 默认打开）。
    var appPath: String
    /// 参数模板（每个元素一个参数；设置页按空格分隔编辑）。
    var argsTemplate: [String]
    var scopes: [OpenTargetScope]
    var enabled: Bool
    var isBuiltin: Bool
    /// 预置应用的 bundle id（显式路径不存在时按 bundle id 兜底查找）；自定义应用为 nil。
    var bundleID: String? = nil

    static let systemDefaultID = "system"
    static let finderID = "finder"

    var isSystemDefault: Bool { id == Self.systemDefaultID }
    var isFinder: Bool { id == Self.finderID }

    /// 是否适用于某范围（`.any` 全部适用）。
    func supports(_ scope: OpenTargetScope) -> Bool { scopes.contains(.any) || scopes.contains(scope) }

    /// 空格分隔的参数模板字符串 → 参数数组（连续空白视为一个分隔）。
    static func parseArgs(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// 预置列表：系统默认 / Finder / VS Code / Cursor / iTerm2 / Terminal。
    static let builtins: [OpenTargetApp] = [
        OpenTargetApp(id: systemDefaultID, name: "系统默认", appPath: "", argsTemplate: [], scopes: [.file, .folder, .url], enabled: true, isBuiltin: true),
        OpenTargetApp(id: finderID, name: "Finder", appPath: "/System/Library/CoreServices/Finder.app", argsTemplate: ["{path}"], scopes: [.file, .folder], enabled: true, isBuiltin: true, bundleID: "com.apple.finder"),
        OpenTargetApp(id: "vscode", name: "VS Code", appPath: "/Applications/Visual Studio Code.app", argsTemplate: ["{path}"], scopes: [.file, .folder], enabled: true, isBuiltin: true, bundleID: "com.microsoft.VSCode"),
        OpenTargetApp(id: "cursor", name: "Cursor", appPath: "/Applications/Cursor.app", argsTemplate: ["{path}"], scopes: [.file, .folder], enabled: true, isBuiltin: true, bundleID: "com.todesktop.230313mzl4w4u92"),
        OpenTargetApp(id: "iterm", name: "iTerm2", appPath: "/Applications/iTerm.app", argsTemplate: ["{dir}"], scopes: [.file, .folder], enabled: true, isBuiltin: true, bundleID: "com.googlecode.iterm2"),
        OpenTargetApp(id: "terminal", name: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", argsTemplate: ["{dir}"], scopes: [.file, .folder], enabled: true, isBuiltin: true, bundleID: "com.apple.Terminal")
    ]
}

/// 打开目标持久化（`cf.openTargets`）：预置项与自定义项合并保存，加载时自动补齐缺失的预置项并保留用户的启停状态。
final class OpenTargetStore: ObservableObject {
    static let shared = OpenTargetStore()
    static let defaultsKey = "cf.openTargets"

    @Published private(set) var targets: [OpenTargetApp] = OpenTargetApp.builtins
    /// 已安装目标 id 集合（启动 / 配置变化 / 设置页出现时刷新），菜单与设置页状态灯共用。
    @Published private(set) var installedIDs: Set<String> = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey), let stored = try? JSONDecoder().decode([OpenTargetApp].self, from: data) {
            let customs = stored.filter { !$0.isBuiltin }
            targets = OpenTargetApp.builtins.map { builtin in stored.first { $0.id == builtin.id } ?? builtin } + customs
        }
        refreshInstallation()
    }

    /// 某范围下已启用的目标（供「打开方式」下拉）；`includingDefault` 为 false 时排除「系统默认」（由主按钮承担）。
    func menuTargets(for scope: OpenTargetScope, includingDefault: Bool) -> [OpenTargetApp] {
        targets.filter { $0.enabled && $0.supports(scope) && (includingDefault || !$0.isSystemDefault) && installedIDs.contains($0.id) }
    }

    /// 新增或更新目标并持久化。
    func upsert(_ target: OpenTargetApp) {
        if let index = targets.firstIndex(where: { $0.id == target.id }) { targets[index] = target } else { targets.append(target) }
        save()
    }

    /// 启停目标并持久化。
    func setEnabled(_ enabled: Bool, id: String) {
        guard let index = targets.firstIndex(where: { $0.id == id }) else { return }
        targets[index].enabled = enabled
        save()
    }

    /// 删除自定义目标（预置项受保护，不可删除）。
    func remove(id: String) {
        targets.removeAll { $0.id == id && !$0.isBuiltin }
        save()
    }

    /// 重新探测各目标的安装状态（「系统默认」始终可用）。
    func refreshInstallation() {
        installedIDs = Set(targets.filter { $0.isSystemDefault || OpenTargets.installedAppURL(for: $0) != nil }.map(\.id))
    }

    private func save() {
        if let data = try? JSONEncoder().encode(targets) { defaults.set(data, forKey: Self.defaultsKey) }
        refreshInstallation()
    }
}

/// 通用「打开方式」服务：参数模板展开、安装探测与安全启动（LaunchServices，不经 shell、无注入风险）。
enum OpenTargets {
    /// 解析条目的可打开对象：附件路径 → 正文中的本地路径（`~/…` / 绝对路径形态）→ 链接（元数据或正文首个 http(s)）。
    static func subject(for clip: ClipItem) -> OpenSubject? {
        if let path = clip.filePaths.first ?? clip.imageFile { return .path(path) }
        if let local = ClipAttachments.localPath(in: clip.content, mustExist: false) { return .path(local) }
        if let link = clip.url ?? AppModel.firstURL(in: clip.content), let url = URL(string: link) { return .url(url) }
        return nil
    }

    /// 主按钮文案：链接「在浏览器打开 ⌘O」，文件 / 文件夹「打开 ⌘O」。
    static func defaultActionTitle(for subject: OpenSubject) -> String {
        subject.scope == .url ? "在浏览器打开 ⌘O" : "打开 ⌘O"
    }
    /// 占位符展开：`{path}` / `{dir}` / `{url}`；路径兼容 `~` 展开；缺失值的占位符参数整体丢弃。
    static func expandArgs(target: OpenTargetApp, path: String?, dir: String?, url: String?) -> [String] {
        target.argsTemplate.compactMap { expand($0, path: path, dir: dir, url: url) }
    }
    /// 单个参数模板展开；含占位符但对应值缺失时返回 nil。
    private static func expand(_ template: String, path: String?, dir: String?, url: String?) -> String? {
        var out = template
        for (token, value) in [("{path}", path), ("{dir}", dir), ("{url}", url)] {
            guard out.contains(token) else { continue }
            guard let value else { return nil }
            // 仅 `~` 开头的值做家目录展开（expandingTildeInPath 会把 URL 的 `//` 压成 `/`，不能对链接用）
            out = out.replacingOccurrences(of: token, with: value.hasPrefix("~") ? (value as NSString).expandingTildeInPath : value)
        }
        return out
    }

    /// 目标应用的实际安装地址：显式 `.app` 路径存在 → 该路径；否则按 bundle id 查找；都没有 → nil（未安装）。
    static func installedAppURL(for target: OpenTargetApp) -> URL? {
        if !target.appPath.isEmpty, FileManager.default.fileExists(atPath: target.appPath) { return URL(fileURLWithPath: target.appPath) }
        if let bundleID = target.bundleID { return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
        return nil
    }

    /// 系统默认打开：链接 → 默认浏览器；文件 / 文件夹 → 默认应用。返回失败原因（nil 为成功）。
    @discardableResult
    static func openDefault(_ subject: OpenSubject) -> String? {
        switch subject {
        case .url(let url): return NSWorkspace.shared.open(url) ? nil : "无法打开链接"
        case .path(let path):
            guard let url = existingURL(path) else { return "文件不存在或已移动" }
            return NSWorkspace.shared.open(url) ? nil : "无法用默认应用打开"
        }
    }
    /// 按目标分发：系统默认 / 特定应用。返回失败原因（nil 为成功）。
    @discardableResult
    static func open(_ subject: OpenSubject, with target: OpenTargetApp) -> String? {
        switch subject {
        case .url(let url): return open(url: url, target: target)
        case .path(let path): return open(path: path, target: target)
        }
    }
    /// 用目标应用打开链接。
    @discardableResult
    static func open(url: URL, target: OpenTargetApp) -> String? {
        if target.isSystemDefault { return openDefault(.url(url)) }
        return launch(target, path: nil, dir: nil, url: url.absoluteString)
    }
    /// 用目标应用打开本地路径：系统默认 → 默认应用；Finder → 文件定位 / 打开文件夹；其它 → 展开参数模板后启动。
    @discardableResult
    static func open(path: String, target: OpenTargetApp) -> String? {
        if target.isSystemDefault { return openDefault(.path(path)) }
        guard let url = existingURL(path) else { return "文件不存在或已移动" }
        if target.isFinder {
            if url.hasDirectoryPath { NSWorkspace.shared.open(url) } else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            return nil
        }
        let dir = url.hasDirectoryPath ? url.path : url.deletingLastPathComponent().path
        return launch(target, path: url.path, dir: dir, url: nil)
    }
    /// `~` 展开后真实存在的路径 → 文件 URL（目录保留尾斜杠以便 `hasDirectoryPath` 判型）。
    private static func existingURL(_ raw: String) -> URL? {
        let path = (raw as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        return isDirectory.boolValue ? URL(fileURLWithPath: path, isDirectory: true) : URL(fileURLWithPath: path)
    }

    /// 启动目标应用：来自占位符的参数作为文件 / 链接交给 LaunchServices（应用已运行时也能收到），其余原样作为启动参数。
    private static func launch(_ target: OpenTargetApp, path: String?, dir: String?, url: String?) -> String? {
        guard let app = installedAppURL(for: target) else { return "未安装 \(target.name)" }
        var urls: [URL] = []
        var arguments: [String] = []
        for template in target.argsTemplate {
            guard let arg = expand(template, path: path, dir: dir, url: url) else { continue }
            if template.contains("{url}") { if let parsed = URL(string: arg) { urls.append(parsed) } }
            else if template.contains("{path}") || template.contains("{dir}") { urls.append(URL(fileURLWithPath: arg)) }
            else { arguments.append(arg) }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        if !urls.isEmpty { NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration, completionHandler: nil) }
        else { NSWorkspace.shared.openApplication(at: app, configuration: configuration, completionHandler: nil) }
        return nil
    }
}
