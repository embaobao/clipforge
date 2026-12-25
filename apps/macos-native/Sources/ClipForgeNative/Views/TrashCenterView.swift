import SwiftUI
import AppKit

/// 回收站窗口内容：列出软删条目，支持恢复单条 / 清空（收藏永久豁免）。
struct TrashCenterView: View {
    @EnvironmentObject private var model: AppModel
    let onClose: () -> Void
    @State private var items: [NativeClip] = []
    @State private var total = 0
    @State private var isLoading = false
    @State private var confirmEmpty = false

    var body: some View {
        GlassWindowShell(blurRadius: model.blurPx) {
            VStack(spacing: 0) {
                header
                Rectangle().fill(CFColor.hairline).frame(height: 0.5)
                if isLoading && items.isEmpty {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "trash")
                            .font(.system(size: 22))
                            .foregroundStyle(CFColor.ink3)
                        Text("回收站为空")
                            .font(.cfSans(12.5, .medium))
                            .foregroundStyle(CFColor.ink2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 2) {
                            ForEach(items) { clip in
                                row(clip)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .onAppear { load() }
        .alert("清空回收站？", isPresented: $confirmEmpty) {
            Button("清空", role: .destructive) { emptyTrash() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅永久删除回收站中的非收藏条目，收藏条目永久豁免。")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("回收站")
                .font(.cfSans(15, .semibold))
                .foregroundStyle(CFColor.ink)
            Text("\(total) 条")
                .font(.cfMono(10.5, .medium))
                .foregroundStyle(CFColor.ink3)
            Spacer(minLength: 0)
            CFButton("刷新", height: 25) { load() }
            CFButton("清空回收站", kind: .ghost, height: 25) { confirmEmpty = true }
                .disabled(items.isEmpty)
                .opacity(items.isEmpty ? 0.5 : 1)
            CFButton("关闭", height: 25) { onClose() }
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private func row(_ clip: NativeClip) -> some View {
        HStack(spacing: 10) {
            ClipTypeGlyph(kind: ClipStyle.badge(kind: clip.kind, url: clip.url))
            VStack(alignment: .leading, spacing: 2) {
                Text(clip.title.isEmpty ? ClipStyle.firstLine(clip.content) : clip.title)
                    .font(.cfSans(12.5, .medium))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                Text(clip.appName.isEmpty ? "剪贴板" : clip.appName)
                    .font(.cfSans(10.5))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            CFButton("恢复", height: 24) { restore(clip) }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background(RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous).fill(CFColor.well.opacity(0.6)))
    }

    private func load() {
        isLoading = true
        let dbPath = RustCoreClient.defaultClipsDBPath
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                try? RustCoreClient.shared.clipsTrashList(dbPath: dbPath, limit: 200)
            }.value
            items = result?.clips ?? []
            total = result?.total ?? items.count
            isLoading = false
        }
    }

    private func restore(_ clip: NativeClip) {
        let dbPath = RustCoreClient.defaultClipsDBPath
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                try? RustCoreClient.shared.clipsRestore(dbPath: dbPath, id: clip.id)
            }.value
            if result?.restored == true {
                model.reloadNativeClips()
                model.showToast("已恢复「\(clip.title.prefix(18))」")
            } else {
                model.showToast("恢复失败：条目不存在")
            }
            load()
        }
    }

    private func emptyTrash() {
        let dbPath = RustCoreClient.defaultClipsDBPath
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                try? RustCoreClient.shared.clipsEmptyTrash(dbPath: dbPath)
            }.value
            if let result {
                model.showToast("已清空回收站 · 永久删除 \(result.purged) 条")
            } else {
                model.showToast("清空回收站失败")
            }
            load()
        }
    }
}

/// 回收站独立窗口控制器：无框玻璃窗 + Esc / ⌘W 关闭。
final class TrashWindowController: NSObject {
    static let shared = TrashWindowController()
    private var window: OverlayWindow?
    private var keyMonitor: Any?

    /// 显示回收站窗口（单例复用）。
    func show(model: AppModel) {
        if window == nil {
            let size = CGSize(width: 620, height: 480)
            let window = OverlayWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.title = "回收站"
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.isMovableByWindowBackground = true
            window.animationBehavior = .none
            window.collectionBehavior = [.fullScreenAuxiliary]
            let hosting = NSHostingView(rootView: TrashCenterView(onClose: { [weak self] in self?.close() }).environmentObject(model))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.autoresizingMask = [.width, .height]
            window.contentView = hosting
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            hosting.layer?.cornerRadius = DesignTokens.rWindow
            hosting.layer?.cornerCurve = .continuous
            hosting.layer?.masksToBounds = true
            window.setFrame(NSRect(origin: .zero, size: size), display: false)
            self.window = window
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if event.keyCode == 53 || (mods.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "w") {
                    self.close()
                    return nil
                }
                return event
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    /// 关闭回收站窗口并移除键盘监听。
    func close() {
        window?.orderOut(nil)
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    deinit { close() }
}
