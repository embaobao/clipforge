import AppKit

private let cfMainOriginXKey = "cf.lastMainOriginX"
private let cfMainOriginYKey = "cf.lastMainOriginY"

/// 主面板定位（跟随鼠标 / 居中 / 记忆位置）与丝滑可打断显隐动效；全部尊重 accessibilityReduceMotion。
extension PanelManager {
    /// 系统是否开启「减弱动态效果」。
    var reduceMotionEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// 读取上次保存的主面板原点。
    func loadStoredMainOrigin() -> CGPoint? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: cfMainOriginXKey) != nil,
              defaults.object(forKey: cfMainOriginYKey) != nil else { return nil }
        return CGPoint(
            x: defaults.double(forKey: cfMainOriginXKey),
            y: defaults.double(forKey: cfMainOriginYKey)
        )
    }

    /// 记录主面板位置（供「记忆位置」模式与下次启动恢复）。
    func persistMainOrigin(_ origin: CGPoint) {
        lastMainOrigin = origin
        UserDefaults.standard.set(Double(origin.x), forKey: cfMainOriginXKey)
        UserDefaults.standard.set(Double(origin.y), forKey: cfMainOriginYKey)
    }

    /// 按当前唤起位置计算主面板目标 frame，严格 clamp 在目标屏幕可见区内。
    func targetMainFrame() -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = screenForPlacement(mouse: mouse)
        let visible = screen?.visibleFrame ?? visibleFrame()
        let origin = computeMainPanelOrigin(
            placement: model.panelPlacement,
            mouseLocation: mouse,
            visibleFrame: visible,
            panelSize: DesignTokens.mainSize,
            lastOrigin: loadStoredMainOrigin()
        )
        return NSRect(origin: origin, size: DesignTokens.mainSize)
    }

    /// 选择定位基准屏幕：跟随鼠标取鼠标所在屏；记忆位置取上次位置所在屏；居中取主屏。
    private func screenForPlacement(mouse: CGPoint) -> NSScreen? {
        let fallback = NSScreen.main ?? NSScreen.screens.first
        switch model.panelPlacement {
        case .followMouse:
            return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? fallback
        case .remember:
            guard let origin = loadStoredMainOrigin() else { return fallback }
            let center = CGPoint(
                x: origin.x + DesignTokens.mainSize.width / 2,
                y: origin.y + DesignTokens.mainSize.height / 2
            )
            return NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? fallback
        case .center:
            return fallback
        }
    }

    /// 极速可打断入场：直接落最终 frame（零 `setFrame` 位移动画，避免毛玻璃每帧重合成）；
    /// 首次从隐藏变为可见时仅做 0.05s 纯 GPU `alpha` 切入，已可见或 reduceMotion 直接直出。
    func presentMainPanel(_ main: FloatingPanel, target: NSRect) {
        mainHideGeneration += 1
        let wasVisible = main.isVisible
        if main.frame != target {
            main.setFrame(target, display: wasVisible)
        }
        if reduceMotionEnabled || wasVisible {
            main.alphaValue = 1
            main.makeKeyAndOrderFront(nil)
            return
        }
        main.alphaValue = 0
        main.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.05
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            main.animator().alphaValue = 1
        }
    }

    /// 主面板 0ms 即时收起：直接 orderOut 并复位 alpha，无拖影、零等待。
    func hideMainPanel(animated: Bool) {
        _ = animated
        mainHideGeneration += 1
        model.dismissPromptPalette()
        guard let main = mainPanel else { return }
        if main.isVisible { main.orderOut(nil) }
        main.alphaValue = 1
    }

    /// Companion 极速展开：直接落最终 `anchor.frame`（无 `setFrame` 动画），首次出现仅做 0.09s 纯 GPU `alpha` 淡入。
    func presentCompanion(_ companion: FloatingPanel, anchor: CompanionAnchor, animated: Bool) {
        companionHideGeneration += 1
        let shouldAnimate = animated && !reduceMotionEnabled
        let wasVisible = companion.isVisible
        if companion.frame != anchor.frame {
            companion.setFrame(anchor.frame, display: wasVisible)
        }
        if !wasVisible {
            companion.alphaValue = shouldAnimate ? 0 : 1
            if mainPanel?.isVisible == true {
                companion.orderFront(nil)
            } else {
                companion.orderFrontRegardless()
            }
            if shouldAnimate {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.09
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    companion.animator().alphaValue = 1
                }
            }
            return
        }
        companion.alphaValue = 1
    }

    /// Companion 0ms 即时收起：直接 orderOut 并复位 alpha，按需预置 frame。
    func dismissCompanion(_ companion: FloatingPanel, anchor: CompanionAnchor, animated: Bool) {
        _ = animated
        companionHideGeneration += 1
        if companion.isVisible { companion.orderOut(nil) }
        companion.alphaValue = 1
        if companion.frame != anchor.frame { companion.setFrame(anchor.frame, display: false) }
    }
}
