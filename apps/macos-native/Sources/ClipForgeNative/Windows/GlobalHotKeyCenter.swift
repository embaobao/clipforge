import AppKit
import os
import Carbon.HIToolbox
import Combine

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

/// 全局唤起快捷键预设：默认 ⌃V；若终端里 ⌃V 用于翻页可切回 ⌥Space、双击 Right ⌥，或录制自定义组合键。
enum HotKeyPreset: String, CaseIterable, Identifiable, Sendable {
    case controlV
    case optionSpace
    case doubleRightOption
    case custom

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
        case .custom: return "自定义"
        }
    }

    /// 菜单栏动态展示用的短名称（如 `⌃V`）。
    var shortTitle: String {
        switch self {
        case .controlV: return "⌃V"
        case .optionSpace: return "⌥Space"
        case .doubleRightOption: return "双击 Right ⌥"
        case .custom: return "自定义"
        }
    }

    var detail: String {
        switch self {
        case .controlV: return "若终端里 ⌃V 用于翻页，可切回 ⌥Space"
        case .optionSpace: return "Carbon 全局热键，兼容多数终端与编辑器"
        case .doubleRightOption: return "0.32s 内双击右侧 Option 唤起 / 收起"
        case .custom: return "录制任意组合键（至少含 ⌘ / ⌃ / ⌥ / ⇧ 之一）"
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

/// 全局热键中心：按 `HotKeyPreset` 注册 Carbon 热键（⌃V / ⌥Space / 自定义组合键）或双击 Right ⌥；
/// 支持运行时 `updatePreset(_:)` 热切换；注册失败时通过 `hotKeyError` 与 `onError` 暴露可读中文错误，不崩溃。
/// 前台应用命中「禁热键」规则期间注销 Carbon 热键让按键透传（双击 ⌥ 在回调处拦截），切回其它应用后自动重注册。
final class GlobalHotKeyCenter: ObservableObject {
    /// 最近一次注册 / 校验失败的中文原因（nil 表示当前热键注册成功）。
    @Published var hotKeyError: String?
    /// 错误回调：由 PanelManager 写入 `AppModel.hotKeyError`，供设置页就地展示。
    var onError: ((String?) -> Void)?
    /// 应用规则提供者：默认读 `AppRulesStore.shared`，仅在前台应用切换时读一次（无轮询）；单测可注入。
    var appRulesProvider: () -> [AppRule] = { AppRulesStore.shared.load() }

    private let onToggle: () -> Void
    private var preset: HotKeyPreset
    private var flagsLocalMonitor: Any?
    private var flagsGlobalMonitor: Any?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var lastRightOptionTap: TimeInterval = 0
    /// 前台应用命中「禁热键」规则期间为 true：Carbon 热键保持注销（按键透传给前台应用），唤起回调一律跳过。
    private var releasedByRule = false
    /// 前台应用切换监听（`didActivateApplicationNotification`），用于同步规则放行状态。
    private var activationObserver: NSObjectProtocol?
    private static let hotKeySignature: OSType = 0x434C4650

    init(preset: HotKeyPreset = .defaultPreset, onToggle: @escaping () -> Void) {
        self.preset = preset
        self.onToggle = onToggle
    }

    deinit {
        stop()
    }

    func start() {
        installActivationObserverIfNeeded()
        syncRuleRelease(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        applyCurrentPreset()
    }

    func stop() {
        removeFlagsMonitors()
        unregisterCarbonHotKey()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        reportError(nil)
        if let hotKeyHandlerRef {
            RemoveEventHandler(hotKeyHandlerRef)
            self.hotKeyHandlerRef = nil
        }
    }

    /// 运行时切换预设：先注销旧热键与旧监听，再注册新热键；失败写入 `hotKeyError`。
    /// 自定义预设每次调用都会重新读取 `cf.customHotkey` 并热注册，便于录制后立即生效。
    func updatePreset(_ newPreset: HotKeyPreset) {
        guard preset != newPreset || newPreset == .custom else { return }
        preset = newPreset
        removeFlagsMonitors()
        unregisterCarbonHotKey()
        applyCurrentPreset()
    }

    private func applyCurrentPreset() {
        reportError(nil)
        switch preset {
        case .controlV:
            registerCarbonHotKey(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey), label: "⌃V")
        case .optionSpace:
            registerCarbonHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), label: "⌥Space")
        case .doubleRightOption:
            installDoubleOptionMonitor()
        case .custom:
            guard let custom = CustomHotKey.load() else {
                reportError("尚未录制有效的自定义快捷键，暂时回落默认 ⌃V")
                registerCarbonHotKey(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey), label: "⌃V")
                return
            }
            registerCarbonHotKey(keyCode: custom.keyCode, modifiers: custom.carbonModifiers, label: custom.display)
        }
    }

    /// 把注册失败结果写入 `hotKeyError` 并通知外部回调（设置页就地展示）。
    private func reportError(_ message: String?) {
        if hotKeyError != message { hotKeyError = message }
        onError?(message)
    }

    /// 把 Carbon `OSStatus` 转成可读中文错误；常见占用 / 非法状态给出明确指引。
    static func describeRegistrationFailure(_ status: OSStatus, label: String) -> String {
        switch status {
        case -9878:
            return "快捷键 \(label) 已被其他应用占用（OSStatus -9878），请换一个组合键"
        case -9879:
            return "快捷键 \(label) 无效（OSStatus -9879），请重新录制"
        default:
            return "注册快捷键 \(label) 失败（OSStatus \(status)），请换一个组合键或检查系统权限"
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
                    DispatchQueue.main.async { center.toggleIfAllowed() }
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
        // 规则禁热键期间不注册：按键透传给前台应用，切回后由 syncRuleRelease 重注册
        guard !releasedByRule else { return }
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
            reportError(Self.describeRegistrationFailure(status, label: label))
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
            toggleIfAllowed()
        } else {
            lastRightOptionTap = now
        }
    }

    // MARK: - 按应用规则禁热键

    /// 监听前台应用切换以同步规则放行状态；只安装一次，`stop` 时移除。
    private func installActivationObserverIfNeeded() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.syncRuleRelease(bundleID: app?.bundleIdentifier)
        }
    }

    /// 按规则释放 / 恢复 Carbon 热键：前台应用命中「禁热键」即注销注册，让按键透传给该应用（远程桌面 / 全屏演示 / 冲突 IDE 不被吞键）；
    /// 切回其它应用后按当前预设重注册。状态未变直接返回，无额外开销。
    private func syncRuleRelease(bundleID: String?) {
        let disabled = AppRuleMatcher.shouldDisableHotKey(bundleID: bundleID, rules: appRulesProvider())
        guard disabled != releasedByRule else { return }
        releasedByRule = disabled
        if disabled {
            unregisterCarbonHotKey()
        } else {
            applyCurrentPreset()
        }
    }

    /// 规则放行后的唤起：禁热键期间一律跳过（Carbon 路径已注销透传；双击 ⌥ 监听无法透传，在此拦截）。
    private func toggleIfAllowed() {
        guard !releasedByRule else { return }
        onToggle()
    }
}
