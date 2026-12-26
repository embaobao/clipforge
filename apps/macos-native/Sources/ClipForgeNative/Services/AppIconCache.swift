import AppKit

/// 应用图标内存缓存：按应用名缓存 18×18pt（2x 像素）图标。
/// 查找顺序：运行中应用 → `urlForApplication(withBundleIdentifier:)` → 常见安装目录 → SF Symbol 兜底；
/// `NSCache` 本身线程安全，命中直接返回，未命中只解析一次。
final class AppIconCache: @unchecked Sendable {
    static let shared = AppIconCache()

    private let cache = NSCache<NSString, NSImage>()
    private let lock = NSLock()
    /// 串行解析队列：图标解析（运行中应用遍历 / 目录探测 / 重绘）全部离主线程。
    private let resolveQueue = DispatchQueue(label: "dev.clipforge.native.appicon", qos: .userInitiated)
    private let iconSize: CGFloat = 18

    init() {
        cache.countLimit = 256
    }

    /// 获取应用图标；未知应用安全返回 SF Symbol 兜底并写入缓存。
    func icon(for appName: String) -> NSImage {
        let key = Self.cacheKey(appName) as NSString
        if let cached = cache.object(forKey: key) { return cached }
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache.object(forKey: key) { return cached }
        let image = Self.loadIcon(for: appName, size: iconSize)
        cache.setObject(image, forKey: key)
        return image
    }

    /// 异步获取应用图标：内存命中直接返回；未命中在 `.userInitiated` 后台队列解析并写回 `NSCache`，主线程零扫盘。
    /// 负结果（SF Symbol 兜底）同样入缓存，未知应用不会反复解析。
    func loadIconAsync(for appName: String) async -> NSImage {
        if let cached = cache.object(forKey: Self.cacheKey(appName) as NSString) { return cached }
        return await withCheckedContinuation { continuation in
            resolveQueue.async { continuation.resume(returning: self.icon(for: appName)) }
        }
    }

    /// 仅查询缓存（不触发解析）：列表行首帧快速路径，也供测试与轻量校验使用。
    func cachedIcon(for appName: String) -> NSImage? {
        cache.object(forKey: Self.cacheKey(appName) as NSString)
    }

    /// 清空缓存（测试或图标刷新时使用）。
    func clear() {
        cache.removeAllObjects()
    }

    private static func cacheKey(_ appName: String) -> String {
        appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func loadIcon(for appName: String, size: CGFloat) -> NSImage {
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            if let running = NSWorkspace.shared.runningApplications.first(where: {
                $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
            }), let icon = running.icon {
                return render(icon, size: size)
            }
            if let path = applicationPath(for: name), FileManager.default.fileExists(atPath: path) {
                return render(NSWorkspace.shared.icon(forFile: path), size: size)
            }
        }
        return fallbackIcon(for: name, size: size)
    }

    private static func applicationPath(for name: String) -> String? {
        let appName = name.hasSuffix(".app") ? name : "\(name).app"
        if let bundleID = knownBundleIDs[name.lowercased()],
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
           FileManager.default.fileExists(atPath: url.path) {
            return url.path
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Applications/\(appName)",
            "/System/Applications/\(appName)",
            "/System/Applications/Utilities/\(appName)",
            "/Applications/Utilities/\(appName)",
            "\(home)/Applications/\(appName)"
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// 常见应用名 → Bundle ID 映射：优先用非弃用 API 精确解析，目录匹配作为兜底。
    private static let knownBundleIDs: [String: String] = [
        "safari": "com.apple.Safari",
        "finder": "com.apple.finder",
        "notes": "com.apple.Notes",
        "reminders": "com.apple.reminders",
        "提醒事项": "com.apple.reminders",
        "messages": "com.apple.MobileSMS",
        "mail": "com.apple.mail",
        "terminal": "com.apple.Terminal",
        "calendar": "com.apple.iCal",
        "system settings": "com.apple.systempreferences",
        "系统设置": "com.apple.systempreferences",
        "visual studio code": "com.microsoft.VSCode",
        "code": "com.microsoft.VSCode",
        "cursor": "com.todesktop.230313mzl4w4u92",
        "google chrome": "com.google.Chrome",
        "chrome": "com.google.Chrome",
        "slack": "com.tinyspeck.slackmacgap",
        "wechat": "com.tencent.xinWeChat",
        "微信": "com.tencent.xinWeChat",
        "keychain access": "com.apple.keychainaccess",
        "bitwarden": "com.bitwarden.desktop",
        "keepassxc": "org.keepassxc.keepassxc"
    ]

    private static func fallbackIcon(for name: String, size: CGFloat) -> NSImage {
        let clipboardNames: Set<String> = ["", "剪贴板", "clipboard"]
        let symbolName = clipboardNames.contains(name.lowercased()) ? "doc.on.clipboard" : "app"
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: name.isEmpty ? "应用" : name)?
            .withSymbolConfiguration(config) else {
            return NSImage(size: NSSize(width: size, height: size))
        }
        return render(symbol, size: size, templateTint: NSColor.secondaryLabelColor)
    }

    /// 以 2x 位图重绘到固定逻辑尺寸，保证 Retina 下 18pt 图标清晰不发虚。
    static func render(_ source: NSImage, size: CGFloat, templateTint: NSColor? = nil) -> NSImage {
        let pixels = max(1, Int((size * 2).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return source }
        rep.size = NSSize(width: size, height: size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let rect = NSRect(x: 0, y: 0, width: size, height: size)
        source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        if let tint = templateTint {
            NSGraphicsContext.current?.compositingOperation = .sourceAtop
            tint.setFill()
            NSBezierPath(rect: rect).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: size, height: size))
        image.addRepresentation(rep)
        return image
    }
}
