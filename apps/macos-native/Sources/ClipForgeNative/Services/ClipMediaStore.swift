import AppKit
import CryptoKit
import ImageIO

/// 剪贴板图片媒体存储：落盘到 `ClipForgeNative/media/<hash>.png` 并生成 240px 缩略图。
enum ClipMediaStore {
    /// 媒体目录（与生产版 `ClipForge` 严格隔离）。
    static var mediaDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClipForgeNative/media", isDirectory: true)
    }

    /// 缩略图最大边长（像素）。
    static let thumbnailMaxPixel = 240

    /// 保存 PNG / TIFF 数据为原图与 240px 缩略图；失败返回 nil。
    static func saveImage(data: Data) -> (file: String, thumbnail: String, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return saveImage(cgImage: cgImage)
    }

    /// 保存 CGImage 为 PNG 与 240px 缩略图，返回原图 / 缩略图路径与尺寸。
    static func saveImage(cgImage: CGImage) -> (file: String, thumbnail: String, width: Int, height: Int)? {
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
            return (fileURL.path, thumbURL.path, cgImage.width, cgImage.height)
        } catch {
            return nil
        }
    }

    /// 展示用图片路径：优先 240px 缩略图，缺失时回退原图。
    static func displayImagePath(for imageFile: String) -> String {
        let url = URL(fileURLWithPath: imageFile)
        let thumb = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)_thumb.png")
        return FileManager.default.fileExists(atPath: thumb.path) ? thumb.path : imageFile
    }

    /// 判断条目图片附件是否存在并加载为 NSImage。
    static func loadImage(for clip: ClipItem) -> NSImage? {
        guard let file = clip.imageFile, FileManager.default.fileExists(atPath: file) else { return nil }
        return NSImage(contentsOfFile: displayImagePath(for: file))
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
