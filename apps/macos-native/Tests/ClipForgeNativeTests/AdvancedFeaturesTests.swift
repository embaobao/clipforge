import XCTest
import Carbon.HIToolbox
@testable import ClipForgeNative

/// 进阶能力单测：自定义热键、多选批量与拼接、列表密度、版本比较与多模态 OCR 请求构造。
final class AdvancedFeaturesTests: XCTestCase {
    private func makeClip(_ id: String, content: String? = nil, favorite: Bool = false) -> ClipItem {
        ClipItem(
            id: id,
            kind: "TEXT",
            groupID: nil,
            app: "Test",
            time: "刚刚",
            isFavorite: favorite,
            title: "标题 \(id)",
            content: content ?? "正文 \(id)",
            sense: nil,
            fields: [],
            diffAfter: ""
        )
    }

    private func makeModel(_ clips: [ClipItem]) -> AppModel {
        AppModel(core: InMemoryCoreStore(clips: clips, groups: [], notes: [], gateways: []))
    }

    // MARK: - 自定义全局快捷键

    func testCustomHotKeyFormatAndValidation() {
        let ctrlShiftV = CustomHotKey(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | shiftKey))
        XCTAssertEqual(ctrlShiftV.display, "⌃⇧V")
        let optionCmdSpace = CustomHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | cmdKey))
        XCTAssertEqual(optionCmdSpace.display, "⌥⌘Space")
        XCTAssertEqual(CustomHotKey.format(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey)), "⌘K")

        XCTAssertTrue(CustomHotKey.isValid(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | shiftKey)))
        XCTAssertFalse(CustomHotKey.isValid(keyCode: UInt32(kVK_ANSI_V), modifiers: 0), "裸单键必须拒绝，防止劫持全局输入")
        XCTAssertFalse(CustomHotKey.isValid(keyCode: 55, modifiers: UInt32(cmdKey)), "纯修饰键不可作为主键")
        XCTAssertFalse(CustomHotKey.isValid(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey) | 0x8000))
    }

    func testCustomHotKeyConflictHints() {
        let command = UInt32(cmdKey)
        let common = [
            kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_A, kVK_ANSI_Z,
            kVK_ANSI_Q, kVK_ANSI_W, kVK_Tab, kVK_Space
        ]
        for code in common {
            let hint = CustomHotKey.conflictHint(keyCode: UInt32(code), modifiers: command)
            XCTAssertNotNil(hint, "⌘\(code) 应命中常见冲突提示表")
            XCTAssertTrue(hint?.contains("请换一个组合键") == true)
        }
        XCTAssertNil(CustomHotKey.conflictHint(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey | shiftKey)))
        XCTAssertNil(CustomHotKey.conflictHint(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey)))
    }

    func testCustomHotKeyCodableAndDefaultsRoundTrip() throws {
        let key = CustomHotKey(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(optionKey | cmdKey))
        let data = try JSONEncoder().encode(key)
        XCTAssertEqual(try JSONDecoder().decode(CustomHotKey.self, from: data), key)
        XCTAssertEqual(key.display, "⌥⌘K")

        let suite = "cf.customHotkey.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(CustomHotKey.load(from: defaults))
        key.save(to: defaults)
        XCTAssertEqual(CustomHotKey.load(from: defaults), key)
        let bare = CustomHotKey(keyCode: UInt32(kVK_ANSI_K), modifiers: 0)
        bare.save(to: defaults)
        XCTAssertNil(CustomHotKey.load(from: defaults), "非法裸单键不得从持久化恢复")
    }

    // MARK: - 多选批量与聚合拼接

    func testMultiSelectToggleExtendAndSelectAll() {
        let clips = (1...6).map { makeClip("c\($0)", content: "内容\($0)") }
        let model = makeModel(clips)
        model.selectedClipID = "c1"
        model.toggleSelection(id: "c1")
        XCTAssertEqual(model.selectedClipIDs, ["c1"])
        XCTAssertFalse(model.isMultiSelecting)
        model.toggleSelection(id: "c3")
        XCTAssertTrue(model.isMultiSelecting)
        XCTAssertEqual(model.selectedClipIDs, ["c1", "c3"])
        model.toggleSelection(id: "c3")
        XCTAssertEqual(model.selectedClipIDs, ["c1"])
        model.clearSelection()
        XCTAssertNil(model.lastSelectionAnchorID)

        model.toggleSelection(id: "c2")
        model.extendSelection(to: "c4")
        XCTAssertEqual(model.selectedClipIDs, ["c2", "c3", "c4"])
        model.clearSelection()
        model.selectedClipID = "c1"
        model.extendSelectionByDelta(1)
        model.extendSelectionByDelta(1)
        XCTAssertEqual(model.selectedClipIDs, ["c1", "c2", "c3"])

        model.clearSelection()
        model.selectAllOnPage()
        XCTAssertEqual(model.selectedClipIDs.count, 6)
        model.clearSelection()
        XCTAssertTrue(model.selectedClipIDs.isEmpty)
    }

    func testMergeSelectedWithAllSeparators() {
        let clips = (1...3).map { makeClip("m\($0)", content: "第\($0)行") }
        let model = makeModel(clips)
        model.selectedClipIDs = ["m1", "m2", "m3"]
        XCTAssertEqual(model.mergedSelectedText(separator: .newline), "第1行\n第2行\n第3行")
        XCTAssertEqual(model.mergedSelectedText(separator: .doubleNewline), "第1行\n\n第2行\n\n第3行")
        XCTAssertEqual(model.mergedSelectedText(separator: .space), "第1行 第2行 第3行")
        XCTAssertEqual(model.mergedSelectedText(separator: .comma), "第1行, 第2行, 第3行")
        XCTAssertEqual(model.mergedSelectedText(separator: .tab), "第1行\t第2行\t第3行")
        XCTAssertEqual(model.mergeSelectedAndCopy(separator: .comma), 3)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "第1行, 第2行, 第3行")
    }

    func testBatchFavoriteAndDeleteProtectsFavorites() {
        let favoriteModel = makeModel([makeClip("a"), makeClip("c")])
        favoriteModel.selectedClipIDs = ["a", "c"]
        XCTAssertEqual(favoriteModel.batchFavoriteSelected(), 2)
        XCTAssertTrue(favoriteModel.clips.allSatisfy(\.isFavorite))

        let model = makeModel([makeClip("a"), makeClip("b", favorite: true), makeClip("c")])
        model.selectedClipIDs = ["a", "b", "c"]
        XCTAssertEqual(model.batchDeleteSelected(), 2)
        XCTAssertEqual(Set(model.clips.map(\.id)), ["b"], "收藏条目必须受保护不被批量删除")
        XCTAssertTrue(model.selectedClipIDs.isEmpty)
        XCTAssertTrue(model.toast?.message.contains("跳过 1 条收藏") == true)
    }

    // MARK: - 列表密度与持久化

    func testListDensityHeightsAndPersistence() {
        XCTAssertEqual(ListDensity.comfortable.rowHeight, 54)
        XCTAssertEqual(ListDensity.compact.rowHeight, 42)
        let suite = "cf.density.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ListDensity.load(from: defaults), .comfortable)
        ListDensity.compact.save(to: defaults)
        XCTAssertEqual(defaults.string(forKey: ListDensity.defaultsKey), "compact")
        XCTAssertEqual(ListDensity.load(from: defaults), .compact)
        defaults.set("unknown", forKey: ListDensity.defaultsKey)
        XCTAssertEqual(ListDensity.load(from: defaults), .comfortable)
    }

    // MARK: - 语义版本比较

    func testUpdateCheckerCompareVersions() {
        XCTAssertEqual(UpdateChecker.compareVersions("2.0.0", "2.1.0"), .orderedAscending)
        XCTAssertEqual(UpdateChecker.compareVersions("v2.0.1", "2.0.0"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compareVersions("2.0", "2.0.0"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compareVersions("2.10.0", "2.9.9"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compareVersions("v2.0", "2.0.0"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compareVersions("2.0.0-beta.1", "2.0.0"), .orderedSame)
    }

    // MARK: - 多模态 OCR data URL 请求构造（不发真实网络请求）

    func testMultimodalOCRRequestConstruction() throws {
        let imageData = Data([0x01, 0x02, 0x03])
        XCTAssertEqual(MultimodalOCR.dataURL(imageData: imageData, mimeType: "image/png"), "data:image/png;base64,AQID")
        let body = try XCTUnwrap(MultimodalOCR.makeRequestBody(model: "qwen3-vl:4b", imageData: imageData, mimeType: "image/jpeg"))
        let url = try XCTUnwrap(URL(string: "https://example.com/v1/chat/completions"))
        let request = MultimodalOCR.makeRequest(url: url, apiKey: "test-key", body: body)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.httpBody, body)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "qwen3-vl:4b")
        XCTAssertEqual(json["stream"] as? Bool, false)
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        let imagePart = try XCTUnwrap(content.first(where: { $0["type"] as? String == "image_url" }))
        let imageURL = try XCTUnwrap(imagePart["image_url"] as? [String: Any])
        XCTAssertEqual(imageURL["url"] as? String, "data:image/jpeg;base64,AQID")

        let noKey = MultimodalOCR.makeRequest(url: url, apiKey: "  ", body: body)
        XCTAssertNil(noKey.value(forHTTPHeaderField: "Authorization"))

        let response = Data("{\"choices\":[{\"message\":{\"content\":\"识别文字\"}}]}".utf8)
        XCTAssertEqual(MultimodalOCR.extractText(fromResponse: response), "识别文字")
        XCTAssertNil(MultimodalOCR.extractText(fromResponse: Data("{}".utf8)))
    }
}
