import Foundation

/// 多模态 OCR 错误：中文可读原因，脱敏且不包含任何 API Key 信息。
struct MultimodalOCRError: LocalizedError, Equatable, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/// OpenAI 兼容多模态网关 OCR：纯请求构造 + 非流式响应解析 + 代理会话；Key 由 Keychain 提供，绝不落盘 / 记录。
enum MultimodalOCR {
    /// 默认识别指令：只输出原文，便于直接追加到剪贴条目正文。
    static let defaultPrompt = "请识别图片中的全部文字，按原始阅读顺序输出纯文本，不要解释或添加额外内容。"

    /// 构造 `data:<mime>;base64,...` 图片 Data URL。
    static func dataURL(imageData: Data, mimeType: String) -> String {
        "data:\(mimeType);base64,\(imageData.base64EncodedString())"
    }

    /// 构造非流式 chat/completions 请求体 JSON：包含文本指令与 `image_url` data URL。
    static func makeRequestBody(
        model: String,
        imageData: Data,
        mimeType: String = "image/png",
        prompt: String = defaultPrompt
    ) -> Data? {
        let body: [String: Any] = [
            "model": model,
            "stream": false,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": prompt],
                        ["type": "image_url", "image_url": ["url": dataURL(imageData: imageData, mimeType: mimeType)]]
                    ]
                ]
            ]
        ]
        return try? JSONSerialization.data(withJSONObject: body)
    }

    /// 构造完整 URLRequest：POST JSON；仅在提供 API Key 时附加 Bearer 头（不写日志）。
    static func makeRequest(url: URL, apiKey: String?, body: Data, timeout: TimeInterval = 60) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body
        return request
    }

    /// 从非流式 OpenAI 兼容响应提取识别文本（支持 content 为字符串或分段数组）。
    static func extractText(fromResponse data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else { return nil }
        if let text = message["content"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let parts = message["content"] as? [[String: Any]] {
            let joined = parts.compactMap { $0["text"] as? String }.joined()
            let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    /// 调多模态网关识别图片文字：复用 `LocalGatewayProbe` 会话（回环直连，远端可走 proxyURL）。
    static func recognize(
        imageData: Data,
        mimeType: String = "image/png",
        gateway: GatewayConfigModel,
        apiKey: String?,
        proxyURL: String?
    ) async throws -> String {
        let model = gateway.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw MultimodalOCRError(message: "多模态网关缺少模型名称，请在设置 → 网关与模型中补全")
        }
        guard let url = GatewayStreamRunner.chatCompletionsURL(from: gateway.url) else {
            throw MultimodalOCRError(message: "多模态网关地址无效，请检查 Base URL")
        }
        guard let body = makeRequestBody(model: model, imageData: imageData, mimeType: mimeType) else {
            throw MultimodalOCRError(message: "OCR 请求编码失败")
        }
        let request = makeRequest(url: url, apiKey: apiKey, body: body)
        let session = LocalGatewayProbe.makeSession(targetURL: url, proxyURL: proxyURL, timeout: 60)
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let reason: String
                switch http.statusCode {
                case 401, 403: reason = "鉴权失败，请检查 Keychain 中的 API Key"
                case 404: reason = "接口地址不存在，请检查 Base URL"
                case 429: reason = "请求过于频繁或额度不足"
                default: reason = "HTTP \(http.statusCode)"
                }
                throw MultimodalOCRError(message: "多模态 OCR 失败：\(reason)")
            }
            guard let text = extractText(fromResponse: data) else {
                throw MultimodalOCRError(message: "多模态网关未返回识别文本")
            }
            return text
        } catch let error as MultimodalOCRError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw MultimodalOCRError(message: "多模态 OCR 超时，请稍后重试")
        } catch {
            throw MultimodalOCRError(message: "多模态 OCR 网络失败，请检查网络或代理设置")
        }
    }
}
