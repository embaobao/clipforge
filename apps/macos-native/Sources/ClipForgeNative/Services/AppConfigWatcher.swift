import Foundation
import Darwin

/// 配置目录热同步监听器：监听目录而非单个文件，避免原子写 tmp+rename 替换 inode 后失联。
final class AppConfigWatcher {
    private let source: DispatchSourceFileSystemObject
    private let queue: DispatchQueue
    private let debounce: TimeInterval
    private let onChange: () -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var pending: DispatchWorkItem?

    /// 开始监听目录变更；`onChange` 在主线程回调（已做 150ms 防抖）。
    init?(directoryPath: String, debounce: TimeInterval = 0.15, onChange: @escaping () -> Void) {
        try? FileManager.default.createDirectory(atPath: directoryPath, withIntermediateDirectories: true)
        let fd = open(directoryPath, O_EVTONLY)
        guard fd >= 0 else { return nil }
        self.queue = DispatchQueue(label: "dev.clipforge.app-config-watcher", qos: .utility)
        self.debounce = debounce
        self.onChange = onChange
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib, .link],
            queue: queue
        )
        self.source = source
        source.setEventHandler { [weak self] in self?.schedule() }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit {
        stop()
    }

    /// 停止监听并释放目录描述符。
    func stop() {
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        cancelled = true
        pending?.cancel()
        pending = nil
        lock.unlock()
        source.cancel()
    }

    private func schedule() {
        let item = DispatchWorkItem { [weak self] in self?.fire() }
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        pending?.cancel()
        pending = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + debounce, execute: item)
    }

    private func fire() {
        lock.lock()
        let isCancelled = cancelled
        pending = nil
        lock.unlock()
        guard !isCancelled else { return }
        let callback = onChange
        DispatchQueue.main.async { callback() }
    }
}
