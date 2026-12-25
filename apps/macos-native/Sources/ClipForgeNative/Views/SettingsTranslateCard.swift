import SwiftUI

/// 紧凑翻译网关配置卡：目标语言、4 通道启停与顺序、代码注释翻译、并发上限、代理 URL 与过期缓存清理。
struct SettingsTranslateCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var proxyDraft = ""
    @State private var facts: [TranslateChannelKind: String] = [:]
    @State private var probingFacts = false

    private let languages = ["zh-CN", "en", "ja", "ko", "zh-TW"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel("翻译网关")
                Spacer(minLength: 0)
                CFButton(probingFacts ? "探测中…" : "探测通道", height: 23) {
                    Task { await refreshFacts() }
                }
                .disabled(probingFacts)
            }
            .padding(.horizontal, 2)

            PreferenceGroupCard {
                compactRow("目标语言", "翻译目标语言；可被调用方显式覆盖") { languageMenu }
                RowDivider()
                compactRow("代码注释翻译", "保留围栏代码内注释文本送译，代码本身始终遮罩") {
                    TogglePill(isOn: Binding(
                        get: { model.translateConfig.translateCodeComments },
                        set: { model.setTranslateCodeComments($0) }
                    ))
                }
                RowDivider()
                compactRow("并发上限", "1...16 · single_flight 同键合并 · 默认 6") {
                    HStack(spacing: 6) {
                        Text("\(model.translateMaxConcurrency)")
                            .font(.cfMono(11.5, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(CFColor.ink2)
                        Stepper("", value: Binding(
                            get: { model.translateMaxConcurrency },
                            set: { model.setTranslateMaxConcurrency($0) }
                        ), in: 1...16)
                        .labelsHidden()
                    }
                }
                RowDivider()
                compactRow("代理 URL", "远端网关 / 在线通道使用；本机回环始终直连且禁止回环代理") {
                    HStack(spacing: 5) {
                        TextField("可选", text: $proxyDraft, prompt: Text("http://host:port").foregroundColor(CFColor.ink3))
                            .textFieldStyle(.plain)
                            .font(.cfSans(11))
                            .foregroundStyle(CFColor.ink)
                            .padding(.horizontal, 8)
                            .frame(width: 156, height: 25)
                            .background {
                                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(CFColor.well)
                            }
                        CFButton("保存", height: 24) { saveProxy() }
                    }
                }
                RowDivider()
                compactRow("清理过期缓存", "按 TTL \(Int(model.translateConfig.cacheTtlDays)) 天清理 translate_cache") {
                    CFButton("清理", height: 24) { model.pruneExpiredTranslateCache() }
                }
                RowDivider()
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        SectionLabel("通道优先级")
                        Spacer(minLength: 0)
                        Text("从上到下逐档降级 · 可独立启停 / 调整顺序")
                            .font(.cfSans(10))
                            .foregroundStyle(CFColor.ink3)
                            .lineLimit(1)
                    }
                    ForEach(Array(model.translateChannels.enumerated()), id: \.element.id) { index, channel in
                        if index > 0 { RowDivider() }
                        channelRow(channel, index: index, total: model.translateChannels.count)
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .onAppear { proxyDraft = model.appConfig?.proxyUrl ?? "" }
        .onChange(of: model.appConfig?.proxyUrl) { _, newValue in
            proxyDraft = newValue ?? ""
        }
        .task { await refreshFacts() }
    }

    // MARK: - 控件

    private var languageMenu: some View {
        let current = model.translateConfig.targetLang
        let options = languages.contains(current) ? languages : [current] + languages
        return Menu {
            ForEach(options, id: \.self) { lang in
                Button { model.setTranslateTargetLang(lang) } label: {
                    Label(lang, systemImage: current == lang ? "checkmark" : "globe")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(current)
                    .font(.cfMono(11, .semibold))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(CFColor.ink3)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(CFColor.well))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func channelRow(_ channel: TranslateChannelConfig, index: Int, total: Int) -> some View {
        HStack(spacing: 8) {
            ChannelStatusMark(state: channel.enabled ? .ready : .idle)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(channel.kind.title)
                        .font(.cfSans(12, .medium))
                        .foregroundStyle(channel.enabled ? CFColor.ink : CFColor.ink3)
                        .lineLimit(1)
                    if index == 0 {
                        StatusPill(text: "首选", fg: CFColor.blueInk, bg: CFColor.blueSoft)
                    }
                }
                Text(factText(channel))
                    .font(.cfMono(9.5))
                    .foregroundStyle(CFColor.ink2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            SilentStepButton(system: "arrow.up", disabled: index == 0) {
                model.moveTranslateChannel(channel.kind, delta: -1)
            }
            SilentStepButton(system: "arrow.down", disabled: index == total - 1) {
                model.moveTranslateChannel(channel.kind, delta: 1)
            }
            TogglePill(isOn: Binding(
                get: { channel.enabled },
                set: { model.setTranslateChannelEnabled(channel.kind, enabled: $0) }
            ))
        }
        .padding(.vertical, 5)
        .help("\(channel.kind.detail)\n\(facts[channel.kind] ?? "")")
    }

    private func compactRow<Accessory: View>(
        _ title: String,
        _ subtitle: String,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.cfSans(12.5, .medium))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.cfSans(10.5))
                    .foregroundStyle(CFColor.ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.vertical, 7)
    }

    private func factText(_ channel: TranslateChannelConfig) -> String {
        if !channel.enabled { return "已停用 · \(channel.kind.detail)" }
        if let fact = facts[channel.kind] { return fact }
        return channel.kind.detail
    }

    private func saveProxy() {
        let trimmed = proxyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        model.setProxyURL(trimmed.isEmpty ? nil : trimmed)
    }

    @MainActor
    private func refreshFacts() async {
        guard !probingFacts else { return }
        probingFacts = true
        facts = await TranslateGateway.shared.probeChannels()
        probingFacts = false
    }
}

/// 翻译通道上移 / 下移的静默图标按钮。
private struct SilentStepButton: View {
    let system: String
    let disabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(hovering ? CFColor.ink : CFColor.ink2)
                .frame(width: 22, height: 22)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? CFColor.hover : Color.clear)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(CFColor.hairline, lineWidth: 0.6)
                        .allowsHitTesting(false)
                }
        }
        .buttonStyle(NoChromeButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .onHover { hovering = $0 }
    }
}
