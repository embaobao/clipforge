import XCTest
import AppKit
@testable import ClipForgeNative

/// 文件 / 图片全链路（采集 → 老库只读解析 → 写回）与「零延迟单击 + 0.28s 双击」节律判定。
final class MediaAndClickTests: XCTestCase {
    private var tempDir: URL!
    private var previousRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cf.media.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        // 媒体目录重定向到临时目录：测试绝不写入真实 ClipForgeNative / 老库目录
        previousRoot = ClipMediaStore.rootDirectory
        ClipMediaStore.rootDirectory = tempDir
    }

    override func tearDownWithError() throws {
        ClipMediaStore.rootDirectory = previousRoot
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    /// 新建命名剪贴板 + 默认设置的监听器（先建监听器再写剪贴板，poll 才能看到 changeCount 变化）。
    private func makeWatcher(_ sink: @escaping (ClipboardCapture) -> Void) -> (NSPasteboard, ClipboardWatcher) {
        let pb = NSPasteboard(name: NSPasteboard.Name("cf.media.\(UUID().uuidString)"))
        let watcher = ClipboardWatcher(pasteboard: pb)
        watcher.frontmostAppProvider = { ("com.test.app", "TestApp") }
        watcher.settingsProvider = { ClipboardWatcherSettings() }
        watcher.onChange = sink
        return (pb, watcher)
    }

    /// 生成 4×3 纯色 PNG（`red` 不同即内容不同）。
    private func pngData(red: UInt8) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let color = NSColor(calibratedRed: CGFloat(red) / 255, green: 0.2, blue: 0.4, alpha: 1)
        for x in 0..<4 { for y in 0..<3 { rep.setColor(color, atX: x, y: y) } }
        return rep.representation(using: .png, properties: [:])!
    }

    private func fileClip(paths: [String]) -> ClipItem {
        ClipItem(id: "files", kind: "FILE", groupID: nil, app: "访达", time: "", isFavorite: false, title: "",
                 content: paths.joined(separator: "\n"), sense: nil, fields: [], diffAfter: "", filePaths: paths)
    }

    func testWatcherCapturesFileURLsBeforeShortFilenameText() throws {
        let file = tempDir.appendingPathComponent("a.txt")
        let folder = tempDir.appendingPathComponent("文件夹", isDirectory: true)
        try Data("x".utf8).write(to: file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var captured: ClipboardCapture?
        let (pb, watcher) = makeWatcher { captured = $0 }
        pb.clearContents()
        XCTAssertTrue(pb.writeObjects([file, folder] as [NSURL])) // Finder 复制：fileURL + 短文件名文本并存
        XCTAssertTrue(pb.setString("a.txt", forType: .string))
        watcher.poll()
        let clip = try XCTUnwrap(captured)
        XCTAssertEqual(clip.kind, "file")
        XCTAssertEqual(clip.filePaths, [file.path, folder.path])
    }

    func testWatcherSingleImageFileWithBitmapIsImageAndWithoutBitmapIsFile() throws {
        let shot = tempDir.appendingPathComponent("shot.png")
        try pngData(red: 90).write(to: shot)
        var captured: ClipboardCapture?
        let (pb, watcher) = makeWatcher { captured = $0 }
        pb.clearContents() // 预览 / 照片「拷贝图片」：单张图片文件 URL + 位图 → 图片（位图落盘，回贴真图片）
        XCTAssertTrue(pb.writeObjects([shot] as [NSURL]))
        XCTAssertTrue(pb.setData(pngData(red: 90), forType: .png))
        watcher.poll()
        XCTAssertEqual(captured?.kind, "image")
        XCTAssertTrue(try XCTUnwrap(captured?.imageFile).hasPrefix(ClipMediaStore.mediaDirectory.path))
        pb.clearContents() // Finder 复制图片文件：只有文件 URL（+ 短文件名）→ 文件（回贴真文件）
        XCTAssertTrue(pb.writeObjects([shot] as [NSURL]))
        pb.setString("shot.png", forType: .string)
        watcher.poll()
        XCTAssertEqual(captured?.kind, "file")
        XCTAssertEqual(captured?.filePaths, [shot.path])
    }

    func testWatcherSavesPNGImageIntoTempMediaWithUniqueContent() throws {
        var captured: [ClipboardCapture] = []
        let (pb, watcher) = makeWatcher { captured.append($0) }
        for red: UInt8 in [200, 10] {
            pb.clearContents()
            XCTAssertTrue(pb.setData(pngData(red: red), forType: .png))
            watcher.poll()
        }
        XCTAssertEqual(captured.map(\.kind), ["image", "image"])
        for clip in captured {
            let file = try XCTUnwrap(clip.imageFile)
            XCTAssertTrue(file.hasPrefix(ClipMediaStore.mediaDirectory.path)) // 只写临时媒体目录
            XCTAssertTrue(FileManager.default.fileExists(atPath: ClipMediaStore.displayImagePath(for: file))) // 240px 缩略图
        }
        XCTAssertNotEqual(captured[0].content, captured[1].content) // 同尺寸不同图：正文带内容哈希，不被去重吞掉
        XCTAssertEqual(ClipAttachments.imageTitle(captured[0].content), "图片 4×3")
    }

    func testDispatcherWritesFileURLsPlusPathsAndPurePathsOnly() throws {
        let kept = tempDir.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: kept)
        let paths = [kept.path, tempDir.appendingPathComponent("gone.txt").path]
        let joined = paths.joined(separator: "\n")
        let clip = fileClip(paths: paths)
        let pb = NSPasteboard(name: NSPasteboard.Name("cf.media.dispatch.\(UUID().uuidString)"))
        XCTAssertTrue(ExternalDispatcher(pasteboard: pb).writeClip(clip, as: .original))
        XCTAssertEqual(pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], [kept]) // 已移动项不写文件对象
        XCTAssertEqual(pb.string(forType: .string), joined) // 同时附带换行分隔纯文本路径
        XCTAssertTrue(ExternalDispatcher(pasteboard: pb).writeClip(clip, as: .filePaths)) // 显式「复制文件路径」仅写路径字符串
        XCTAssertEqual(pb.string(forType: .string), joined)
        XCTAssertNil(pb.string(forType: .fileURL))
        let model = AppModel(core: InMemoryCoreStore(), dispatcher: ExternalDispatcher(pasteboard: pb))
        model.copyFilePaths(clip)
        XCTAssertEqual(pb.string(forType: .string), joined)
        XCTAssertEqual(pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], [])
    }

    func testDispatcherWritesRealPNGAndTIFFForImageClip() throws {
        try FileManager.default.createDirectory(at: ClipMediaStore.mediaDirectory, withIntermediateDirectories: true)
        let file = ClipMediaStore.mediaDirectory.appendingPathComponent("t.png")
        try pngData(red: 120).write(to: file)
        var clip = fileClip(paths: [])
        clip.imageFile = file.path
        let pb = NSPasteboard(name: NSPasteboard.Name("cf.media.image.\(UUID().uuidString)"))
        XCTAssertTrue(ExternalDispatcher(pasteboard: pb).writeClip(clip, as: .original))
        let png = try XCTUnwrap(pb.data(forType: .png))
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47]) // PNG 魔数：真图片
        XCTAssertEqual(png, try Data(contentsOf: file))
        XCTAssertNotNil(pb.data(forType: .tiff))
        XCTAssertNotNil(NSImage(pasteboard: pb)?.size)
        XCTAssertNil(pb.string(forType: .string)) // 不是空文本或路径字符串
    }

    func testAttachmentPathResolutionAndLegacyReadOnlyFallback() throws {
        typealias A = ClipAttachments
        let one = tempDir.appendingPathComponent("one.pdf")
        let dir = tempDir.appendingPathComponent("dir", isDirectory: true)
        let shot = tempDir.appendingPathComponent("s.png")
        for url in [one, shot] { try Data("x".utf8).write(to: url) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let gone = tempDir.appendingPathComponent("gone.txt").path
        XCTAssertEqual(A.resolveFilePaths(stored: [one.path, gone], content: "x", kind: "FILE"), [one.path, gone]) // 已存路径直接采用
        XCTAssertEqual(A.existence(of: [one.path, gone]).moved, 1)
        XCTAssertEqual(A.resolveFilePaths(stored: [], content: "\(one.path)\n\(dir.path)", kind: "FILE"), [one.path, dir.path]) // 老库迁移：正文即路径
        XCTAssertEqual(A.resolveFilePaths(stored: [], content: "\(one.path)\n\(gone)", kind: "FILE"), []) // 任一行失效不识别
        XCTAssertEqual(A.resolveFilePaths(stored: [], content: one.path, kind: "TEXT"), []) // 普通文本路径不改语义
        XCTAssertEqual(A.fileTitle([one.path]), "one.pdf")
        XCTAssertEqual(A.fileTitle([one.path, dir.path]), "one.pdf 等 2 个文件")
        XCTAssertEqual(A.singleImagePath([shot.path]), shot.path)
        let legacy = tempDir.appendingPathComponent("legacy-resources", isDirectory: true)
        let thumb = legacy.appendingPathComponent("clipboard-images/thumbnails/ab/abcd.png")
        try FileManager.default.createDirectory(at: thumb.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: thumb)
        let origin = "clipboard-images/origin/ab/abcd.png"
        XCTAssertEqual(A.resolveImageFile("clipboard-images/thumbnails/ab/abcd.png", legacyResources: legacy), thumb.path) // 相对老库 resources/
        XCTAssertEqual(A.resolveImageFile(legacy.path + "/" + origin, legacyResources: legacy), thumb.path) // 原图缺失 → 只读回退缩略图
        XCTAssertNil(A.resolveImageFile(origin, legacyResources: legacy))
    }

    func testRowTapZeroDelaySingleAndDoubleTapWindow() {
        XCTAssertEqual(RowTapTracker.doubleTapInterval, 0.28, accuracy: 0.0001)
        XCTAssertFalse(RowTapTracker.isDoubleTap(previous: nil, now: 1))
        XCTAssertTrue(RowTapTracker.isDoubleTap(previous: 1, now: 1.28))
        XCTAssertFalse(RowTapTracker.isDoubleTap(previous: 1, now: 1.281))
        var taps = RowTapTracker()
        XCTAssertFalse(taps.register(now: 1.000, modified: false)) // 首次单击立即生效
        XCTAssertTrue(taps.register(now: 1.280, modified: false)) // 同行 0.28s 内再次点击 = 双击
        XCTAssertFalse(taps.register(now: 1.400, modified: false)) // 双击后窗口清零，三连击第三下回到单击
        XCTAssertFalse(taps.register(now: 3.000, modified: false))
        XCTAssertFalse(taps.register(now: 3.281, modified: false)) // 超出 0.28s = 新的单击
        _ = taps.register(now: 4.000, modified: false)
        XCTAssertFalse(taps.register(now: 4.050, modified: true)) // ⌘ 多选点击恒为单击
        XCTAssertFalse(taps.register(now: 4.100, modified: false)) // 且重置窗口，不构成双击
    }
}
