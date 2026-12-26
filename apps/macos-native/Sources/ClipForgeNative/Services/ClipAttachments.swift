import Foundation
import UniformTypeIdentifiers

/// 条目附件解析（纯函数，便于单测）：
/// - 文件条目：优先用核心保存的 `filePaths`；老库迁移条目缺失时，正文每一行都是「已存在的绝对路径」才自动识别；
/// - 图片条目：兼容原生媒体目录，并对老库 `~/Library/Application Support/ClipForge/resources/` 做**只读**回退，绝不写入 / 删除。
enum ClipAttachments {
    /// 单张图片文件扩展名：Finder 复制的图片文件没有位图数据时，按文件路径按需生成缩略图。
    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff", "avif", "svg"
    ]

    /// 老库附件目录：仅用于只读回退展示，严禁任何写入。
    static var legacyResourcesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClipForge/resources", isDirectory: true)
    }

    /// 默认存在性探测（单测可注入，避免依赖真实磁盘）。
    static func fileExists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    /// 是否图片文件（按扩展名）。
    static func isImagePath(_ path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// 正文中的首个本地路径：整行（含空白时优先首个空白分隔的词；带引号取引号内）为 `~/…` / `/…` 形态，去掉引号与尾随标点后展开 `~`。
    /// `mustExist` 为 true 时仅真实存在才返回（智能识别用）；false 时按形态返回，供「打开」明确提示「文件不存在或已移动」。
    static func localPath(
        in content: String,
        mustExist: Bool = true,
        fileExists: (String) -> Bool = ClipAttachments.fileExists
    ) -> String? {
        let line = content.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        var candidates = [line]
        if let quote = line.first, "\"'`".contains(quote), let end = line.dropFirst().firstIndex(of: quote) {
            candidates = [String(line[line.index(after: line.startIndex)..<end])]
        } else if let space = line.firstIndex(where: \.isWhitespace) {
            candidates = [String(line[..<space]), line]
        }
        for candidate in candidates {
            var text = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
            while let last = text.last, ".,:;，。：；".contains(last) { text.removeLast() }
            guard text.count > 1, text.hasPrefix("~") || (text.hasPrefix("/") && !text.hasPrefix("//")) else { continue }
            let path = (text as NSString).expandingTildeInPath
            if !mustExist || fileExists(path) { return path }
        }
        return nil
    }

    /// 本地路径的友好类型名：文件夹 → 「文件夹」；文件 → 按扩展名的 UTType 本地化描述（未知扩展名 → 「文件」）。
    static func typeDescription(forPath path: String) -> String {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { return "文件夹" }
        return UTType(filenameExtension: (path as NSString).pathExtension)?.localizedDescription ?? "文件"
    }

    /// 条目的首个本地路径：文件附件 → 图片文件 → 正文中的本地路径（真实存在）。
    static func primaryPath(for clip: ClipItem, fileExists: (String) -> Bool = ClipAttachments.fileExists) -> String? {
        clip.filePaths.first ?? clip.imageFile ?? localPath(in: clip.content, fileExists: fileExists)
    }

    /// 解析文件条目的完整绝对路径：核心已存 `filePaths` 时直接采用（含已移动项，保证列表如实展示）；
    /// 否则仅当类型为 FILE 且正文每个非空行都是已存在的绝对路径（老库迁移的文件条目形态）才自动识别。
    static func resolveFilePaths(
        stored: [String],
        content: String,
        kind: String,
        fileExists: (String) -> Bool = ClipAttachments.fileExists
    ) -> [String] {
        let saved = stored.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !saved.isEmpty { return saved }
        guard kind.uppercased() == "FILE" else { return [] }
        let lines = content.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty, lines.allSatisfy({ $0.hasPrefix("/") && fileExists($0) }) else { return [] }
        return lines
    }

    /// 解析图片附件的可读路径：绝对路径存在即用；老库原图已清理时只读回退到老库 `thumbnails/` 缩略图；
    /// 相对路径按老库 `resources/` 解析。任何分支都不写入老库。
    static func resolveImageFile(
        _ raw: String?,
        legacyResources: URL = ClipAttachments.legacyResourcesDirectory,
        fileExists: (String) -> Bool = ClipAttachments.fileExists
    ) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let path = trimmed.hasPrefix("~") ? (trimmed as NSString).expandingTildeInPath : trimmed
        if path.hasPrefix("/") {
            if fileExists(path) { return path }
            return legacyThumbnail(forOrigin: path, fileExists: fileExists)
        }
        let resolved = legacyResources.appendingPathComponent(path).standardizedFileURL.path
        return fileExists(resolved) ? resolved : nil
    }

    /// 老库缩略图只读回退：`clipboard-images/origin/<xx>/<hash>.png` → 同级的 `thumbnails/<xx>/<hash>.png`。
    static func legacyThumbnail(
        forOrigin path: String,
        fileExists: (String) -> Bool = ClipAttachments.fileExists
    ) -> String? {
        let marker = "/clipboard-images/origin/"
        guard let range = path.range(of: marker) else { return nil }
        let thumbnail = path.replacingCharacters(in: range, with: "/clipboard-images/thumbnails/")
        return fileExists(thumbnail) ? thumbnail : nil
    }

    /// 文件条目中仅有的那张图片文件（存在才返回），供列表 / 详情按需生成缩略图。
    static func singleImagePath(
        _ paths: [String],
        fileExists: (String) -> Bool = ClipAttachments.fileExists
    ) -> String? {
        guard let only = paths.first, paths.count == 1, isImagePath(only), fileExists(only) else { return nil }
        return only
    }

    /// 文件存在性统计：`(existing, moved)`。
    static func existence(
        of paths: [String],
        fileExists: (String) -> Bool = ClipAttachments.fileExists
    ) -> (existing: Int, moved: Int) {
        let existing = paths.filter(fileExists).count
        return (existing, paths.count - existing)
    }

    /// 仍存在的文件 URL（回贴真文件时过滤已移动项，避免目标应用粘贴失败）。
    static func existingURLs(
        _ paths: [String],
        fileExists: (String) -> Bool = ClipAttachments.fileExists
    ) -> [URL] {
        paths.filter(fileExists).map { URL(fileURLWithPath: $0) }
    }

    /// 易读文件标题：单文件 / 文件夹显示名称，多文件显示「首文件名 等 N 个文件」。
    static func fileTitle(_ paths: [String]) -> String {
        guard let first = paths.first else { return "" }
        let name = (first as NSString).lastPathComponent
        return paths.count == 1 ? name : "\(name) 等 \(paths.count) 个文件"
    }

    /// 图片条目标题：去掉为防内容去重吞掉而附加的哈希后缀（「图片 1024×768 · 1a2b3c4d」→「图片 1024×768」）。
    static func imageTitle(_ content: String) -> String {
        content.components(separatedBy: " · ").first ?? content
    }

    /// 条目标题：文件 → 文件名 / 「首文件名 等 N 个文件」；图片 → 「图片 W×H」；其余取核心标题或正文首行。
    static func displayTitle(stored title: String, content: String, filePaths: [String], imageFile: String?) -> String {
        if !filePaths.isEmpty { return fileTitle(filePaths) }
        if imageFile != nil, content.hasPrefix("图片 ") { return imageTitle(content) }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? ClipStyle.firstLine(content) : trimmed
    }

    /// 路径缩写：家目录替换为 `~`（列表副行 / 详情用）。
    static func abbreviatedPath(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return standardized.hasPrefix(home + "/") ? "~" + String(standardized.dropFirst(home.count)) : standardized
    }

    /// 列表副行文案：单文件显示父目录（已移动时直接提示）；多文件显示「N 个文件」，部分缺失时追加已移动数。
    static func fileSummary(paths: [String], existing: Int) -> String {
        if paths.count == 1 {
            return existing == 1
                ? abbreviatedPath((paths[0] as NSString).deletingLastPathComponent)
                : "已移动"
        }
        let moved = paths.count - existing
        return moved > 0 ? "\(paths.count) 个文件 · \(moved) 个已移动" : "\(paths.count) 个文件"
    }
}
