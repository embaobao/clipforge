import AppKit
import os
import Carbon.HIToolbox

/// OSSignposter 性能打点：showMain / toggleCompanion / switchClip。
enum ClipForgeSignposts {
    static let logger = Logger(subsystem: "dev.clipforge.native", category: "perf")
    static let signposter = OSSignposter(logger: logger)
}

/// 无系统标题栏的浮层 NSPanel（Main / Companion）。
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 独立辅助窗口（Notes / Settings）：无框可拖 + 透明玻璃壳。
final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 全局热键兜底：Carbon ⌥Space + 双击 Right ⌥（NSEvent 本地/全局 flagsChanged 监听）。
final class GlobalHotKeyCenter {
    private let onToggle: () -> Void
    private var flagsLocalMonitor: Any?
    private var flagsGlobalMonitor: Any?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var lastRightOptionTap: TimeInterval = 0

    init(onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
    }

    deinit {
        stop()
    }

    func start() {
        installDoubleOptionMonitor()
        registerCarbonHotKey()
    }

    func stop() {
        if let flagsLocalMonitor {
            NSEvent.removeMonitor(flagsLocalMonitor)
            self.flagsLocalMonitor = nil
        }
        if let flagsGlobalMonitor {
            NSEvent.removeMonitor(flagsGlobalMonitor)
            self.flagsGlobalMonitor = nil
        }
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let hotKeyHandlerRef {
            RemoveEventHandler(hotKeyHandlerRef)
            self.hotKeyHandlerRef = nil
        }
    }

    /// 双击 Right ⌥（keyCode 61）0.32s 内触发一次唤起/收起。
    private func installDoubleOptionMonitor() {
        flagsGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            DispatchQueue.main.async { self?.handleFlagsChanged(event) }
        }
        flagsLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        guard event.keyCode == 61, event.modifierFlags.contains(.option) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastRightOptionTap < 0.32 {
            lastRightOptionTap = 0
            onToggle()
        } else {
            lastRightOptionTap = now
        }
    }

    /// Carbon RegisterEventHotKey：⌥Space 兜底（无需辅助功能权限）。
    private func registerCarbonHotKey() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, event, userData) -> OSStatus in
                guard let event, let userData else { return noErr }
                let center = Unmanaged<GlobalHotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if err == noErr && hotKeyID.signature == 0x434C4650 {
                    DispatchQueue.main.async { center.onToggle() }
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &hotKeyHandlerRef
        )
        guard installStatus == noErr else {
            ClipForgeSignposts.logger.warning("InstallEventHandler failed: \(installStatus, privacy: .public)")
            return
        }
        let hotKeyID = EventHotKeyID(signature: 0x434C4650, id: 1)
        let status = RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status != noErr {
            ClipForgeSignposts.logger.warning("RegisterEventHotKey ⌥Space failed: \(status, privacy: .public)")
        }
    }
}
