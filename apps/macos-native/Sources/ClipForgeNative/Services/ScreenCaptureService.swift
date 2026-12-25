import AppKit
import ImageIO

/// 区域截图错误：用户 Esc 取消 / 进程失败。
enum ScreenCaptureError: LocalizedError, Equatable {
    case cancelled
    case failed(Int32)

    var errorDescription: String? {
        switch self {
        case .cancelled: return "已取消截图"
        case .failed(let code): return "区域截图失败（退出码 \(code)）"
        }
    }
}

/// 区域截图服务：非阻塞调用 `/usr/sbin/screencapture -i -c` 写入剪贴板；
/// 可选在截图完成后直接跑一次 Vision OCR 返回文字。
final class ScreenCaptureService {
    static let shared = ScreenCaptureService()
    private let queue = DispatchQueue(label: "dev.clipforge.screencapture", qos: .userInitiated)

    private init() {}

    /// 启动区域截图（非阻塞）；完成回调固定回主线程，`ocr=true` 时成功值带 OCR 文本。
    func captureRegionToClipboard(
        ocr: Bool = false,
        completion: @escaping (Result<String?, ScreenCaptureError>) -> Void
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-c"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            guard status == 0 else {
                let error: ScreenCaptureError = status == 1 ? .cancelled : .failed(status)
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard ocr, let self else {
                DispatchQueue.main.async { completion(.success(nil)) }
                return
            }
            self.queue.async {
                let text = Self.recognizePasteboardImage()
                DispatchQueue.main.async { completion(.success(text)) }
            }
        }
        queue.async {
            do {
                try process.run()
            } catch {
                DispatchQueue.main.async { completion(.failure(.failed(-1))) }
            }
        }
    }

    /// 从系统剪贴板读取截图并执行 Vision OCR（后台线程调用）。
    private static func recognizePasteboardImage() -> String? {
        let pasteboard = NSPasteboard.general
        guard let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return AppleCapabilities.recognizeText(cgImage: image)
    }
}
