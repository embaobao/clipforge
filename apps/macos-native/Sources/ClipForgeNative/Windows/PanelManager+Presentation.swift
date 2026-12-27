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

    /// 超顺滑可打断入场：alpha 0→1 + 起始 y-8 → 目标 y，0.15s 贝塞尔（与动作条 y-6 → y 同向同步入场）；reduceMotion 直接直出。
    func presentMainPanel(_ main: FloatingPanel, target: NSRect) {
        mainHideGeneration += 1
        if reduceMotionEnabled {
            main.alphaValue = 1
            main.setFrame(target, display: true)
            main.makeKeyAndOrderFront(nil)
            return
        }
        if main.isVisible {
            main.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                main.animator().setFrame(target, display: true)
                main.animator().alphaValue = 1
            }
            return
        }
        var start = target
        start.origin.y -= 8
        main.alphaValue = 0
        main.setFrame(start, display: false)
        main.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            main.animator().setFrame(target, display: true)
            main.animator().alphaValue = 1
        }
    }

    /// 主面板收起：0.12s 轻淡出后 orderOut；新唤起通过代际号打断收起，避免闪烁。
    func hideMainPanel(animated: Bool) {
        guard let main = mainPanel, main.isVisible else { return }
        model.dismissPromptPalette()
        mainHideGeneration += 1
        let generation = mainHideGeneration
        guard animated && !reduceMotionEnabled else {
            main.orderOut(nil)
            main.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            main.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak main] in
            guard let self, let main, self.mainHideGeneration == generation else { return }
            main.orderOut(nil)
            main.alphaValue = 1
        })
    }

    /// Companion 展开：首次从主面板边缘滑出 10pt + alpha 0→1（0.20s）；已显示则平滑形变重排。
    func presentCompanion(_ companion: FloatingPanel, anchor: CompanionAnchor, animated: Bool) {
        companionHideGeneration += 1
        let shouldAnimate = animated && !reduceMotionEnabled
        if !companion.isVisible {
            if shouldAnimate {
                var start = anchor.frame
                start.origin.x += anchor.flipped ? 10 : -10
                companion.alphaValue = 0
                companion.setFrame(start, display: false)
            } else {
                companion.alphaValue = 1
                companion.setFrame(anchor.frame, display: true)
            }
            if mainPanel?.isVisible == true {
                companion.orderFront(nil)
            } else {
                companion.orderFrontRegardless()
            }
            if shouldAnimate {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.20
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    companion.animator().setFrame(anchor.frame, display: true)
                    companion.animator().alphaValue = 1
                }
            }
            return
        }
        companion.alphaValue = 1
        guard companion.frame != anchor.frame else { return }
        if shouldAnimate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.20
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                companion.animator().setFrame(anchor.frame, display: true)
            }
        } else {
            companion.setFrame(anchor.frame, display: true)
        }
    }

    /// Companion 收起：干净淡出后 orderOut；中途重新展开时代际号自动取消收起。
    func dismissCompanion(_ companion: FloatingPanel, anchor: CompanionAnchor, animated: Bool) {
        // 已在淡出中：保持当前动画，避免重复启动造成闪烁。
        if companion.isVisible, companion.alphaValue > 0.01, companion.alphaValue < 0.99, animated { return }
        companionHideGeneration += 1
        let generation = companionHideGeneration
        guard companion.isVisible else {
            companion.alphaValue = 1
            if companion.frame != anchor.frame { companion.setFrame(anchor.frame, display: false) }
            return
        }
        guard animated && !reduceMotionEnabled else {
            companion.orderOut(nil)
            companion.alphaValue = 1
            if companion.frame != anchor.frame { companion.setFrame(anchor.frame, display: false) }
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            companion.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak companion] in
            guard let self, let companion, self.companionHideGeneration == generation else { return }
            companion.orderOut(nil)
            companion.alphaValue = 1
            if companion.frame != anchor.frame { companion.setFrame(anchor.frame, display: false) }
        })
    }
}
