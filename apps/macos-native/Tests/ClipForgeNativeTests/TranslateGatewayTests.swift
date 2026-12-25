import XCTest
@testable import ClipForgeNative

/// 翻译网关解析、通道持久化、单飞去重与推荐小模型命令单测。
final class TranslateGatewayTests: XCTestCase {
    /// 并发计数替身：按 key 记录上游真实调用次数。
    private actor CallCounter {
        private var counts: [String: Int] = [:]
        func bump(_ key: String) -> Int {
            counts[key, default: 0] += 1
            return counts[key] ?? 0
        }
        func value(_ key: String) -> Int { counts[key] ?? 0 }
    }

    func testEdgeResponseParsingAndHTMLEntities() {
        let edge = Data(#"["Hello &amp; &quot;world&quot; &lt;tag&gt; &#39;ok&#39; &#x4F60;&#22909;"]"#.utf8)
        XCTAssertEqual(TranslateResponseParser.parseEdge(edge), "Hello & \"world\" <tag> 'ok' 你好")
        let object = Data(#"{"translatedText":"A &lt; B &amp;&amp; C"}"#.utf8)
        XCTAssertEqual(TranslateResponseParser.parseEdge(object), "A < B && C")
        XCTAssertNil(TranslateResponseParser.parseEdge(Data("not-json".utf8)))
        XCTAssertEqual(TranslateResponseParser.edgeLanguageCode("zh-CN"), "zh-Hans")
        XCTAssertEqual(TranslateResponseParser.edgeLanguageCode("ja"), "ja")
    }

    func testGoogleGTXResponseParsing() {
        let multi = Data(#"[[["你好","Hello",null,null,10],["世界"," world",null,null,10]],null,"en"]"#.utf8)
        XCTAssertEqual(TranslateResponseParser.parseGoogleGTX(multi), "你好世界")
        let single = Data(#"[[["译文","source",null,null,10]]]"#.utf8)
        XCTAssertEqual(TranslateResponseParser.parseGoogleGTX(single), "译文")
        XCTAssertNil(TranslateResponseParser.parseGoogleGTX(Data("[]".utf8)))
        XCTAssertNil(TranslateResponseParser.parseGoogleGTX(Data("oops".utf8)))
    }

    func testTranslateChannelConfigRoundTrip() {
        let suite = "cf.test.translate.channels.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("无法创建测试 UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let custom: [TranslateChannelConfig] = [
            TranslateChannelConfig(kind: .freeOnline, enabled: false),
            TranslateChannelConfig(kind: .localLLM, enabled: false),
            TranslateChannelConfig(kind: .systemTranslation, enabled: true),
            TranslateChannelConfig(kind: .configuredGateway, enabled: true)
        ]
        TranslateChannelStore.save(custom, to: defaults)
        let loaded = TranslateChannelStore.load(from: defaults)
        XCTAssertEqual(loaded.map(\.kind), [.freeOnline, .localLLM, .systemTranslation, .configuredGateway])
        XCTAssertEqual(loaded.map(\.enabled), [false, false, true, true])

        let partial = TranslateChannelStore.normalized([
            TranslateChannelConfig(kind: .configuredGateway, enabled: false)
        ])
        XCTAssertEqual(partial.count, TranslateChannelKind.allCases.count)
        XCTAssertEqual(partial.first?.kind, .configuredGateway)
        XCTAssertEqual(partial.first?.enabled, false)
    }

    func testSchedulerSingleFlightMergesSameKey() async {
        let scheduler = TranslateScheduler(maxConcurrency: 3) { text, _ in .ok(text, channel: "test") }
        let counter = CallCounter()
        let key = "v1-same-key"
        let outcomes = await withTaskGroup(of: TranslateOutcome.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    await scheduler.run(key: key) {
                        _ = await counter.bump("same")
                        try? await Task.sleep(nanoseconds: 80_000_000)
                        return .ok("合并结果", channel: "test")
                    }
                }
            }
            var list: [TranslateOutcome] = []
            for await item in group { list.append(item) }
            return list
        }
        let calls = await counter.value("same")
        XCTAssertEqual(calls, 1, "同 cache_key 在途请求必须合并为一次上游调用")
        XCTAssertEqual(outcomes.count, 6)
        XCTAssertTrue(outcomes.allSatisfy { $0.status == .ok && $0.text == "合并结果" })
    }

    func testSchedulerTranslateBatchKeepsOrderAndDedupes() async {
        let scheduler = TranslateScheduler(maxConcurrency: 3) { _, _ in .failed("unused") }
        let ordered = await scheduler.translateBatch(["a", "b", "c", "d"], targetLang: "zh-CN") { text, _ in
            let delay: UInt64 = text == "a" ? 80_000_000 : (text == "b" ? 15_000_000 : 0)
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            return .ok("译:\(text)", channel: "test")
        }
        XCTAssertEqual(ordered.map(\.text), ["译:a", "译:b", "译:c", "译:d"])

        let counter = CallCounter()
        let deduped = await scheduler.translateBatch(["x", "x"], targetLang: "zh-CN") { _, _ in
            _ = await counter.bump("x")
            try? await Task.sleep(nanoseconds: 50_000_000)
            return .ok("X", channel: "test")
        }
        XCTAssertEqual(deduped.map(\.text), ["X", "X"])
        let calls = await counter.value("x")
        XCTAssertEqual(calls, 1, "批量内相同原文应复用同一在途结果")
    }

    func testRecommendedModelPullCommands() {
        let ids = LocalModelCatalog.recommended.map(\.id)
        XCTAssertTrue(ids.contains("qwen3:1.7b"))
        XCTAssertTrue(ids.contains("qwen3:4b"))
        XCTAssertTrue(ids.contains("gemma3:4b"))
        guard let model = LocalModelCatalog.recommended.first else {
            XCTFail("推荐模型列表不应为空")
            return
        }
        XCTAssertEqual(model.pullCommand(), "ollama pull \(model.id)")
        XCTAssertEqual(
            model.pullCommand(proxy: "  http://127.0.0.1:7890  "),
            "HTTPS_PROXY=http://127.0.0.1:7890 ollama pull \(model.id)"
        )
        XCTAssertEqual(model.pullCommand(proxy: "   "), "ollama pull \(model.id)")
    }
}
