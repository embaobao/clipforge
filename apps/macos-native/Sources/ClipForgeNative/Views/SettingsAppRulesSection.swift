import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 设置页「按应用规则」卡片：为指定应用配置「不采集 / 纯文本回贴 / 禁用热键」，精确匹配优先于 `*` 通配前缀。
/// 自包含：`@State` 读写 `AppRulesStore`，变更经 `onRulesChanged` 通知宿主刷新监听 / 热键快照，不依赖 `AppModel`；
/// 「选择应用…」走 `NSOpenPanel` 选 `.app`，「推荐预设」一键添加，手工输入支持 `com.example.*` 通配。
struct SettingsAppRulesSection: View {
    /// 规则持久化（默认共享实例，可注入独立 suite 便于预览 / 测试）。
    var store = AppRulesStore.shared
    /// 规则变化回调（参数为最新完整规则列表）。
    var onRulesChanged: ([AppRule]) -> Void = { _ in }

    @State private var rules: [AppRule] = []
    /// bundleID → 18pt 图标；未安装 / 通配规则保持 nil（行内 SF Symbol 兜底）。
    @State private var icons: [String: NSImage] = [:]
    @State private var manualID = ""
    @State private var errorText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SectionLabel("按应用规则").padding(.horizontal, 2)
            Text("为指定应用单独设置：复制内容不入库、回贴时剥离样式只写纯文本、前台时跳过全局热键。")
                .font(.cfSans(11.2))
                .foregroundStyle(CFColor.ink2)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
            toolbar
            if !errorText.isEmpty { errorRow }
            PreferenceGroupCard {
                if rules.isEmpty {
                    Text("暂无规则：可从「选择应用…」、推荐预设或手工输入添加")
                        .font(.cfSans(12))
                        .foregroundStyle(CFColor.ink3)
                        .padding(.vertical, 14)
                }
                ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                    if index > 0 { RowDivider() }
                    ruleRow(rule)
                }
            }
        }
        .onAppear(perform: reload)
    }

    // MARK: - 工具条：预设 / 选择应用 / 手工输入

    private var toolbar: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(AppRulesStore.suggestedPresets) { preset in
                    Button("\(preset.appName) · \(purpose(preset))") {
                        commit(AppRulesStore.upsert(preset, into: rules))
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text("推荐预设").font(.cfSans(11.5, .medium))
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold))
                }
                .foregroundStyle(CFColor.ink)
                .padding(.horizontal, 11)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("一键添加常见应用规则")
            CFButton("选择应用…", height: 26) { pickApp() }
            Spacer(minLength: 0)
            TextField("", text: $manualID, prompt: Text(verbatim: "手工输入 bundleID，如 com.example.*"))
                .textFieldStyle(.plain)
                .font(.cfMono(11))
                .foregroundStyle(CFColor.ink)
                .padding(.horizontal, 9)
                .frame(width: 232, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.well))
                .onSubmit(addManual)
                .onChange(of: manualID) { _, _ in errorText = "" }
            CFButton("添加", height: 26, action: addManual)
        }
        .padding(.horizontal, 2)
    }

    /// 手工输入校验失败的就地红色提示。
    private var errorRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(CFColor.red)
            Text(errorText)
                .font(.cfSans(11, .medium))
                .foregroundStyle(CFColor.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 2)
    }

    // MARK: - 规则行

    private func ruleRow(_ rule: AppRule) -> some View {
        HStack(spacing: 12) {
            icon(for: rule)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.appName.isEmpty ? rule.bundleID : rule.appName)
                    .font(.cfSans(13, .medium))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                if !rule.appName.isEmpty, rule.appName != rule.bundleID {
                    Text(rule.bundleID)
                        .font(.cfMono(10.5))
                        .foregroundStyle(CFColor.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                chip("不采集", help: "在该应用内复制的内容不入库", on: rule.ignoreCapture, fg: CFColor.red, soft: CFColor.redSoft) {
                    update(id: rule.id, set: !rule.ignoreCapture, for: \.ignoreCapture)
                }
                chip("纯文本", help: "向该应用回贴时剥离样式", on: rule.forcePlainTextPaste, fg: CFColor.blueInk, soft: CFColor.blueSoft) {
                    update(id: rule.id, set: !rule.forcePlainTextPaste, for: \.forcePlainTextPaste)
                }
                chip("禁热键", help: "该应用在前台时跳过全局唤起热键", on: rule.disableHotKey, fg: CFColor.amber, soft: CFColor.amberSoft) {
                    update(id: rule.id, set: !rule.disableHotKey, for: \.disableHotKey)
                }
            }
            TogglePill(isOn: Binding(
                get: { rule.enabled },
                set: { update(id: rule.id, set: $0, for: \.enabled) }
            ))
            CFButton("删除", kind: .ghost, height: 25) { commit(AppRulesStore.remove(id: rule.id, from: rules)) }
        }
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .opacity(rule.enabled ? 1 : 0.55)
    }

    /// 语义开关胶囊：激活用语义色（红 = 不采集 / 蓝 = 纯文本 / 琥珀 = 禁热键），未激活为中性底。
    private func chip(_ title: String, help: String, on: Bool, fg: Color, soft: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            StatusPill(text: title, fg: on ? fg : CFColor.ink2, bg: on ? soft : CFColor.well)
        }
        .buttonStyle(NoChromeButtonStyle())
        .help(help)
    }

    /// 真实应用图标；未安装 / 通配规则用轻量 SF Symbol 兜底。
    @ViewBuilder
    private func icon(for rule: AppRule) -> some View {
        Group {
            if let image = icons[rule.bundleID] {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "app")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(CFColor.ink3)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }

    // MARK: - 读写（所有修改经 commit 单一出口）

    /// 更新状态 → 持久化 → 刷新图标 → 清除提示 → 通知宿主。
    private func commit(_ updated: [AppRule]) {
        rules = updated
        store.save(updated)
        refreshIcons()
        errorText = ""
        onRulesChanged(updated)
    }

    private func reload() {
        rules = store.load()
        refreshIcons()
    }

    /// 按 id 改写单个布尔字段并刷新 updatedAt；其余规则原样保留。
    private func update(id: String, set value: Bool, for keyPath: WritableKeyPath<AppRule, Bool>) {
        commit(rules.map { rule in
            guard rule.id == id else { return rule }
            var next = rule
            next[keyPath: keyPath] = value
            next.updatedAt = Date()
            return next
        })
    }

    /// 按 bundleID 解析真实应用图标（`urlForApplication` + 18pt 重绘）；未安装 / 通配规则保持 nil。
    private func refreshIcons() {
        for rule in rules where icons[rule.bundleID] == nil {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rule.bundleID) else { continue }
            icons[rule.bundleID] = AppIconCache.render(NSWorkspace.shared.icon(forFile: url.path), size: 18)
        }
    }

    // MARK: - 添加

    /// `NSOpenPanel` 选取 `.app`：经 Info.plist 提取 bundleID 与显示名。
    private func pickApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let rule = AppRulesStore.ruleFromAppURL(url) else {
            errorText = "无法读取所选应用的 bundleID，请选择标准 .app 应用包"
            return
        }
        commit(AppRulesStore.upsert(rule, into: rules))
    }

    /// 手工输入：校验模式（`*` 仅可作结尾通配）；已安装应用自动补全显示名，否则以 bundleID 为名。
    private func addManual() {
        let input = manualID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AppRuleMatcher.isValidPattern(input) else {
            errorText = "请输入有效 bundleID（如 com.apple.Terminal）；通配只支持结尾 *（如 com.example.*）"
            return
        }
        let bundleID = AppRuleMatcher.normalizeBundleID(input)
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .flatMap { AppRulesStore.ruleFromAppURL($0) }
        manualID = ""
        commit(AppRulesStore.upsert(installed ?? AppRule(bundleID: bundleID, appName: bundleID), into: rules))
    }

    /// 预设用途摘要（菜单项副标题）：命中的语义开关以「 / 」连接。
    private func purpose(_ rule: AppRule) -> String {
        [rule.ignoreCapture ? "不采集" : nil,
         rule.forcePlainTextPaste ? "纯文本" : nil,
         rule.disableHotKey ? "禁热键" : nil]
            .compactMap { $0 }
            .joined(separator: " / ")
    }
}
