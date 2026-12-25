import XCTest
import AppKit
@testable import ClipForgeNative

final class OnboardAndGuardTests: XCTestCase {
    // MARK: - 临时目录工具

    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipforge-native-onboard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func write(_ file: URL, _ text: String) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func toolsCall(id: Int, name: String, arguments: [String: Any]) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "method": "tools/call",
            "params": ["name": name, "arguments": arguments]
        ]
    }

    private func toolJSON(_ response: McpHandleResponse) throws -> JSONValue {
        XCTAssertEqual(response.response?["result"]?["isError"]?.boolValue, false)
        let text = try XCTUnwrap(response.response?["result"]?["content"]?[0]?["text"]?.stringValue)
        return try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    // MARK: - 统一配置单源

    func testLoadPatchRevisionAndGatewayNoPlaintext() throws {
        try withTempDir { dir in
            let path = dir.appendingPathComponent("app-config.json").path
            let client = RustCoreClient.shared
            let initial = try client.loadAppConfig(path: path)
            XCTAssertEqual(initial.config.revision, 0)
            XCTAssertEqual(initial.config.defaultChannel, "agent:omp")
            XCTAssertTrue(initial.config.oneClickTemplate)
            XCTAssertTrue(initial.config.autoCopyResult)
            XCTAssertTrue(initial.config.redactBeforeSend)
            XCTAssertGreaterThanOrEqual(initial.presets.count, 9)

            let gateway: [String: Any] = [
                "id": "gw-main", "name": "主网关", "model": "gpt-x",
                "url": "https://api.example.com/v1", "isDefault": true,
                "requiresKey": true, "apiKey": "sk-should-not-persist"
            ]
            let once = try client.patchAppConfig([
                "defaultChannel": "gateway:gw-main",
                "oneClickTemplate": false,
                "gateways": [gateway]
            ], path: path)
            XCTAssertEqual(once.config.revision, 1)
            XCTAssertEqual(once.config.defaultChannel, "gateway:gw-main")
            XCTAssertFalse(once.config.oneClickTemplate)
            XCTAssertEqual(once.config.gateways.first?.id, "gw-main")
            XCTAssertEqual(once.config.gateways.first?.requiresKey, true)

            let twice = try client.patchAppConfig(["autoCopyResult": false], path: path)
            XCTAssertEqual(twice.config.revision, 2)
            XCTAssertFalse(twice.config.autoCopyResult)

            let reloaded = try client.loadAppConfig(path: path)
            XCTAssertEqual(reloaded.config.revision, 2)
            XCTAssertFalse(reloaded.config.autoCopyResult)
            let raw = try String(contentsOfFile: path, encoding: .utf8)
            XCTAssertFalse(raw.contains("apiKey"))
            XCTAssertFalse(raw.contains("sk-should-not-persist"))
        }
    }

    // MARK: - Skills 扫描安装

    func testScanInstallSkillsAndTogglePlugin() throws {
        try withTempDir { dir in
            let root = dir.appendingPathComponent("skills")
            try write(
                root.appendingPathComponent("alpha/SKILL.md"),
                "---\nname: \"Alpha Skill\"\ndescription: >\n  First line\n  second line\n---\n# body"
            )
            try write(
                root.appendingPathComponent("beta/SKILL.md"),
                "---\nname: Beta\ndescription: \"Beta desc\"\n---\n"
            )
            let client = RustCoreClient.shared
            let scanned = try client.scanSkills(extraRoots: [root.path])
            let ids = Set(scanned.map(\.id))
            XCTAssertTrue(ids.isSuperset(of: ["alpha-skill", "beta"]))
            let alpha = try XCTUnwrap(scanned.first(where: { $0.id == "alpha-skill" }))
            XCTAssertEqual(alpha.name, "Alpha Skill")
            XCTAssertEqual(alpha.description, "First line second line")

            let path = dir.appendingPathComponent("app-config.json").path
            let installed = try client.installSkills(
                skillIds: ["alpha-skill"], extraRoots: [root.path], path: path
            )
            XCTAssertEqual(installed.config.revision, 1)
            XCTAssertEqual(installed.installed?.first?.id, "skill:alpha-skill")
            XCTAssertTrue(installed.presets.contains { $0.id == "skill:alpha-skill" })
            XCTAssertEqual(installed.config.plugins.count, 1)
            XCTAssertEqual(installed.config.plugins.first?.linkedPresetIds, ["skill:alpha-skill"])

            let again = try client.installSkills(
                skillIds: ["alpha-skill"], extraRoots: [root.path], path: path
            )
            XCTAssertEqual(again.config.revision, 2)
            XCTAssertEqual(again.config.plugins.count, 1)
            XCTAssertEqual(again.config.customPresets.filter { $0.id == "skill:alpha-skill" }.count, 1)

            let plugins: [[String: Any]] = [[
                "id": "alpha-skill", "name": "Alpha Skill", "description": "",
                "sourcePath": alpha.sourcePath, "enabled": false,
                "linkedPresetIds": ["skill:alpha-skill"]
            ]]
            let toggled = try client.patchAppConfig(["plugins": plugins], path: path)
            XCTAssertEqual(toggled.config.plugins.first?.enabled, false)
        }
    }

    // MARK: - 输出校验与 MCP 注册表

    func testValidateOutputAndMcpRegistryFlow() throws {
        let client = RustCoreClient.shared
        let ok = try client.validateOutput(original: "Hi {{name}}", output: "Hello {{name}}")
        XCTAssertTrue(ok.isOK)
        XCTAssertTrue(ok.safeToAutoCopy)
        XCTAssertTrue(ok.issues.isEmpty)

        let warn = try client.validateOutput(original: "Hi {{name}} and <USER>", output: "Hello")
        XCTAssertTrue(warn.isWarn)
        XCTAssertFalse(warn.safeToAutoCopy)
        XCTAssertEqual(warn.missingPlaceholders, ["{{name}}", "<USER>"])
        XCTAssertNotNil(warn.suggestedRetryConstraint)

        let secret = "sk-" + String(repeating: "A", count: 32)
        let blocked = try client.validateOutput(original: "x", output: "token is \(secret)")
        XCTAssertTrue(blocked.isBlocked)
        XCTAssertFalse(blocked.safeToAutoCopy)
        XCTAssertEqual(blocked.leakedSecretCount, 1)
        let encoded = try JSONEncoder().encode(blocked)
        let encodedText = String(data: encoded, encoding: .utf8) ?? ""
        XCTAssertFalse(encodedText.contains(String(repeating: "A", count: 32)))

        let tools = try client.mcpListTools()
        XCTAssertEqual(tools.count, 31)
        XCTAssertEqual(tools.map(\.name), tools.map(\.name).sorted())
        XCTAssertTrue(tools.contains { $0.name == "clipforge.onboard.apply" })
        XCTAssertTrue(tools.contains { $0.name == "clipforge.output.validate" })

        try withTempDir { dir in
            let path = dir.appendingPathComponent("app-config.json").path
            let apply = try client.mcpHandle(request: toolsCall(
                id: 1,
                name: "clipforge.onboard.apply",
                arguments: [
                    "defaultChannel": "agent:claude",
                    "oneClickTemplate": false,
                    "groups": [["id": "g1", "name": "研发", "rule": "code"]]
                ]
            ), path: path)
            let applied = try toolJSON(apply)
            XCTAssertEqual(applied["config"]?["defaultChannel"]?.stringValue, "agent:claude")
            XCTAssertEqual(applied["config"]?["onboarded"]?.boolValue, true)
            XCTAssertEqual(applied["config"]?["groups"]?[0]?["name"]?.stringValue, "研发")

            let got = try client.mcpHandle(request: toolsCall(
                id: 2, name: "clipforge.config.get", arguments: [:]
            ), path: path)
            let fetched = try toolJSON(got)
            XCTAssertEqual(fetched["config"]?["defaultChannel"]?.stringValue, "agent:claude")
            XCTAssertEqual(fetched["config"]?["oneClickTemplate"]?.boolValue, false)
            let loaded = try client.loadAppConfig(path: path)
            XCTAssertEqual(loaded.config.revision, 1)
        }
    }

    // MARK: - SSE 解析与通道编码

    func testGatewaySSEParsingURLAndDispatchChannelRoundTrip() {
        XCTAssertEqual(
            GatewayStreamRunner.parseSSELine(#"data: {"choices":[{"delta":{"content":"你好"}}]}"#),
            .delta("你好")
        )
        XCTAssertEqual(
            GatewayStreamRunner.parseSSELine(#"data: {"choices":[{"delta":{"content":[{"text":"A"},{"text":"B"}]}}]}"#),
            .delta("AB")
        )
        XCTAssertEqual(GatewayStreamRunner.parseSSELine("data: [DONE]"), .done)
        XCTAssertEqual(GatewayStreamRunner.parseSSELine(""), .ignore)
        XCTAssertEqual(GatewayStreamRunner.parseSSELine(#"data: {"choices":[{"delta":{}}]}"#), .ignore)
        XCTAssertEqual(GatewayStreamRunner.parseSSELine("data: {not-json"), .malformed)

        XCTAssertEqual(
            GatewayStreamRunner.chatCompletionsURL(from: "https://api.example.com")?.absoluteString,
            "https://api.example.com/v1/chat/completions"
        )
        XCTAssertEqual(
            GatewayStreamRunner.chatCompletionsURL(from: "https://api.example.com/v1")?.absoluteString,
            "https://api.example.com/v1/chat/completions"
        )
        XCTAssertEqual(
            GatewayStreamRunner.chatCompletionsURL(from: "https://api.example.com/v1/chat/completions")?.absoluteString,
            "https://api.example.com/v1/chat/completions"
        )
        XCTAssertNil(GatewayStreamRunner.chatCompletionsURL(from: "not-a-url"))

        let cases: [(DispatchChannel, String)] = [
            (.gateway(id: "gw1"), "gateway:gw1"),
            (.agent(.ompACP), "agent:omp"),
            (.agent(.piCLI), "agent:pi"),
            (.agent(.claudeCode), "agent:claude"),
            (.agent(.cursor), "agent:cursor"),
            (.agent(.codexCLI), "agent:codex"),
            (.agent(.appleNotes), "agent:appleNotes")
        ]
        for (channel, raw) in cases {
            XCTAssertEqual(channel.rawValue, raw)
            XCTAssertEqual(DispatchChannel(rawValue: raw), channel)
        }
        XCTAssertNil(DispatchChannel(rawValue: "gateway:"))
        XCTAssertNil(DispatchChannel(rawValue: "agent:unknown"))
    }

    @MainActor
    func testGatewayMissingKeyFailsWithoutSendingRequest() async {
        let gateway = GatewayConfigModel(id: "missing-key-gw", name: "测试网关", model: "gpt-x",
                                         url: "https://example.com/v1", requiresKey: true)
        let keychain = KeychainStore(service: "cf.test.\(UUID().uuidString)")
        let result = await GatewayStreamRunner.shared.run(
            gateway: gateway, messages: [GatewayChatMessage(role: "user", content: "hi")], keychain: keychain)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.cancelled, false)
        XCTAssertEqual(result.protocolName, "gateway_sse")
        XCTAssertEqual(result.durationMs, 0)
        XCTAssertTrue(result.error?.contains("API Key") ?? false)
    }

    // MARK: - AppModel 防污染自动复制

    func testFinalizeDispatchOutputNeverAutoCopiesOnWarnOrBlock() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("cf.test.\(UUID().uuidString)"))
        let dispatcher = ExternalDispatcher(pasteboard: pasteboard)
        let model = AppModel(core: InMemoryCoreStore(), dispatcher: dispatcher)
        model.appConfig = AppConfigModel(autoCopyResult: true, redactBeforeSend: true)

        let sentinel = "CLIPFORGE-TEST-SENTINEL-\(UUID().uuidString)"
        pasteboard.clearContents()
        pasteboard.setString(sentinel, forType: .string)

        model.finalizeDispatchOutput(text: "Hello", original: "Hello {{name}}", head: "校验测试")
        XCTAssertEqual(model.outputValidation?.status, "warn")
        XCTAssertTrue(model.outputValidation?.missingPlaceholders.contains("{{name}}") ?? false)
        XCTAssertEqual(model.autoCopyStatus, "已拦截自动复制：请校验后重试或手动复制")
        XCTAssertEqual(pasteboard.string(forType: .string), sentinel)
        XCTAssertEqual(model.dispatchResult?.body, "Hello")

        let secret = "sk-" + String(repeating: "B", count: 32)
        model.finalizeDispatchOutput(text: "泄漏 \(secret)", original: "x", head: "阻断测试")
        XCTAssertEqual(model.outputValidation?.status, "block")
        XCTAssertTrue(model.autoCopyStatus?.hasPrefix("已拦截自动复制") ?? false)
        XCTAssertEqual(pasteboard.string(forType: .string), sentinel)

        model.finalizeDispatchOutput(text: "Hello {{name}}", original: "Hello {{name}}", head: "通过测试")
        XCTAssertEqual(model.outputValidation?.status, "ok")
        XCTAssertEqual(model.autoCopyStatus, "已校验并写入剪贴板 · ⌘V 粘贴")
        XCTAssertEqual(pasteboard.string(forType: .string), "Hello {{name}}")
    }
}
