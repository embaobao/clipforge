import SwiftUI

/// 设置中心按需弹层：添加 / 编辑在线网关 / 编辑分组规则 / 编辑提示词模板。
enum SettingsModal: Identifiable {
    case addGateway
    case editGateway(GatewayConfigModel)
    case editGroup(ClipGroup)
    case addPreset
    case editPreset(PromptPresetModel)

    var id: String {
        switch self {
        case .addGateway: return "add-gateway"
        case .editGateway(let gateway): return "edit-gateway-\(gateway.id)"
        case .editGroup(let group): return "group-\(group.id)"
        case .addPreset: return "add-preset"
        case .editPreset(let preset): return "preset-\(preset.id)"
        }
    }
}

// MARK: - 自定义弹层（避免系统 Sheet 浮在无框玻璃窗口上的视觉割裂）

/// 设置中心自定义弹层容器：暗色遮罩 + 抬升卡片，Esc 由 SettingsCenterView 同步关闭。
struct SettingsModalLayer: View {
    @Binding var modal: SettingsModal?
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var name = ""
    @State private var modelName = ""
    @State private var url = ""
    @State private var apiKey = ""
    @State private var requiresKey = true
    @State private var selectedPresetID = "deepseek"
    @State private var fetchedModels: [String] = []
    @State private var testPhase: GatewayProbePhase = .idle
    @State private var testingModels = false
    @State private var rule = ""
    @State private var presetId = ""
    @State private var presetLabel = ""
    @State private var presetDescription = ""
    @State private var presetKind: PromptPresetKind = .optimize
    @State private var presetSystemPrompt = ""
    @State private var presetSupportsCustom = true

    private var canSavePreset: Bool {
        !presetId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !presetLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !presetSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var editingGateway: GatewayConfigModel? {
        if case .editGateway(let gateway) = modal { return gateway }
        return nil
    }
    private var currentPreset: GatewayPreset? { GatewayPresets.preset(id: selectedPresetID) }
    private var candidateModels: [String] {
        var list = GatewayPresets.candidateModels(fetched: fetchedModels, preset: currentPreset)
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !list.contains(trimmed) { list.insert(trimmed, at: 0) }
        return list
    }
    private var canSaveGateway: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let comps = URLComponents(string: trimmedURL)
        let scheme = comps?.scheme?.lowercased() ?? ""
        let validURL = (scheme == "http" || scheme == "https") && !(comps?.host ?? "").isEmpty
        let keyOK = !requiresKey || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (editingGateway.map { model.keychainHasKey($0.id) } ?? false)
        return !trimmedName.isEmpty && validURL && !trimmedModel.isEmpty && keyOK
    }
    var body: some View {
        if let current = modal {
            ZStack {
                Color.black.opacity(0.18)
                    .ignoresSafeArea()
                    .onTapGesture { modal = nil }
                card(current)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
            .animation(reduceMotion ? nil : DesignTokens.ease, value: modal?.id)
            .onAppear { populate(current) }
            .onChange(of: modal?.id) { _, _ in
                if let modal { populate(modal) }
            }
        }
    }
    private func card(_ current: SettingsModal) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title(for: current))
                .font(.cfSans(14, .semibold))
                .tracking(-0.28)
                .foregroundStyle(CFColor.ink)

            switch current {
            case .addGateway, .editGateway:
                gatewayForm
            case .editGroup(let group):
                ModalField(label: "分组名称", text: $name, placeholder: "分组名")
                ModalField(label: "自动规则", text: $rule, placeholder: "例如：来源 Cursor / Slack / Mail")
                actions {
                    CFButton("取消", kind: .ghost) { modal = nil }
                    CFButton("保存", kind: .primary) {
                        model.updateGroup(id: group.id, name: name, rule: rule)
                        modal = nil
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                }
            case .addPreset, .editPreset:
                presetForm(current)
            }
        }
        .padding(18)
        .frame(width: modalWidth(current), alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                .fill(CFColor.elevated)
                .shadow(color: CFColor.shadowWinAmbient, radius: 20, x: 0, y: 12)
                .shadow(color: CFColor.shadowWinNear, radius: 4, x: 0, y: 2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
    // MARK: - 在线网关表单（厂商预设 → 填 Key → 测试并拉取模型 → 选模型保存）
    private var gatewayForm: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 5) {
                SectionLabel("选择厂商（点一下自动填好）")
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 104), spacing: 6, alignment: .leading)],
                    alignment: .leading, spacing: 6
                ) {
                    ForEach(GatewayPresets.all) { preset in
                        presetCapsule(preset)
                    }
                }
            }
            ModalField(label: "显示名称", text: $name, placeholder: "例如：DeepSeek")
            ModalField(label: "Base URL", text: $url, placeholder: "https://api.deepseek.com/v1")
            ModalField(
                label: requiresKey ? "API Key（只写入 macOS Keychain）" : "API Key（可选，只写入 macOS Keychain）",
                text: $apiKey, secure: true,
                placeholder: currentPreset?.keyHint ?? "粘贴 API Key"
            )
            modelPickerBlock
            actions {
                CFButton("取消", kind: .ghost) { modal = nil }
                if let gateway = editingGateway, model.keychainHasKey(gateway.id) {
                    CFButton("清除 Key", kind: .ghost) {
                        _ = model.clearGatewayAPIKey(for: gateway.id)
                        modal = nil
                    }
                }
                CFButton(editingGateway == nil ? "保存网关" : "保存修改", kind: .primary) {
                    saveGateway()
                }
                .disabled(!canSaveGateway)
                .opacity(canSaveGateway ? 1 : 0.5)
            }
        }
    }

    private func presetCapsule(_ preset: GatewayPreset) -> some View {
        let active = selectedPresetID == preset.id
        return Button {
            applyPreset(preset)
        } label: {
            Text(preset.name)
                .font(.cfSans(10.5, active ? .semibold : .medium))
                .foregroundStyle(active ? CFColor.blueInk : CFColor.ink2)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(height: 25)
                .background(Capsule(style: .continuous).fill(active ? CFColor.blueSoft : CFColor.well))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(active ? CFColor.blue.opacity(0.35) : CFColor.hairline, lineWidth: 0.6)
                        .allowsHitTesting(false)
                }
        }
        .buttonStyle(NoChromeButtonStyle())
        .help(preset.keyHint)
    }
    private var modelPickerBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                SectionLabel("模型")
                Spacer(minLength: 0)
                if testingModels {
                    ProgressView().controlSize(.mini).scaleEffect(0.62)
                }
                CFButton(testingModels ? "拉取中…" : "测试并拉取模型", height: 23) {
                    testModels()
                }
                .disabled(testingModels || url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if candidateModels.isEmpty {
                ModalField(label: "模型 ID", text: $modelName, placeholder: "点上方按钮拉取，或手输模型 ID")
            } else {
                Menu {
                    ForEach(candidateModels, id: \.self) { item in
                        Button {
                            modelName = item
                        } label: {
                            Label(item, systemImage: modelName == item ? "checkmark" : "circle")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(modelName.isEmpty ? "选择模型" : modelName)
                            .font(.cfMono(11, .semibold))
                            .foregroundStyle(modelName.isEmpty ? CFColor.amber : CFColor.ink)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(CFColor.ink3)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: false, vertical: true)
            }
            testStatusLine
        }
    }

    @ViewBuilder
    private var testStatusLine: some View {
        switch testPhase {
        case .probing:
            Text("正在请求 /models 拉取真实模型列表…")
                .font(.cfSans(10.5)).foregroundStyle(CFColor.ink2)
        case .ready(let ms, let list):
            Text("已拉取 \(list.count) 个模型 · \(ms)ms，可直接在上方下拉选择后保存。")
                .font(.cfSans(10.5)).foregroundStyle(CFColor.green)
        case .failed(let short, let detail):
            Text("\(short)：\(detail)")
                .font(.cfSans(10.5)).foregroundStyle(CFColor.red)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        case .idle:
            let lackingKey = requiresKey && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !(editingGateway.map { model.keychainHasKey($0.id) } ?? false)
            Text(lackingKey
                ? "填入 API Key 后点「测试并拉取模型」，拉到后直接下拉选模型。"
                : "可点「测试并拉取模型」获取真实可用模型，避免手输拼错报 HTTP 400。")
                .font(.cfSans(10.5)).foregroundStyle(CFColor.ink3)
        }
    }
    @ViewBuilder
    private func presetForm(_ current: SettingsModal) -> some View {
        ModalField(label: "模板名称", text: $presetLabel, placeholder: "例如：周报润色")
        ModalField(label: "一句话说明", text: $presetDescription, placeholder: "列表里展示的用途说明")
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                SectionLabel("类别")
                Picker("", selection: $presetKind) {
                    ForEach(PromptPresetKind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 206)
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 5) {
                SectionLabel("接受补充要求")
                TogglePill(isOn: $presetSupportsCustom)
            }
        }
        VStack(alignment: .leading, spacing: 5) {
            SectionLabel("模板内容（告诉 AI 怎么处理）")
            TextEditor(text: $presetSystemPrompt)
                .font(.cfSans(12))
                .foregroundStyle(CFColor.ink)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 126)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
        }
        actions {
            CFButton("取消", kind: .ghost) { modal = nil }
            CFButton("保存模板", kind: .primary) {
                let preset = PromptPresetModel(
                    id: presetId.trimmingCharacters(in: .whitespacesAndNewlines),
                    label: presetLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                    description: presetDescription.trimmingCharacters(in: .whitespacesAndNewlines),
                    kind: presetKind,
                    systemPrompt: presetSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
                    supportsCustomInstruction: presetSupportsCustom
                )
                if model.savePromptPreset(preset) { modal = nil }
            }
            .disabled(!canSavePreset)
            .opacity(canSavePreset ? 1 : 0.5)
        }
    }
    // MARK: - 网关表单动作
    private func applyPreset(_ preset: GatewayPreset) {
        selectedPresetID = preset.id
        name = preset.name
        url = preset.baseURL
        modelName = preset.defaultModel
        requiresKey = preset.requiresKey
        fetchedModels = []
        testPhase = .idle
    }
    private func testModels() {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let typedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingKey = editingGateway.flatMap { model.keychain.apiKey(for: $0.id) }
        let key = typedKey.isEmpty ? existingKey : typedKey
        if requiresKey && (key?.isEmpty ?? true) {
            testPhase = .failed(short: "缺 Key", detail: "请先填入 API Key 再拉取模型")
            return
        }
        testingModels = true
        testPhase = .probing
        Task { @MainActor in
            let result = await GatewayHealthProbe.fetchModels(
                baseURL: trimmedURL, apiKey: key, proxyURL: model.appConfig?.proxyUrl
            )
            testingModels = false
            switch result {
            case .success(let payload):
                fetchedModels = payload.models
                testPhase = .ready(latencyMs: payload.latencyMs, models: payload.models)
                if let id = editingGateway?.id {
                    model.availableModelsByGateway[id] = payload.models
                }
                if let first = payload.models.first,
                   modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !payload.models.contains(modelName) {
                    modelName = first
                }
            case .failure(let error):
                testPhase = .failed(short: "拉取失败", detail: error.localizedDescription)
            }
        }
    }

    private func saveGateway() {
        if let gateway = editingGateway {
            _ = model.updateGateway(
                id: gateway.id, name: name, model: modelName, url: url, requiresKey: requiresKey
            )
            if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = model.saveGatewayAPIKey(apiKey, for: gateway.id)
            }
            if !fetchedModels.isEmpty {
                model.availableModelsByGateway[gateway.id] = fetchedModels
            }
        } else if let created = model.addGateway(
            name: name, model: modelName, url: url, apiKey: apiKey, requiresKey: requiresKey
        ) {
            if !fetchedModels.isEmpty {
                model.availableModelsByGateway[created.id] = fetchedModels
            }
        }
        modal = nil
    }
    private func title(for modal: SettingsModal) -> String {
        switch modal {
        case .addGateway: return "添加在线网关"
        case .editGateway(let gateway): return "编辑网关「\(gateway.name)」"
        case .editGroup: return "编辑分组与规则"
        case .addPreset: return "新建模板"
        case .editPreset(let preset): return "编辑模板「\(preset.label)」"
        }
    }
    private func modalWidth(_ modal: SettingsModal) -> CGFloat {
        switch modal {
        case .addPreset, .editPreset: return 390
        case .addGateway, .editGateway: return 420
        case .editGroup: return 340
        }
    }
    private func actions<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            content()
        }
        .padding(.top, 2)
    }
    private func populate(_ modal: SettingsModal) {
        switch modal {
        case .addGateway:
            name = ""
            modelName = ""
            url = "https://"
            apiKey = ""
            requiresKey = true
            fetchedModels = []
            testPhase = .idle
            testingModels = false
            applyPreset(GatewayPresets.all.first ?? GatewayPresets.custom)
        case .editGateway(let gateway):
            name = gateway.name
            modelName = gateway.model
            url = gateway.url
            apiKey = ""
            requiresKey = gateway.requiresKey
            fetchedModels = model.availableModelsByGateway[gateway.id] ?? []
            testPhase = .idle
            testingModels = false
            let normalized = gateway.url.lowercased()
            selectedPresetID = GatewayPresets.all.first(where: {
                !$0.isCustom && normalized.hasPrefix($0.baseURL.lowercased())
            })?.id ?? "custom"
        case .editGroup(let group):
            name = group.name
            rule = group.rule
        case .addPreset:
            presetId = "custom_\(UUID().uuidString.prefix(8).lowercased())"
            presetLabel = ""
            presetDescription = ""
            presetKind = .optimize
            presetSystemPrompt = ""
            presetSupportsCustom = true
        case .editPreset(let preset):
            presetId = preset.id
            presetLabel = preset.label
            presetDescription = preset.description
            presetKind = preset.kind
            presetSystemPrompt = preset.systemPrompt
            presetSupportsCustom = preset.supportsCustomInstruction
        }
    }
}

private struct ModalField: View {
    let label: String
    @Binding var text: String
    var secure: Bool = false
    var placeholder: String = ""
    var disabled: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            SectionLabel(label)
            Group {
                if secure {
                    SecureField("", text: $text)
                } else {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundColor(CFColor.ink3))
                }
            }
            .textFieldStyle(.plain)
            .font(.cfSans(12.5))
            .foregroundStyle(CFColor.ink)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .disabled(disabled)
            .opacity(disabled ? 0.65 : 1)
        }
    }
}
