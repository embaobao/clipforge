import SwiftUI
import AppKit

/// 详情图片卡片：自适应缩略图 + 像素尺寸 / 文件大小 + 「复制图片」「识别文字 (OCR)」「在 Finder 显示」+ OCR 引擎与结果区。
struct CompanionImageCard: View {
    let clip: ClipItem
    let imageFile: String
    let ocrText: String?
    let isOCRing: Bool
    /// 「识别文字」入口（OCR 状态由预览页持有，Companion 的 O 键复用）。
    let onOCR: () -> Void
    @EnvironmentObject private var model: AppModel
    @State private var image: NSImage?
    @State private var metadata: ClipThumbnailCache.ImageMetadata?

    /// 预览图最大宽度（逻辑点，等于卡片内宽；后台按 2x 降采样解码，不整图解码原图）。
    private static let previewPointSize: CGFloat = 344

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CFColor.wellStrong)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 200)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            if let metadata {
                Text("\(metadata.width) × \(metadata.height) · \(ByteCountFormatter.string(fromByteCount: Int64(metadata.bytes), countStyle: .file))")
                    .font(.cfMono(10.5))
                    .foregroundStyle(CFColor.ink3)
            }
            HStack(spacing: 6) {
                CFButton("复制图片", kind: .blue, height: 25) { model.copyClip(clip, form: .image) }
                CFButton(isOCRing ? "识别中…" : "识别文字 (OCR)", height: 25) { onOCR() }
                    .disabled(isOCRing)
                    .opacity(isOCRing ? 0.6 : 1)
                    .help("离线 Vision OCR（快捷键 O）")
                // 「打开 ⌘O」默认应用打开；Finder 定位 / VS Code / Cursor 等在右侧极轻下拉切换
                OpenWithControl(subject: .path(imageFile), primaryKind: .ghost, height: 25)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                CFButton("引擎：\(model.ocrMode.shortTitle)", kind: .ghost, height: 25) {
                    model.setOCRMode(model.ocrMode == .visionOffline ? .multimodalGateway : .visionOffline)
                }
                .help("点击切换 OCR 引擎：\(model.ocrMode.title)（也可在设置 → 采集与格式中修改）")
                Spacer(minLength: 0)
            }
            if let ocrText, !ocrText.isEmpty {
                ocrResult(ocrText)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.well))
        .task(id: imageFile) { await load() }
    }

    /// OCR 结果：最多 6 行，可复制文字或追加到编辑态。
    private func ocrResult(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.cfSans(11.5))
                .foregroundStyle(CFColor.ink)
                .lineLimit(6)
                .textSelection(.enabled)
            HStack(spacing: 6) {
                CFButton("复制文字", height: 24) {
                    _ = model.copyToPasteboardMarked(text)
                    model.showToast("已复制 OCR 文字")
                }
                CFButton("追加到编辑", height: 24) {
                    model.appendOCRText(text, to: clip.id)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.elevated))
    }

    private func load() async {
        let cache = ClipThumbnailCache.shared
        let loaded = await cache.thumbnail(path: imageFile, pointSize: Self.previewPointSize)
        let info = await cache.imageMetadata(path: imageFile)
        guard !Task.isCancelled else { return }
        image = loaded
        metadata = info
    }
}

/// 详情文件列表：逐个展示真实图标 + 文件名 + 路径 + 存在性状态灯，并提供「复制文件」「复制文件路径」「在 Finder 显示」。
struct CompanionFileList: View {
    let clip: ClipItem
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                CFButton("复制文件", kind: .blue, height: 25) { model.copyClip(clip) }
                CFButton("复制文件路径", height: 25) { model.copyFilePaths(clip) }
                if let first = clip.filePaths.first {
                    OpenWithControl(subject: .path(first), primaryKind: .ghost, height: 25)
                }
                Spacer(minLength: 0)
            }
            VStack(spacing: 2) {
                ForEach(Array(clip.filePaths.enumerated()), id: \.offset) { _, path in
                    CompanionFileRow(path: path) { model.openSubject(.path(path), with: nil) }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.well))
    }
}

/// 单个文件行：状态灯（绿 = 存在 / 琥珀 = 已移动）+ 真实图标 + 文件名 + 路径；图标与存在性在后台加载。
private struct CompanionFileRow: View {
    let path: String
    /// 点击行：用系统默认应用打开（已移动的文件不响应）。
    let onOpen: () -> Void
    @State private var icon: NSImage?
    @State private var exists: Bool?

    private var isMissing: Bool { exists == false }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(exists == nil ? CFColor.ink3 : (isMissing ? CFColor.amber : CFColor.green))
                .frame(width: 6, height: 6)
            Group {
                if let icon {
                    Image(nsImage: icon).resizable()
                } else {
                    Color.clear
                }
            }
            .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent)
                    .font(.cfSans(11.5, .medium))
                    .foregroundStyle(isMissing ? CFColor.ink3 : CFColor.ink)
                    .lineLimit(1)
                Text(ClipAttachments.abbreviatedPath(path))
                    .font(.cfMono(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if isMissing {
                Text("已移动")
                    .font(.cfSans(10, .medium))
                    .foregroundStyle(CFColor.amber)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.elevated))
        .contentShape(Rectangle())
        .onTapGesture {
            guard exists == true else { return }
            onOpen()
        }
        .task(id: path) {
            let cache = ClipThumbnailCache.shared
            let loaded = await cache.fileIcon(path: path, pointSize: 20)
            let existing = await cache.existingCount([path]) == 1
            guard !Task.isCancelled else { return }
            icon = loaded
            exists = existing
        }
    }
}
