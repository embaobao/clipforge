import SwiftUI
import AppKit
import ApplicationServices

// MARK: - 采集与格式（cf.capture.images / files / richText / maxTextChars）

/// 采集与格式：图片 / 文件引用 / 富文本 / 文本上限与默认纯文本粘贴说明。
/// Batch 2 映射 `app-config.json`：`cf.capture.images`、`cf.capture.files`、`cf.capture.richText`、`cf.capture.maxTextChars`。
struct SettingsCaptureSection: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("cf.capture.images") private var captureImages = true
    @AppStorage("cf.capture.files") private var captureFiles = true
    @AppStorage("cf.capture.richText") private var keepRichText = false
    @AppStorage("cf.capture.maxTextChars") private var maxTextChars = 100_000

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(title: "采集与格式", subtitle: "控制哪些剪贴内容入库，以及超长文本与富文本的保存策略。")
            PreferenceGroupCard {
                PreferenceRow(title: "采集图片与缩略图", subtitle: "复制截图或图片时保存缩略图，列表直接预览") { TogglePill(isOn: imagesBinding) }
                RowDivider()
                PreferenceRow(title: "采集文件引用", subtitle: "在 Finder 复制文件时记录路径与文件类型") { TogglePill(isOn: filesBinding) }
                RowDivider()
                PreferenceRow(title: "保留富文本（HTML / RTF）", subtitle: "关闭后仅保留纯文本，减少本地占用") { TogglePill(isOn: richTextBinding) }
                RowDivider()
                PreferenceRow(title: "文本上限", subtitle: "超过上限的剪贴文本仅保留前 \(maxTextLabel)") {
                    HStack(spacing: 8) {
                        Text(maxTextLabel)
                            .font(.cfMono(11, .medium))
                            .foregroundStyle(CFColor.ink2)
                            .frame(width: 58, alignment: .trailing)
                        Slider(
                            value: Binding(get: { Double(maxTextChars) }, set: { maxTextChars = Int($0) }),
                            in: 10_000...500_000,
                            step: 10_000
                        )
                        .frame(width: 150)
                        .tint(CFColor.blue)
                    }
                }
                RowDivider()
                PreferenceRow(title: "图片 OCR 引擎", subtitle: "离线 Vision 零网络；多模态网关使用默认兼容网关与 Keychain Key") {
                    HStack(spacing: 4) {
                        ForEach(OCRMode.allCases) { mode in
                            let active = model.ocrMode == mode
                            Button {
                                model.setOCRMode(mode)
                            } label: {
                                Text(mode.shortTitle)
                                    .font(.cfSans(11.5, active ? .semibold : .medium))
                                    .foregroundStyle(active ? CFColor.ink : CFColor.ink2)
                                    .lineLimit(1)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .background {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(active ? CFColor.elevated : CFColor.well)
                                            .shadow(color: active ? CFColor.shadowSoft : .clear, radius: 3, x: 0, y: 1)
                                    }
                            }
                            .buttonStyle(NoChromeButtonStyle())
                            .help(mode.title)
                        }
                    }
                }
            }
            PreferenceGroupCard {
                PreferenceRow(title: "回贴格式", subtitle: "↵ 按原格式回贴（HTML / RTF / 文件保真）；⇧↵ 剥离样式按纯文本回贴") {
                    StatusPill(text: "↵ 原格式 · ⇧↵ 纯文本", fg: CFColor.blueInk, bg: CFColor.blueSoft)
                }
            }
            SettingsOpenTargetsSection()
        }
    }

    private var maxTextLabel: String {
        let wan = Double(maxTextChars) / 10_000
        return wan == wan.rounded() ? "\(Int(wan)) 万字" : "\(maxTextChars) 字"
    }

    private var imagesBinding: Binding<Bool> {
        Binding(
            get: { model.appConfig?.captureImagesEnabled ?? captureImages },
            set: { value in
                captureImages = value
                _ = model.patchAppConfig(["captureImagesEnabled": value])
            }
        )
    }

    private var filesBinding: Binding<Bool> {
        Binding(
            get: { model.appConfig?.captureFilesEnabled ?? captureFiles },
            set: { value in
                captureFiles = value
                _ = model.patchAppConfig(["captureFilesEnabled": value])
            }
        )
    }

    private var richTextBinding: Binding<Bool> {
        Binding(
            get: { model.appConfig?.captureRichTextEnabled ?? keepRichText },
            set: { value in
                keepRichText = value
                _ = model.patchAppConfig(["captureRichTextEnabled": value])
            }
        )
    }
}

// MARK: - 权限中心（cf.launchAtLogin / cf.sync.reminders / cf.sync.notes）

/// 权限中心：辅助功能 / 提醒事项 / 备忘录自动化红绿灯一览 + 同步开关与开机自启。
/// Batch 2 映射：`cf.launchAtLogin`（SMAppService）、`cf.sync.reminders`、`cf.sync.notes`。
struct SettingsPermissionsSection: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("cf.sync.reminders") private var remindersSyncOn = true
    @AppStorage("cf.sync.notes") private var notesSyncOn = true
    @State private var accessibilityTrusted = AXIsProcessTrusted()
    @State private var launchAtLogin = AutostartService.isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(title: "权限中心", subtitle: "系统权限红绿灯一眼看清：绿色已授权、琥珀待授权、红色已拒绝；点按按钮直达对应系统设置。")
            trafficLights
            PreferenceGroupCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        DotIndicator(ok: accessibilityTrusted)
                        Text("辅助功能（自动回贴）")
                            .font(.cfSans(12.5, .medium))
                            .foregroundStyle(CFColor.ink)
                        Spacer(minLength: 6)
                        StatusPill(text: accessibilityTrusted ? "已授权" : "待授权", fg: accessibilityTrusted ? CFColor.green : CFColor.amber, bg: accessibilityTrusted ? CFColor.greenSoft : CFColor.amberSoft)
                    }
                    Text("点击「请求并自动添加」让系统自动列入 ClipForge；如未出现可拖拽下方图标，或点「+」粘贴路径。")
                        .font(.cfSans(11))
                        .foregroundStyle(CFColor.ink2)
                    AccessibilityGrantView(
                        trusted: accessibilityTrusted,
                        onRefresh: { accessibilityTrusted = AXIsProcessTrusted() },
                        onNotify: { model.showToast($0) }
                    )
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                RowDivider()
                PreferenceRow(title: "提醒事项（EventKit）", subtitle: "EventKit \(model.reminders.statusText) · Todo 双向同步", showsDot: true, dotOk: model.reminders.isAuthorized) {
                    HStack(spacing: 6) {
                        StatusPill(text: remindersBadge.text, fg: remindersBadge.fg, bg: remindersBadge.bg)
                        CFButton(remindersButtonTitle, height: 25) {
                            if model.reminders.isAuthorized { model.refreshRemindersStatus() } else { model.requestRemindersAccess() }
                        }
                    }
                }
                RowDivider()
                PreferenceRow(title: "Apple 备忘录（Automation）", subtitle: "首次归档时由系统弹窗授权；已拒绝可在自动化面板重新开启") {
                    HStack(spacing: 6) {
                        StatusPill(text: "按需授权", fg: CFColor.blueInk, bg: CFColor.blueSoft)
                        CFButton("打开自动化权限", height: 25) {
                            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
                        }
                    }
                }
            }
            PreferenceGroupCard {
                PreferenceRow(title: "双向同步 Apple 提醒事项", subtitle: "专属列表：ClipForge · iCloud 全设备实时同步") { TogglePill(isOn: $remindersSyncOn) }
                RowDivider()
                PreferenceRow(title: "一键归档到 Apple 备忘录", subtitle: "专属文件夹：ClipForge · 记录 ID 幂等更新不重复") { TogglePill(isOn: $notesSyncOn) }
                RowDivider()
                PreferenceRow(title: "开机自启", subtitle: "登录后自动驻留并监听剪贴板（SMAppService · 调试构建安全拒绝）") { TogglePill(isOn: launchBinding) }
            }
        }
        .onAppear {
            accessibilityTrusted = AXIsProcessTrusted()
            model.reminders.refreshStatus()
            launchAtLogin = AutostartService.isEnabled
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityTrusted = AXIsProcessTrusted()
            model.reminders.refreshStatus()
        }
    }

    /// 顶部红绿灯总览：辅助功能 / 提醒事项 / 备忘录自动化。
    private var trafficLights: some View {
        HStack(spacing: 8) {
            trafficChip(title: "辅助功能", state: accessibilityTrusted ? "已授权" : "待授权", color: accessibilityTrusted ? CFColor.green : CFColor.amber)
            trafficChip(title: "提醒事项", state: remindersBadge.text, color: remindersBadge.fg)
            trafficChip(title: "备忘录", state: "按需授权", color: CFColor.blue)
        }
    }

    private func trafficChip(title: String, state: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title).font(.cfSans(11, .medium)).foregroundStyle(CFColor.ink).lineLimit(1)
            Text(state).font(.cfSans(10.5)).foregroundStyle(CFColor.ink2).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well) }
    }

    private var remindersBadge: (text: String, fg: Color, bg: Color) {
        if model.reminders.isAuthorized { return ("已授权", CFColor.green, CFColor.greenSoft) }
        if model.reminders.isDeniedOrRestricted { return ("已拒绝", CFColor.red, CFColor.redSoft) }
        return ("待授权", CFColor.amber, CFColor.amberSoft)
    }

    private var remindersButtonTitle: String {
        if model.reminders.isAuthorized { return "重新检查" }
        if model.reminders.isDeniedOrRestricted { return "打开系统设置" }
        return "申请权限"
    }

    private func openSystemSettings(_ path: String) {
        guard let url = URL(string: path) else { return }
        _ = NSWorkspace.shared.open(url)
    }

    private var launchBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { newValue in
                switch AutostartService.setEnabled(newValue) {
                case .enabled(let method):
                    launchAtLogin = true
                    _ = model.patchAppConfig(["launchAtLogin": true])
                    model.showToast("已开启开机自启（\(method)）")
                case .disabled:
                    launchAtLogin = false
                    _ = model.patchAppConfig(["launchAtLogin": false])
                    model.showToast("已关闭开机自启")
                case .debugBuildUnsupported(let message):
                    launchAtLogin = false
                    model.showToast(message)
                case .failed(let message):
                    launchAtLogin = false
                    model.showToast("开机自启设置失败：\(message)")
                }
            }
        )
    }
}

// MARK: - 隐私与黑名单（cf.privacy.skipSensitive / ignoreConcealed / maskSensitive / appBlacklist）

/// 隐私与黑名单：敏感内容过滤、ConcealedType 自动忽略、列表遮罩与应用黑名单。
/// Batch 2 映射：`cf.privacy.skipSensitive`、`cf.privacy.ignoreConcealed`、`cf.privacy.maskSensitive`、`cf.privacy.appBlacklist`。
struct SettingsPrivacySection: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("cf.privacy.skipSensitive") private var skipSensitive = false
    @AppStorage("cf.privacy.ignoreConcealed") private var ignoreConcealed = true
    @AppStorage("cf.privacy.maskSensitive") private var maskSensitive = true
    @AppStorage("cf.privacy.appBlacklist") private var blacklistRaw = "1Password,Keychain Access,Bitwarden,KeePassXC"
    @State private var newApp = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(title: "隐私与黑名单", subtitle: "敏感内容与密码管理器默认隔离；黑名单应用复制的内容不会写入本地库。")
            PreferenceGroupCard {
                PreferenceRow(title: "敏感内容不入库", subtitle: "开启后命中密钥 / 令牌 / 密码的剪贴内容直接跳过（默认开启）；关闭后仍采集但标记敏感") {
                    TogglePill(isOn: skipSensitiveBinding)
                }
                RowDivider()
                PreferenceRow(title: "忽略隐蔽标记 ConcealedType", subtitle: "检测到 org.nspasteboard.ConcealedType 时不采集") {
                    TogglePill(isOn: $ignoreConcealed)
                }
                RowDivider()
                PreferenceRow(title: "列表中遮罩敏感内容", subtitle: "列表标题以 •••• 显示，进入预览才展示原文") {
                    TogglePill(isOn: maskSensitiveBinding)
                }
            }
            HStack(spacing: 8) {
                SectionLabel("应用黑名单")
                Spacer(minLength: 0)
                TextField("添加应用名…", text: $newApp)
                    .textFieldStyle(.plain)
                    .font(.cfSans(11.5))
                    .foregroundStyle(CFColor.ink)
                    .padding(.horizontal, 9)
                    .frame(width: 140, height: 26)
                    .background { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.well) }
                    .onSubmit(addApp)
                CFButton("添加", height: 26, action: addApp)
                    .disabled(newApp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(newApp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
            }
            .padding(.horizontal, 2)
            PreferenceGroupCard {
                if apps.isEmpty {
                    Text("暂无黑名单应用").font(.cfSans(12)).foregroundStyle(CFColor.ink3).padding(.vertical, 14)
                }
                ForEach(Array(apps.enumerated()), id: \.element) { index, app in
                    if index > 0 { RowDivider() }
                    blacklistRow(app)
                }
            }
        }
    }

    private var apps: [String] {
        blacklistRaw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func blacklistRow(_ app: String) -> some View {
        HStack(spacing: 10) {
            SquircleIconBadge(symbol: icon(for: app), tint: tint(for: app), size: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(app).font(.cfSans(13, .medium)).foregroundStyle(CFColor.ink).lineLimit(1)
                Text("不采集该应用复制的内容").font(.cfSans(11.2)).foregroundStyle(CFColor.ink2).lineLimit(1)
            }
            Spacer(minLength: 8)
            CFButton("移除", kind: .ghost, height: 25) { removeApp(app) }
        }
        .padding(.vertical, 9)
        .frame(minHeight: 48)
    }

    private func icon(for app: String) -> String {
        switch app.lowercased() {
        case "1password": return "key.fill"
        case "keychain access": return "key.horizontal.fill"
        case "bitwarden": return "shield.lefthalf.filled"
        case "keepassxc": return "lock.fill"
        default: return "app.badge"
        }
    }

    private func tint(for app: String) -> Color {
        switch app.lowercased() {
        case "1password": return Color(cfHex: "0071E3")
        case "keychain access": return Color(cfHex: "64748B")
        case "bitwarden": return Color(cfHex: "175DDC")
        case "keepassxc": return Color(cfHex: "16A34A")
        default: return Color(cfHex: "5856D6")
        }
    }

    private func addApp() {
        let name = newApp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !apps.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            newApp = ""
            return
        }
        blacklistRaw = (apps + [name]).joined(separator: ",")
        syncExcludedBundles()
        newApp = ""
    }

    private func removeApp(_ app: String) {
        blacklistRaw = apps.filter { $0 != app }.joined(separator: ",")
        syncExcludedBundles()
    }

    /// 把应用名黑名单映射为 bundle id 并写回 appConfig（未知名称仍由监听器按应用名匹配）。
    private func syncExcludedBundles() {
        let mapped = apps.compactMap { ClipboardPrivacy.knownBundleID(forAppName: $0) }
        _ = model.patchAppConfig(["excludedBundleIds": mapped])
    }

    private var skipSensitiveBinding: Binding<Bool> {
        Binding(
            get: { !(model.appConfig?.captureSensitiveEnabled ?? skipSensitive) },
            set: { skip in
                skipSensitive = skip
                let captureSensitive = !skip
                UserDefaults.standard.set(captureSensitive, forKey: "cf.captureSensitiveEnabled")
                _ = model.patchAppConfig(["captureSensitiveEnabled": captureSensitive])
            }
        )
    }

    private var maskSensitiveBinding: Binding<Bool> {
        Binding(
            get: { model.appConfig?.privacyMaskSensitive ?? maskSensitive },
            set: { value in
                maskSensitive = value
                _ = model.patchAppConfig(["privacyMaskSensitive": value])
            }
        )
    }
}

// MARK: - 存储与备份（cf.storage.maxItems / trashDays / dailyBackup）

/// 存储与备份：保留上限、回收站保留天数、每日自动备份与回收站 / 备份 / JSON 操作行。
/// Batch 2 映射：`cf.storage.maxItems`、`cf.storage.trashDays`、`cf.storage.dailyBackup`。
struct SettingsStorageSection: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("cf.storage.maxItems") private var maxItems = 5000
    @AppStorage("cf.storage.trashDays") private var trashDays = 30
    @AppStorage("cf.storage.dailyBackup") private var dailyBackup = true

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(title: "存储与备份", subtitle: "控制本地剪贴库容量与回收站保留；每日自动备份仅保留最近 7 份。")
            PreferenceGroupCard {
                PreferenceRow(title: "保留上限", subtitle: "超过上限时自动清理最旧的非收藏条目") {
                    HStack(spacing: 8) {
                        Text("\(maxItemsBinding.wrappedValue) 条").font(.cfMono(11.5, .medium)).foregroundStyle(CFColor.ink2)
                        Stepper("", value: maxItemsBinding, in: 500...50_000, step: 500).labelsHidden()
                    }
                }
                RowDivider()
                PreferenceRow(title: "回收站保留天数", subtitle: "过期后自动永久删除；可在回收站中恢复") {
                    HStack(spacing: 8) {
                        Text("\(trashDaysBinding.wrappedValue) 天").font(.cfMono(11.5, .medium)).foregroundStyle(CFColor.ink2)
                        Stepper("", value: trashDaysBinding, in: 1...365, step: 1).labelsHidden()
                    }
                }
                RowDivider()
                PreferenceRow(title: "每日自动备份", subtitle: "每天首次启动自动导出，仅保留最近 7 份") {
                    TogglePill(isOn: dailyBackupBinding)
                }
            }
            PreferenceGroupCard {
                PreferenceRow(title: "打开回收站", subtitle: "查看已删除条目并恢复") {
                    CFButton("打开", height: 25) {
                        model.openTrashWindow()
                    }
                }
                RowDivider()
                PreferenceRow(title: "立即备份", subtitle: "导出当前剪贴库与设置为 JSON 快照") {
                    CFButton("立即备份", height: 25) {
                        model.backupNow()
                    }
                }
                RowDivider()
                PreferenceRow(title: "导出 JSON", subtitle: "导出全部剪贴条目、分组与片段") {
                    CFButton("导出", height: 25) {
                        model.exportClipsJSON()
                    }
                }
                RowDivider()
                PreferenceRow(title: "导入 JSON", subtitle: "从备份文件恢复，重复条目自动跳过") {
                    CFButton("导入", height: 25) {
                        model.importClipsJSON()
                    }
                }
                RowDivider()
                PreferenceRow(title: "立即清理超额与过期", subtitle: "按上方上限与回收站天数清理；收藏永久豁免") {
                    CFButton("清理", height: 25) {
                        model.cleanupClipsNow()
                    }
                }
            }
        }
    }

    private var maxItemsBinding: Binding<Int> {
        Binding(
            get: { model.appConfig?.maxStoredItems ?? maxItems },
            set: { value in
                maxItems = value
                _ = model.patchAppConfig(["maxStoredItems": value])
            }
        )
    }

    private var trashDaysBinding: Binding<Int> {
        Binding(
            get: { model.appConfig?.trashRetentionDays ?? trashDays },
            set: { value in
                trashDays = value
                _ = model.patchAppConfig(["trashRetentionDays": value])
            }
        )
    }

    private var dailyBackupBinding: Binding<Bool> {
        Binding(
            get: { model.appConfig?.autoBackupEnabled ?? dailyBackup },
            set: { value in
                dailyBackup = value
                _ = model.patchAppConfig(["autoBackupEnabled": value])
            }
        )
    }
}
