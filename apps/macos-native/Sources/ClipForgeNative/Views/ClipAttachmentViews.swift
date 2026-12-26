import SwiftUI
import AppKit

/// 列表行图标位的附件呈现：图片条目 → 24pt 圆角缩略图（槽位仍为 18pt，文本起点与其它行对齐）；
/// 文件条目 → 真实文件 / 文件夹图标。首帧零 I/O，解码经 `ClipThumbnailCache` 后台完成。
struct ClipAttachmentIcon: View {
    let clip: ClipItem
    @State private var image: NSImage?

    /// 加载缓存键：附件路径变化（列表刷新为同 id 的其它文件）时重新加载。
    private var loadKey: String { "\(clip.imageFile ?? "")|\(clip.filePaths.first ?? "")" }

    private var isImage: Bool { clip.imageFile != nil }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(isImage ? CFColor.wellStrong : Color.clear)
            if let image {
                content(image)
            }
        }
        .frame(width: 18, height: 18)
        .help(clip.app)
        .task(id: loadKey) { await load() }
    }

    @ViewBuilder
    private func content(_ image: NSImage) -> some View {
        if isImage {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
        } else {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
        }
    }

    private func load() async {
        let cache = ClipThumbnailCache.shared
        let image: NSImage?
        if let imageFile = clip.imageFile {
            image = await cache.thumbnail(path: imageFile, pointSize: 24)
        } else if let path = clip.filePaths.first {
            image = await cache.fileIcon(path: path)
        } else if let local = ClipAttachments.localPath(in: clip.content, mustExist: false), await cache.existingCount([local]) == 1 {
            // 正文为本地路径：按真实文件 / 文件夹类型渲染图标（存在性探测在缓存后台队列完成，不阻塞主线程）
            image = await cache.fileIcon(path: local)
        } else {
            image = nil
        }
        guard !Task.isCancelled else { return }
        self.image = image
    }
}

/// 文件条目列表副行：单文件显示父目录（已移动时提示「已移动」），多文件显示「N 个文件」；存在性在后台探测。
struct ClipFileStatusLabel: View {
    let paths: [String]
    @State private var existing: Int?

    var body: some View {
        Text(existing.map { ClipAttachments.fileSummary(paths: paths, existing: $0) } ?? "")
            .font(.cfSans(11))
            .foregroundStyle(existing == paths.count ? CFColor.ink3 : CFColor.amber)
            .lineLimit(1)
            .truncationMode(.middle)
            .task(id: paths) {
                let count = await ClipThumbnailCache.shared.existingCount(paths)
                guard !Task.isCancelled else { return }
                existing = count
            }
    }
}
