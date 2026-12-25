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

/// 全局唤起快捷键预设：默认 ⌃V；若终端里 ⌃V 用于翻页可切回 ⌥Space 或双击 Right ⌥。
enum HotKeyPreset: String, CaseIterable, Identifiable, Sendable {
    case controlV
    case optionSpace
    case doubleRightOption

    var id: String { rawValue }
    /// `UserDefaults` 持久化键。
    static let defaultsKey = "cf.hotkey"
    /// 默认预设：⌃V。
    static let defaultPreset: HotKeyPreset = .controlV

    var title: String {
        switch self {
        case .controlV: return "⌃V（默认）"
        case .optionSpace: return "⌥Space"
        case .doubleRightOption: return "双击 Right ⌥"
        }
    }

    /// 菜单栏动态展示用的短名称（如 `⌃V`）。
    var shortTitle: String {
        switch self {
        case .controlV: return "⌃V"
        case .optionSpace: return "⌥Space"
        case .doubleRightOption: return "双击 Right ⌥"
        }
    }

    var detail: String {
        switch self {
        case .controlV: return "若终端里 ⌃V 用于翻页，可切回 ⌥Space"
        case .optionSpace: return "Carbon 全局热键，兼容多数终端与编辑器"
        case .doubleRightOption: return "0.32s 内双击右侧 Option 唤起 / 收起"
        }
    }

    /// 从 `UserDefaults` 读取预设；缺省或脏值回退 `.controlV`。
    static func load(from defaults: UserDefaults = .standard) -> HotKeyPreset {
        guard let raw = defaults.string(forKey: defaultsKey), let preset = HotKeyPreset(rawValue: raw) else {
            return defaultPreset
        }
        return preset
    }

    /// 写入 `UserDefaults`，供下次启动恢复。
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// 全局热键中心：按 `HotKeyPreset` 注册 Carbon 热键（⌃V / ⌥Space）或双击 Right ⌥；
/// 支持运行时 `updatePreset(_:)` 热切换，失败只记 warning 不崩溃。
final class GlobalHotKeyCenter {
    private let onToggle: () -> Void
    private var preset: HotKeyPreset
    private var flagsLocalMonitor: Any?
    private var flagsGlobalMonitor: Any?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var lastRightOptionTap: TimeInterval = 0
    private static let hotKeySignature: OSType = 0x434C4650

    init(preset: HotKeyPreset = .defaultPreset, onToggle: @escaping () -> Void) {
        self.preset = preset
        self.onToggle = onToggle
    }

    deinit {
        stop()
    }

    func start() {
        applyCurrentPreset()
    }

    func stop() {
        removeFlagsMonitors()
        unregisterCarbonHotKey()
        if let hotKeyHandlerRef {
            RemoveEventHandler(hotKeyHandlerRef)
            self.hotKeyHandlerRef = nil
        }
    }

    /// 运行时切换预设：先注销旧热键与旧监听，再注册新热键；失败仅记录 warning。
    func updatePreset(_ newPreset: HotKeyPreset) {
        guard preset != newPreset else { return }
        preset = newPreset
        removeFlagsMonitors()
        unregisterCarbonHotKey()
        applyCurrentPreset()
    }

    private func applyCurrentPreset() {
        switch preset {
        case .controlV:
            registerCarbonHotKey(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey), label: "⌃V")
        case .optionSpace:
            registerCarbonHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), label: "⌥Space")
        case .doubleRightOption:
            installDoubleOptionMonitor()
        }
    }

    /// Carbon 事件处理器只安装一次；热键本身可在不同预设间反复注销 / 注册。
    private func installCarbonHandlerIfNeeded() {
        guard hotKeyHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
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
                if err == noErr && hotKeyID.signature == GlobalHotKeyCenter.hotKeySignature {
                    DispatchQueue.main.async { center.onToggle() }
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &hotKeyHandlerRef
        )
        if status != noErr {
            ClipForgeSignposts.logger.warning("InstallEventHandler failed: \(status, privacy: .public)")
        }
    }

    private func registerCarbonHotKey(keyCode: UInt32, modifiers: UInt32, label: String) {
        installCarbonHandlerIfNeeded()
        unregisterCarbonHotKey()
        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: 1)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr else {
            ClipForgeSignposts.logger.warning("RegisterEventHotKey \(label, privacy: .public) failed: \(status, privacy: .public)")
            return
        }
        hotKeyRef = ref
    }

    private func unregisterCarbonHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    /// 双击 Right ⌥（keyCode 61）0.32s 内触发一次唤起 / 收起。
    private func installDoubleOptionMonitor() {
        guard flagsGlobalMonitor == nil, flagsLocalMonitor == nil else { return }
        flagsGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            DispatchQueue.main.async { self?.handleFlagsChanged(event) }
        }
        flagsLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
    }

    private func removeFlagsMonitors() {
        if let flagsLocalMonitor {
            NSEvent.removeMonitor(flagsLocalMonitor)
            self.flagsLocalMonitor = nil
        }
        if let flagsGlobalMonitor {
            NSEvent.removeMonitor(flagsGlobalMonitor)
            self.flagsGlobalMonitor = nil
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        guard preset == .doubleRightOption, event.keyCode == 61, event.modifierFlags.contains(.option) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastRightOptionTap < 0.32 {
            lastRightOptionTap = 0
            onToggle()
        } else {
            lastRightOptionTap = now
        }
    }
}
