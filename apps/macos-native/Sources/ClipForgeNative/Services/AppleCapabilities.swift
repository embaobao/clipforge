import Foundation
import AppKit
import Vision
import NaturalLanguage

/// Apple 实测可用的本机能力：Vision 离线 OCR（64 条 LRU 缓存）、NaturalLanguage 语种识别
/// 与 Translation 框架可用性。全部运行时动态判定，不假设设备支持。
enum AppleCapabilities {
    // MARK: - Vision 离线 OCR（64 条内存 LRU，缓存实现见 OCRTextCache）

    /// 对图片文件执行中英文离线 OCR（`.accurate`），命中内存 LRU 缓存直接返回。
    static func recognizeText(imageURL: URL) -> String? {
        let key = cacheKey(for: imageURL)
        if let cached = OCRTextCache.shared.get(key) { return cached }
        let request = makeRequest()
        let handler = VNImageRequestHandler(url: imageURL, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        let text = joined(request.results)
        if !text.isEmpty { OCRTextCache.shared.set(key, value: text) }
        return text
    }

    /// 对内存 CGImage 执行离线 OCR，同样带 LRU 缓存。
    static func recognizeText(cgImage: CGImage) -> String? {
        let key = "cg-\(CFHash(cgImage))"
        if let cached = OCRTextCache.shared.get(key) { return cached }
        let request = makeRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        let text = joined(request.results)
        if !text.isEmpty { OCRTextCache.shared.set(key, value: text) }
        return text
    }

    private static func makeRequest() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        return request
    }

    private static func joined(_ results: [VNRecognizedTextObservation]?) -> String {
        (results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private static func cacheKey(for url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(size)|\(Int(mtime))"
    }

    // MARK: - NaturalLanguage / Translation / Vision

    /// 用 `NLLanguageRecognizer` 识别文本主语言（如 `zh-Hans` / `en`）。
    static func detectLanguage(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        return recognizer.dominantLanguage?.rawValue
    }

    /// 编译期与运行期双重探测 Translation 框架（macOS 15+）。
    static var isTranslationFrameworkAvailable: Bool {
        #if canImport(Translation)
        if #available(macOS 15.0, *) { return true }
        #endif
        return false
    }

    /// Translation 框架的展示标签（仅框架可用；实际翻译会话需图形界面，缺失时自动降级）。
    static var translationFrameworkLabel: String {
        isTranslationFrameworkAvailable ? "框架可用（需图形会话）" : "当前系统不支持"
    }

    /// Vision OCR 在 macOS 14+ 始终可用；保留属性供状态点统一读取。
    static var isVisionOCRAvailable: Bool { true }
}
