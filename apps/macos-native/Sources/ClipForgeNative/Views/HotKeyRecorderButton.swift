import SwiftUI
import AppKit

/// 胶囊式全局快捷键录制控件：点击进入「按下组合键…」，Esc 取消；
/// 录制即校验合法性 / 常见冲突并热注册，失败原因由 `AppModel.hotKeyError` 就地展示。
struct HotKeyRecorderButton: View {
    @EnvironmentObject private var model: AppModel
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hovering = false

    var body: some View {
        Button(action: toggleRecording) {
            HStack(spacing: 5) {
                Image(systemName: recording ? "record.circle" : "keyboard")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.cfMono(11, .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background {
                Capsule(style: .continuous)
                    .fill(recording ? CFColor.amberSoft : (hovering ? CFColor.wellStrong : CFColor.well))
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(borderColor, lineWidth: recording || isCustomActive ? 1 : 0.5)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { hovering = $0 }
        .animation(DesignTokens.easeFast, value: hovering)
        .animation(DesignTokens.easeFast, value: recording)
        .help("点击录制组合键；至少包含一个修饰键，Esc 取消")
        .onDisappear { stopRecording() }
    }

    /// 当前是否正在使用自定义热键预设。
    private var isCustomActive: Bool {
        model.hotKeyPreset == .custom
    }

    private var title: String {
        if recording { return "按下组合键…" }
        if let custom = model.customHotKey { return custom.display }
        return "录制…"
    }

    private var foreground: Color {
        if recording { return CFColor.amber }
        return isCustomActive ? CFColor.blueInk : CFColor.ink2
    }

    private var borderColor: Color {
        if recording { return CFColor.amber.opacity(0.55) }
        return isCustomActive ? CFColor.blue.opacity(0.35) : CFColor.hairline
    }

    private func toggleRecording() {
        if recording {
            stopRecording()
        } else {
            beginRecording()
        }
    }

    /// 安装本地 keyDown 监听：Esc 取消，其余组合键校验后交给 `AppModel` 热注册。
    private func beginRecording() {
        stopRecording()
        recording = true
        model.hotKeyError = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if flags.isEmpty {
                model.hotKeyError = "至少需要一个修饰键（⌘ / ⌃ / ⌥ / ⇧），不能使用裸单键"
                stopRecording()
                return nil
            }
            let custom = CustomHotKey(
                keyCode: UInt32(event.keyCode),
                modifiers: CustomHotKey.carbonModifiers(from: flags)
            )
            stopRecording()
            model.recordCustomHotKey(custom)
            return nil
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if recording { recording = false }
    }
}
