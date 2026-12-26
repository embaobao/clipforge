import AppKit
import CryptoKit
import ImageIO

/// 剪贴板图片媒体存储：落盘到 `ClipForgeNative/media/<hash>.png` 并生成 240px 缩略图。
/// 只写入原生数据目录；老库 `~/Library/Application Support/ClipForge/resources/` 仅由 `ClipAttachments` 只读回退，绝不写入。
enum ClipMediaStore {
    /// 已落盘图片：原图 / 缩略图路径、像素尺寸与内容哈希前缀。
    struct Saved: Equatable, Sendable {
        let file: String
        let thumbnail: String
        let width: Int
        let height: Int
        /// PNG 内容 SHA-256 前 8 位。
        let hashPrefix: String

        /// 入库正文「图片 W×H · 哈希前缀」：非空且逐图唯一，避免同尺寸的不同图片被核心按正文哈希去重吞掉。
        var content: String { "图片 \(width)×\(height) · \(hashPrefix)" }
    }

    /// 原生数据根目录：默认 `~/Library/Application Support/ClipForgeNative`；单测注入临时目录，保证绝不污染真实数据目录。
    static var rootDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ClipForgeNative", isDirectory: true)

    /// 媒体目录（与生产版 `ClipForge` 严格隔离）。
    static var mediaDirectory: URL {
        rootDirectory.appendingPathComponent("media", isDirectory: true)
    }

    /// 缩略图最大边长（像素）。
    static let thumbnailMaxPixel = 240

    /// 保存 PNG / TIFF 数据为原图与 240px 缩略图；解码失败返回 nil。
    static func saveImage(data: Data) -> Saved? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return saveImage(cgImage: cgImage)
    }

    /// 保存 CGImage 为 PNG 与 240px 缩略图，返回落盘信息；同内容哈希复用同一文件。
    static func saveImage(cgImage: CGImage) -> Saved? {
        guard let png = pngData(cgImage) else { return nil }
        let hash = String(sha256Hex(png).prefix(32))
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
            let fileURL = mediaDirectory.appendingPathComponent("\(hash).png")
            let thumbURL = mediaDirectory.appendingPathComponent("\(hash)_thumb.png")
            try png.write(to: fileURL, options: .atomic)
            if let thumb = thumbnailData(sourceData: png, maxPixel: thumbnailMaxPixel) {
                try? thumb.write(to: thumbURL, options: .atomic)
            }
            return Saved(
                file: fileURL.path, thumbnail: thumbURL.path,
                width: cgImage.width, height: cgImage.height, hashPrefix: String(hash.prefix(8))
            )
        } catch {
            return nil
        }
    }

    /// 展示用图片来源：`maxPixel` 不超过缩略图尺寸且 240px 缩略图存在时优先缩略图，否则原图。
    static func displayImagePath(for imageFile: String, maxPixel: Int = thumbnailMaxPixel) -> String {
        guard maxPixel <= thumbnailMaxPixel else { return imageFile }
        let url = URL(fileURLWithPath: imageFile)
        let thumb = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)_thumb.png")
        return FileManager.default.fileExists(atPath: thumb.path) ? thumb.path : imageFile
    }

    private static func pngData(_ cgImage: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }

    private static func thumbnailData(sourceData: Data, maxPixel: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(sourceData as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return pngData(thumb)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
