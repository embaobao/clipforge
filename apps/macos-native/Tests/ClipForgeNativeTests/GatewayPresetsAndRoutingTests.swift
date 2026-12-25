import XCTest
@testable import ClipForgeNative

/// 网关预设、模型拉取解析、路由优先级与空模型拦截测试。
final class GatewayPresetsAndRoutingTests: XCTestCase {
    // MARK: - 预设库

    func testPresetsURLsValidUniqueIDsAndNoPlaintextSecrets() {
        let presets = GatewayPresets.all
        XCTAssertEqual(Set(presets.map(\.id)).count, presets.count, "预设 id 必须唯一")
        XCTAssertTrue(presets.contains(where: { $0.id == "deepseek" }))
        XCTAssertTrue(presets.contains(where: { $0.isCustom }))
        for preset in presets {
            if preset.isCustom {
                XCTAssertTrue(preset.baseURL.hasPrefix("https://"), "自定义地址占位应以 https:// 开头")
            } else {
                let comps = URLComponents(string: preset.baseURL)
                XCTAssertEqual(comps?.scheme, "https", "\(preset.id) 必须是 https 地址")
                XCTAssertFalse(comps?.host?.isEmpty ?? true, "\(preset.id) 必须带合法主机名")
                XCTAssertTrue(preset.requiresKey, "\(preset.id) 应需要 API Key")
                XCTAssertFalse(preset.defaultModel.isEmpty, "\(preset.id) 应有默认模型")
            }
            let joined = ([preset.name, preset.baseURL, preset.defaultModel, preset.keyHint]
                + preset.suggestedModels).joined(separator: " ")
            XCTAssertFalse(joined.contains("sk-"), "预设不得包含明文密钥：\(preset.id)")
            XCTAssertFalse(joined.contains("Bearer "), "预设不得包含明文密钥：\(preset.id)")
            XCTAssertFalse(preset.keyHint.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    func testCandidateModelsMergesFetchedAndSuggestedWithoutDuplicates() {
        let preset = GatewayPresets.preset(id: "openai")
        let merged = GatewayPresets.candidateModels(
            fetched: ["gpt-4.1", "z-model", "gpt-4.1"], preset: preset
        )
        XCTAssertEqual(merged.first, "gpt-4.1")
        XCTAssertTrue(merged.contains("z-model"))
        XCTAssertEqual(Set(merged).count, merged.count)
    }

    // MARK: - /models 解析

    func testParseModelIDsDedupSortAndMalformedSafe() {
        let json = #"{"data":[{"id":"z-model"},{"id":"a-model"},{"id":"a-model"},{"id":""},{"id":"  m  "}]}"#
        XCTAssertEqual(
            GatewayHealthProbe.parseModelIDs(Data(json.utf8)),
            ["a-model", "m", "z-model"]
        )
        let alt = #"{"models":[{"name":"b-model"},{"model":"a-model"},{"name":"b-model"}]}"#
        XCTAssertEqual(GatewayHealthProbe.parseModelIDs(Data(alt.utf8)), ["a-model", "b-model"])
        XCTAssertEqual(GatewayHealthProbe.parseModelIDs(Data("not json".utf8)), [])
        XCTAssertEqual(GatewayHealthProbe.parseModelIDs(Data("{}".utf8)), [])
        XCTAssertEqual(GatewayHealthProbe.parseModelIDs(Data(#"{"data":"bad"}"#.utf8)), [])
        XCTAssertEqual(GatewayHealthProbe.parseModelIDs(Data()), [])
    }

    func testModelsURLNormalizesBasePaths() {
        XCTAssertEqual(
            GatewayHealthProbe.modelsURL(from: "https://api.deepseek.com/v1")?.absoluteString,
            "https://api.deepseek.com/v1/models"
        )
        XCTAssertEqual(
            GatewayHealthProbe.modelsURL(from: "https://api.openai.com")?.absoluteString,
            "https://api.openai.com/v1/models"
        )
        XCTAssertEqual(
            GatewayHealthProbe.modelsURL(from: "https://x.test/v1/chat/completions")?.absoluteString,
            "https://x.test/v1/models"
        )
        XCTAssertNil(GatewayHealthProbe.modelsURL(from: "not-a-url"))
    }

    // MARK: - 模型守卫与路由

    func testModelResolverFallsBackToCachedOrReturnsNil() {
        XCTAssertEqual(GatewayModelResolver.resolve(configured: "deepseek-chat", cached: []), "deepseek-chat")
        XCTAssertEqual(GatewayModelResolver.resolve(configured: "", cached: ["m1", "m2"]), "m1")
        XCTAssertEqual(GatewayModelResolver.resolve(configured: "custom", cached: ["m1"]), "m1")
        XCTAssertNil(GatewayModelResolver.resolve(configured: "local-model", cached: []))
        XCTAssertTrue(GatewayModelResolver.missingModelGuidance.contains("选模型"))
        XCTAssertTrue(GatewayModelResolver.missingModelGuidance.contains("测试并拉取模型"))
    }

    func testRoutingPriorityLocalFirstOnlinePriorityAndExplicitOverride() {
        let model = AppModel(core: InMemoryCoreStore())
        model.appConfig = AppConfigModel(gateways: [
            GatewayConfigModel(
                id: "online-1", name: "DeepSeek", model: "deepseek-chat",
                url: "https://api.deepseek.com/v1", isDefault: true, requiresKey: false
            )
        ])
        model.selectedChannel = .agent(.ompACP)
        model.localModelEndpointID = "ollama"
        model.localModelName = "qwen3:4b"
        model.localGatewayStatuses = [
            LocalGatewayStatus(
                id: "ollama", label: "Ollama", baseURL: "http://127.0.0.1:11434/v1",
                online: true, model: "qwen3:4b", models: ["qwen3:4b", "qwen3:8b"], latencyMs: 12
            )
        ]

        model.dispatchRouteMode = .auto
        XCTAssertEqual(model.effectiveDispatchChannel(), .gateway(id: "ollama"), "自动路由本地优先")
        model.dispatchRouteMode = .online
        XCTAssertEqual(model.effectiveDispatchChannel(), .gateway(id: "online-1"), "在线路由选默认网关")
        model.dispatchRouteMode = .local
        XCTAssertEqual(model.effectiveDispatchChannel(), .gateway(id: "ollama"), "本地路由选本地模型")

        model.localGatewayStatuses[0].online = false
        model.dispatchRouteMode = .auto
        XCTAssertEqual(model.effectiveDispatchChannel(), .gateway(id: "online-1"), "本地不可用时回退在线")

        model.selectChannel(.gateway(id: "online-1"))
        model.dispatchRouteMode = .local
        XCTAssertEqual(model.effectiveDispatchChannel(), .gateway(id: "online-1"), "显式选择优先于默认路由")
    }

    func testMissingModelInterceptsWithoutNetworkAndSetsGuidance() {
        let model = AppModel(core: InMemoryCoreStore())
        model.appConfig = AppConfigModel(gateways: [
            GatewayConfigModel(
                id: "empty-gw", name: "Empty Gateway", model: "custom",
                url: "https://example.com/v1", isDefault: true, requiresKey: false
            )
        ])
        model.availableModelsByGateway = [:]
        model.selectChannel(.gateway(id: "empty-gw"))
        let clip = model.clips.first!
        model.startDispatch(clip: clip, original: clip.content, instruction: "润色", systemPrompt: "")

        XCTAssertFalse(model.isDispatchRunning)
        XCTAssertNil(model.activeRunID)
        XCTAssertEqual(model.dispatchResult?.body, GatewayModelResolver.missingModelGuidance)
        XCTAssertTrue(model.dispatchResult?.body.contains("还没选模型") == true)
    }

    // MARK: - GatewayStreamRunner 空模型拦截

    @MainActor
    func testStreamRunnerEmptyModelInterceptsWithHumanGuidance() async {
        let gateway = GatewayConfigModel(
            id: "no-model", name: "No Model", model: "",
            url: "http://127.0.0.1:9/v1", isDefault: false, requiresKey: false
        )
        let result = await GatewayStreamRunner.shared.run(
            gateway: gateway,
            messages: [GatewayChatMessage(role: "user", content: "你好")]
        )
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.error, GatewayModelResolver.missingModelGuidance)
        XCTAssertTrue(result.error?.contains("点一次『测试并拉取模型』") == true)
    }
}
