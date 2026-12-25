import AppKit

/// 应用图标与菜单栏模板图标加载：优先 SPM 资源包，其次 Bundle.main / 源码目录 / 可执行文件旁兜底。
/// 访问 `Bundle.module` 前先确认资源包存在，避免裸二进制缺失资源包时触发 fatalError。
enum AppAssets {
    /// 加载新品牌 AppIcon.icns（石墨 + 暖金连续丝带 C）；缺失时返回 nil 由系统兜底。
    static func appIcon() -> NSImage? {
        guard let url = resourceURL(named: "AppIcon", ext: "icns"),
              let image = NSImage(contentsOf: url) else { return nil }
        return image
    }

    /// 加载菜单栏模板图标（18pt，自适应浅 / 深菜单栏）；缺失时回退系统剪贴板符号。
    static func menuBarImage() -> NSImage {
        if let url = resourceURL(named: "MenuBarTemplate", ext: "png"),
           let image = NSImage(contentsOf: url) {
            image.isTemplate = true
            image.size = NSSize(width: 18, height: 18)
            return image
        }
        let fallback = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "ClipForge")
            ?? NSImage(size: NSSize(width: 18, height: 18))
        fallback.isTemplate = true
        return fallback
    }

    /// 按候选顺序查找资源：SPM 资源包 → 主 Bundle → 源码目录 `Resources/` → 可执行文件同目录。
    static func resourceURL(named: String, ext: String) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if hasModuleResourceBundle {
            candidates.append(contentsOf: [
                Bundle.module.url(forResource: named, withExtension: ext),
                Bundle.module.url(forResource: named, withExtension: ext, subdirectory: "Resources")
            ].compactMap { $0 })
        }
        candidates.append(contentsOf: [
            Bundle.main.url(forResource: named, withExtension: ext),
            Bundle.main.url(forResource: named, withExtension: ext, subdirectory: "Resources")
        ].compactMap { $0 })
        // AppAssets.swift → Services → ClipForgeNative → Sources → macos-native
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(packageRoot.appendingPathComponent("Resources/\(named).\(ext)"))
        if let executableDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(executableDir.appendingPathComponent("Resources/\(named).\(ext)"))
            candidates.append(executableDir.appendingPathComponent("\(named).\(ext)"))
        }
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    /// 判断 SPM 生成的资源包是否真实存在（兼容 DEBUG 的 PACKAGE_RESOURCE_BUNDLE_PATH 覆盖）。
    private static var hasModuleResourceBundle: Bool {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["PACKAGE_RESOURCE_BUNDLE_PATH"],
           fm.fileExists(atPath: override) {
            return true
        }
        let name = "ClipForgeNative_ClipForgeNative.bundle"
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent(name),
            Bundle.main.bundleURL.appendingPathComponent(name)
        ].compactMap { $0 }
        return candidates.contains { fm.fileExists(atPath: $0.path) }
    }
}
