import Foundation

/// OCR 结果内存 LRU 缓存（上限 64 条）：线程安全，命中时刷新访问顺序。
final class OCRTextCache {
    static let shared = OCRTextCache(limit: 64)

    private let limit: Int
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var order: [String] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// 读取缓存并刷新访问顺序；未命中返回 nil。
    func get(_ key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = values[key] else { return nil }
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
            order.append(key)
        }
        return value
    }

    /// 写入缓存并在超出上限时淘汰最久未访问条目。
    func set(_ key: String, value: String) {
        lock.lock()
        defer { lock.unlock() }
        values[key] = value
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > limit {
            values.removeValue(forKey: order.removeFirst())
        }
    }

    /// 清空缓存（测试用）。
    func clear() {
        lock.lock()
        defer { lock.unlock() }
        values.removeAll()
        order.removeAll()
    }
}
