import SwiftUI

/// Companion 外壳：极简顶栏（类型徽章 + #标签 + 悬浮图钉 + 关闭）+ 预览 / 编辑 / 优化三态 + 底栏。
struct CompanionView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredTab: CompanionMode?

    var body: some View {
        GlassWindowShell(blurRadius: model.blurPx) {
            VStack(spacing: 0) {
                header
                tabs
                if let clip = model.displayedCompanionClip {
                    switch model.companionMode {
                    case .preview:
                        CompanionPreviewPane(clip: clip)
                    case .edit:
                        CompanionEditPane(clip: clip)
                    case .dispatch:
                        CompanionDispatchPane(clip: clip)
                    }
                } else {
                    Spacer(minLength: 0)
                }
                footer
            }
        }
        .overlay(alignment: .bottom) {
            // 吐司单面板路由：仅当 Companion 为 key 窗口时在此渲染，否则由主面板渲染（二者互斥，绝不重复）
            if model.toastOnCompanion {
                UndoToastBanner()
                    .padding(.horizontal, 16)
                    .padding(.bottom, DesignTokens.footHeight + 10)
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.toastOnCompanion)
        .overlay {
            if model.showGroupPicker && model.overlayHostOnCompanion {
                GroupPickerOverlay()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(30)
            }
        }
        .overlay {
            if model.showShortcutHelp && model.overlayHostOnCompanion {
                ShortcutHelpOverlay()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(31)
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.showShortcutHelp)
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.showGroupPicker)
    }

    // MARK: - 极简顶栏

    private var header: some View {
        HStack(spacing: 8) {
            if let clip = model.displayedCompanionClip {
                ClipTypeGlyph(kind: clip.kindBadge)
                ForEach(Array(clip.tags.prefix(2)), id: \.self) { tag in
                    Text("#\(tag)")
                        .font(.cfSans(10.5, .medium))
                        .foregroundStyle(CFColor.ink2)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(CFColor.well))
                }
                if clip.isSensitive {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CFColor.amber)
                        .help("含疑似敏感信息")
                }
            }
            Spacer(minLength: 4)
            Button {
                model.togglePinnedRef()
            } label: {
                Image(systemName: model.pinnedRef ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(model.pinnedRef ? CFColor.ink : CFColor.ink3)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(model.pinnedRef ? CFColor.wellStrong : Color.clear))
            }
            .buttonStyle(NoChromeButtonStyle())
            .help("悬浮参考 ⌘⇧P")
            CFButton("✕", kind: .ghost, height: 26) {
                model.companionOpen = false
            }
            .help("关闭 ⌘W")
        }
        .padding(.top, 12)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    // MARK: - 三态 tab

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(Array(CompanionMode.allCases.enumerated()), id: \.element) { index, mode in
                let active = model.companionMode == mode
                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.ease) {
                        model.companionMode = mode
                    }
                    if mode == .dispatch {
                        NotificationCenter.default.post(name: .cfFocusDispatchInput, object: nil)
                    } else if mode == .edit {
                        NotificationCenter.default.post(name: .cfBeginNoteEditing, object: nil)
                    }
                } label: {
                    // 极轻键位提示：1 / 2 / 3 直达三态
                    HStack(spacing: 4) {
                        Text("\(index + 1)")
                            .font(.cfMono(8.5, .semibold))
                            .foregroundStyle(CFColor.ink3)
                        Text(mode.title)
                            .font(.cfSans(11.5, active ? .semibold : .medium))
                            .foregroundStyle(active ? CFColor.ink : CFColor.ink2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(active ? CFColor.wellStrong : (hoveredTab == mode ? CFColor.hover : Color.clear))
                    }
                }
                .buttonStyle(NoChromeButtonStyle())
                .help("\(index + 1) 切换到\(mode.title)")
                .onHover { hovering in
                    if hovering {
                        hoveredTab = mode
                    } else if hoveredTab == mode {
                        hoveredTab = nil
                    }
                }
                .animation(DesignTokens.easeFast, value: hoveredTab)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - 底栏

    private var footer: some View {
        HStack(spacing: 0) {
            Text(footerHint)
                .font(.cfSans(10.5))
                .foregroundStyle(CFColor.ink3)
            Spacer()
            CFButton("复制 ⌘C", kind: .primary) {
                model.copyDisplayedClip()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: DesignTokens.footHeight)
        .background(LinearGradient(colors: [CFColor.well, Color.clear], startPoint: .bottom, endPoint: .top))
    }

    /// 底栏左侧按三态给出最关键的 1 行键位提示（完整速查见 ⌘/）。
    private var footerHint: String {
        switch model.companionMode {
        case .preview: return "1/2/3 切换 · ↑↓ 选择 · ↵ 执行"
        case .edit: return "⌘S 保存 · Esc 回预览"
        case .dispatch: return "⌥1–4 模板 · ⌃←→ 版本 · ⌘↵ 回贴"
        }
    }
}

/// 预览态：全文卡片 + 可点即复制的提取字段 + 紧贴底部的 1 行 `<1ms` 剪贴板快捷动作胶囊。
/// ↑↓ / JK 在「提取字段 + 快捷动作」间循环高亮（柔和蓝焦点环），↵ 执行高亮项。
struct CompanionPreviewPane: View {
    let clip: ClipItem
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredField: String?
    @State private var ocrText: String?
    @State private var isOCRing = false

    private var isMono: Bool {
        clip.kind == "CODE" || clip.kind == "JSON"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    previewContent
                }
                // 键盘焦点环移到可视区外的字段时滚动到中央
                .onChange(of: model.companionFocusTarget) { _, target in
                    guard case .field(let index) = target else { return }
                    withAnimation(reduceMotion ? nil : DesignTokens.easeFast) {
                        proxy.scrollTo("cf-field-\(index)", anchor: .center)
                    }
                }
            }
            quickActionBar
        }
        .onChange(of: clip.id) { _, _ in
            ocrText = nil
            isOCRing = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .cfRunCompanionOCR)) { _ in
            if !isOCRing { runOCR() }
        }
    }

    private var previewContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let image = ClipMediaStore.loadImage(for: clip) {
                imageCard(image)
            }
            if clip.isSensitive {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 10, weight: .semibold))
                    Text("含疑似敏感信息 · 可点底部「脱敏」后再复制")
                        .font(.cfSans(10.5, .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(CFColor.amber)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(CFColor.amberSoft)
                }
            }
            Text(RichText.highlight(clip.content))
                .font(isMono ? .cfMono(12, .regular) : .cfSans(12.8, .regular))
                .lineSpacing(isMono ? 3.5 : 4.8)
                .foregroundStyle(CFColor.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background {
                    RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                        .fill(CFColor.well)
                }
            if !clip.fields.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel("提取字段 · ↑↓ 选择 · ↵ 复制")
                        .padding(.horizontal, 2)
                    ForEach(Array(clip.fields.enumerated()), id: \.element.id) { index, field in
                        FieldExtractRow(
                            field: field,
                            isFocused: model.companionFocusTarget == .field(index),
                            hovered: hoveredField == field.id
                        ) {
                            model.copyField(at: index)
                        }
                        .id("cf-field-\(index)")
                        .onHover { hovering in
                            if hovering {
                                hoveredField = field.id
                            } else if hoveredField == field.id {
                                hoveredField = nil
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 图片条目：240px 圆角缩略图 + 一键 Vision OCR（结果可复制或追加到编辑）。
    private func imageCard(_ image: NSImage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 150)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            HStack(spacing: 6) {
                CFButton(isOCRing ? "识别中…" : "识别文字 · O", height: 25) { runOCR() }
                    .disabled(isOCRing)
                    .opacity(isOCRing ? 0.6 : 1)
                CFButton("引擎：\(model.ocrMode.shortTitle)", kind: .ghost, height: 25) {
                    model.setOCRMode(model.ocrMode == .visionOffline ? .multimodalGateway : .visionOffline)
                }
                .help("点击切换 OCR 引擎：\(model.ocrMode.title)（也可在设置 → 采集与格式中修改）")
                Spacer(minLength: 0)
            }
            if let ocrText, !ocrText.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ocrText)
                        .font(.cfSans(11.5))
                        .foregroundStyle(CFColor.ink)
                        .lineLimit(6)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        CFButton("复制文字", height: 24) {
                            _ = model.copyToPasteboardMarked(ocrText)
                            model.showToast("已复制 OCR 文字")
                        }
                        CFButton("追加到编辑", height: 24) {
                            model.appendOCRText(ocrText, to: clip.id)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.elevated))
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.well))
    }

    private func runOCR() {
        guard let imageFile = clip.imageFile else { return }
        isOCRing = true
        Task { @MainActor in
            ocrText = await model.recognizeImageText(imageFile: imageFile)
            isOCRing = false
        }
    }

    /// 紧贴底部的 1 行 `<1ms` 剪贴板快捷操作胶囊：点击秒拷 / 收藏；↑↓ 可循环高亮（自动滚入可视区），↵ 执行。
    private var quickActionBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("<1ms")
                        .font(.cfMono(8.5, .semibold))
                        .foregroundStyle(CFColor.ink3)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(CFColor.well))
                    ForEach(ClipQuickAction.allCases) { action in
                        quickActionCapsule(action)
                            .id(action)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
            .onChange(of: model.companionFocusTarget) { _, target in
                guard case .action(let action) = target else { return }
                withAnimation(reduceMotion ? nil : DesignTokens.easeFast) {
                    proxy.scrollTo(action, anchor: .center)
                }
            }
        }
        .background(LinearGradient(colors: [CFColor.well, Color.clear], startPoint: .bottom, endPoint: .top))
    }

    /// 单颗快捷动作胶囊：仅 T / F 两个单键动作带极轻键位提示，焦点环落点时浅蓝底 + 蓝字。
    private func quickActionCapsule(_ action: ClipQuickAction) -> some View {
        let activeFavorite = action == .favorite && clip.isFavorite
        let focused = model.companionFocusTarget == .action(action)
        return Button {
            model.performQuickAction(action, clip: clip)
        } label: {
            HStack(spacing: 3) {
                if action == .favorite {
                    Image(systemName: clip.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 9, weight: .medium))
                }
                Text(action.title)
                    .font(.cfSans(10.5, .medium))
                    .lineLimit(1)
                if let hint = action.singleKeyHint {
                    Text(hint)
                        .font(.cfMono(8.5, .semibold))
                        .foregroundStyle(CFColor.ink3)
                }
            }
            .foregroundStyle(activeFavorite ? CFColor.star : (focused ? CFColor.blueInk : CFColor.ink2))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(focused ? CFColor.blueSoft : CFColor.well))
            .overlay {
                CompanionFocusRing(isOn: focused, shape: Capsule(style: .continuous))
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(PressScaleStyle(scale: 0.95))
        .help(action.help)
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: focused)
    }
}

private struct FieldExtractRow: View {
    let field: ClipField
    /// 键盘焦点环落点（↑↓ / JK 移动）：柔和蓝描边 + 浅蓝底。
    let isFocused: Bool
    let hovered: Bool
    let onTap: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(field.k)
                        .font(.cfMono(9.5, .semibold))
                        .tracking(0.76)
                        .foregroundStyle(CFColor.ink3)
                        .lineLimit(1)
                    Text(field.v)
                        .font(.cfMono(12.5, .medium))
                        .foregroundStyle(CFColor.ink)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                KeyCap("↵")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isFocused ? CFColor.blueSoft : (hovered ? CFColor.wellStrong : CFColor.well))
            }
            .overlay {
                CompanionFocusRing(isOn: isFocused, shape: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(NoChromeButtonStyle())
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: isFocused)
    }
}

/// 详情页键盘焦点描边：清晰克制的柔和蓝色 1.5pt 描边，仅在焦点落点处显现。
private struct CompanionFocusRing<RingShape: InsettableShape>: View {
    let isOn: Bool
    let shape: RingShape

    var body: some View {
        shape
            .strokeBorder(CFColor.blue.opacity(0.55), lineWidth: 1.5)
            .opacity(isOn ? 1 : 0)
            .allowsHitTesting(false)
    }
}
