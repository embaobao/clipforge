import AppKit
import ImageIO
import UniformTypeIdentifiers

/// 条目缩略图与文件图标的内存缓存（`NSCache` LRU）：磁盘解码、降采样、`NSWorkspace` 图标解析与存在性探测
/// 全部在后台队列完成，主线程只读视图 `@State`，滚动列表绝不因 I/O 卡顿。
final class ClipThumbnailCache: @unchecked Sendable {
    /// 全局共享实例。
    static let shared = ClipThumbnailCache()

    /// 图片元信息：像素尺寸与文件字节数。
    struct ImageMetadata: Equatable, Sendable {
        let width: Int
        let height: Int
        let bytes: Int
    }

    private let images = NSCache<NSString, NSImage>()
    private let queue = DispatchQueue(label: "dev.clipforge.native.thumbnails", qos: .userInitiated)

    init() {
        images.countLimit = 512
    }

    /// 异步取图片缩略图：按逻辑点数 `pointSize` 生成 2x 位图；小尺寸优先解码 240px 缩略图文件，避免解码原图。
    func thumbnail(path: String, pointSize: CGFloat) async -> NSImage? {
        let pixels = Self.pixels(for: pointSize)
        return await load(key: "thumb|\(pixels)|\(path)") {
            Self.decodeThumbnail(path: path, maxPixel: pixels)
        }
    }

    /// 异步取文件 / 文件夹真实图标（`NSWorkspace.icon(forFile:)`）；已移动的文件按扩展名回退到系统类型图标。
    func fileIcon(path: String, pointSize: CGFloat = 18) async -> NSImage? {
        let pixels = Self.pixels(for: pointSize)
        return await load(key: "icon|\(pixels)|\(path)") {
            AppIconCache.render(Self.resolveFileIcon(path: path), size: pointSize)
        }
    }

    /// 图片元信息：仅读文件头与文件属性，不解码位图。
    func imageMetadata(path: String) async -> ImageMetadata? {
        await offMain { Self.readMetadata(path: path) }
    }

    /// 后台统计仍存在的文件数量（存在性探测不阻塞主线程）。
    func existingCount(_ paths: [String]) async -> Int {
        await offMain { paths.filter { FileManager.default.fileExists(atPath: $0) }.count }
    }

    // MARK: - 内部实现

    private static func pixels(for pointSize: CGFloat) -> Int {
        max(1, Int((pointSize * 2).rounded()))
    }

    /// 内存命中直接返回；未命中在后台队列解码一次并写入缓存。
    private func load(key: String, _ work: @escaping () -> NSImage?) async -> NSImage? {
        let cacheKey = key as NSString
        if let hit = images.object(forKey: cacheKey) { return hit }
        let image = await offMain(work)
        if let image {
            images.setObject(image, forKey: cacheKey, cost: Self.cost(of: image))
        }
        return image
    }

    private func offMain<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    private static func cost(of image: NSImage) -> Int {
        image.representations.map { max($0.pixelsWide, 1) * max($0.pixelsHigh, 1) * 4 }.max() ?? 1
    }

    /// ImageIO 降采样解码（不整图解码）；SVG / PDF 等 ImageIO 不支持的格式交给 `NSImage` 栅格化。
    private static func decodeThumbnail(path: String, maxPixel: Int) -> NSImage? {
        let source = ClipMediaStore.displayImagePath(for: path, maxPixel: maxPixel)
        if let imageSource = CGImageSourceCreateWithURL(URL(fileURLWithPath: source) as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) {
                return NSImage(
                    cgImage: cgImage,
                    size: NSSize(width: CGFloat(cgImage.width) / 2, height: CGFloat(cgImage.height) / 2)
                )
            }
        }
        guard let image = NSImage(contentsOfFile: source) else { return nil }
        return AppIconCache.render(image, size: CGFloat(maxPixel) / 2)
    }

    /// 文件图标：存在的文件 / 文件夹取真实图标；已移动的按扩展名取系统类型图标，未知类型回退通用文档符号。
    private static func resolveFileIcon(path: String) -> NSImage {
        if FileManager.default.fileExists(atPath: path) {
            return NSWorkspace.shared.icon(forFile: path)
        }
        if let type = UTType(filenameExtension: (path as NSString).pathExtension) {
            return NSWorkspace.shared.icon(for: type)
        }
        return NSImage(systemSymbolName: "doc", accessibilityDescription: "文件")
            ?? NSWorkspace.shared.icon(for: .data)
    }

    private static func readMetadata(path: String) -> ImageMetadata? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int ?? 0
        return ImageMetadata(width: width, height: height, bytes: bytes)
    }
}
