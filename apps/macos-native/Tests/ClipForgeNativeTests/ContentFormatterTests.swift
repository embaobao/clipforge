import XCTest
@testable import ClipForgeNative

/// 离线格式化引擎（JSON 行列定位 / HTML 缩进 / URL / Unicode）与模板变量提取 / 渲染 / 未决检查。
final class ContentFormatterTests: XCTestCase {
    // MARK: JSON

    func testJSONPrettyAndMinifyRoundTrip() {
        let input = #"{"b":[1,2,{"c":true}],"a":"中文/路径"}"#
        let pretty = ContentFormatter.run(.jsonPretty, on: input)
        XCTAssertTrue(pretty.isValid)
        XCTAssertTrue(pretty.output.hasPrefix("{\n"), "美化应换行缩进：\(pretty.output)")
        XCTAssertNil(pretty.errorLine)
        XCTAssertTrue(pretty.summary.hasPrefix("JSON 美化完成"))

        let minified = ContentFormatter.run(.jsonMinify, on: pretty.output)
        XCTAssertTrue(minified.isValid)
        XCTAssertEqual(minified.output, #"{"a":"中文/路径","b":[1,2,{"c":true}]}"#)
        XCTAssertFalse(minified.output.contains("\n"))
    }

    func testJSONValidateValidInputKeepsText() {
        let array = ContentFormatter.run(.jsonValidate, on: "[1, 2, 3]")
        XCTAssertTrue(array.isValid)
        XCTAssertEqual(array.output, "[1, 2, 3]")
        XCTAssertEqual(array.summary, "JSON 合法 · 数组（3 项）")
        XCTAssertNil(array.errorColumn)
        XCTAssertEqual(ContentFormatter.run(.jsonValidate, on: #"{"x":null}"#).summary, "JSON 合法 · 对象（1 个键）")
    }

    func testJSONInvalidReportsExactLineAndColumn() {
        let single = ContentFormatter.run(.jsonValidate, on: #"{"a":1,"b":}"#)
        XCTAssertFalse(single.isValid)
        XCTAssertEqual(single.output, #"{"a":1,"b":}"#, "非法输入应原样返回")
        XCTAssertEqual(single.errorLine, 1)
        XCTAssertEqual(single.errorColumn, 12, "应指向第 12 列的 `}`：\(single.summary)")
        XCTAssertTrue(single.summary.contains("JSON 语法错误"))

        let multiLine = ContentFormatter.run(.jsonValidate, on: "{\n  \"a\": 1,\n  \"b\": tru\n}")
        XCTAssertEqual(multiLine.errorLine, 3)
        XCTAssertEqual(multiLine.errorColumn, 8, "应指向第 3 行第 8 列的 `tru`：\(multiLine.summary)")

        // 列按字符簇计数：多字节中文不拆散
        let cjk = ContentFormatter.run(.jsonValidate, on: "{\"名\":1,\"b\":}")
        XCTAssertEqual(cjk.errorLine, 1)
        XCTAssertEqual(cjk.errorColumn, 12)

        // 意外结束 / 空输入指向文本末尾
        let truncated = ContentFormatter.run(.jsonValidate, on: "[1, 2")
        XCTAssertEqual(truncated.errorLine, 1)
        XCTAssertEqual(truncated.errorColumn, 6)
        let empty = ContentFormatter.run(.jsonValidate, on: "")
        XCTAssertFalse(empty.isValid)
        XCTAssertEqual(empty.errorLine, 1)
        XCTAssertEqual(empty.errorColumn, 1)
    }

    // MARK: HTML / XML

    func testMarkupIndentHandlesVoidAndSelfClosingTags() {
        let input = #"<!DOCTYPE html><html><head><meta charset="utf-8"><title>T</title></head><body><img src="a.png"><br/>x</body></html>"#
        let result = ContentFormatter.run(.xmlPretty, on: input)
        XCTAssertTrue(result.isValid)
        XCTAssertEqual(result.output.components(separatedBy: "\n"), [
            "<!DOCTYPE html>",
            "<html>",
            "  <head>",
            "    <meta charset=\"utf-8\">",
            "    <title>",
            "      T",
            "    </title>",
            "  </head>",
            "  <body>",
            "    <img src=\"a.png\">",
            "    <br/>",
            "    x",
            "  </body>",
            "</html>",
        ])
    }

    func testMarkupIndentKeepsQuotesAndRawTextIntact() {
        let input = "<div\n  class=\"a>b\"\n  id='c'>Hi<a>there</a></div>"
            + "<script>if (a < b) { run(\"x>y\"); }</script>"
            + "<style>\n.b { color: red; }\n</style>"
        let result = ContentFormatter.run(.xmlPretty, on: input)
        XCTAssertEqual(result.output.components(separatedBy: "\n"), [
            "<div class=\"a>b\" id='c'>",
            "  Hi",
            "  <a>",
            "    there",
            "  </a>",
            "</div>",
            "<script>",
            "  if (a < b) { run(\"x>y\"); }",
            "</script>",
            "<style>",
            "  .b { color: red; }",
            "</style>",
        ])
    }

    // MARK: URL / Unicode

    func testURLEncodeDecodeRoundTripAndInvalidSequence() {
        let encoded = ContentFormatter.run(.urlEncode, on: "a b/中&c=1")
        XCTAssertTrue(encoded.isValid)
        XCTAssertEqual(encoded.output, "a%20b%2F%E4%B8%AD%26c%3D1")
        let decoded = ContentFormatter.run(.urlDecode, on: encoded.output)
        XCTAssertTrue(decoded.isValid)
        XCTAssertEqual(decoded.output, "a b/中&c=1")
        let invalid = ContentFormatter.run(.urlDecode, on: "%zz%41")
        XCTAssertFalse(invalid.isValid)
        XCTAssertEqual(invalid.output, "%zz%41", "解码失败应原样返回")
    }

    func testUnicodeUnescapeMergesSurrogatePairsAndKeepsInvalid() {
        let result = ContentFormatter.run(.unicodeUnescape, on: #"\u4e2d\u6587 \uD83D\uDE00 \u0041"#)
        XCTAssertTrue(result.isValid)
        XCTAssertEqual(result.output, "中文 😀 A")
        let invalid = ContentFormatter.run(.unicodeUnescape, on: #"\uD83Dx \u12G4 \uZZZZ"#)
        XCTAssertFalse(invalid.isValid)
        XCTAssertEqual(invalid.output, #"\uD83Dx \u12G4 \uZZZZ"#, "孤立代理项 / 位数不足应原样保留")
    }

    func testSuggestedActionsFollowContentShape() {
        XCTAssertEqual(ContentFormatter.suggestedActions(for: #"{"a":1}"#), [.jsonPretty, .jsonMinify, .jsonValidate, .urlEncode])
        XCTAssertEqual(ContentFormatter.suggestedActions(for: "<p>%E4%B8%AD</p>"), [.xmlPretty, .urlDecode, .urlEncode])
        XCTAssertEqual(ContentFormatter.suggestedActions(for: #"\u4e2d"#), [.unicodeUnescape, .urlEncode])
        XCTAssertEqual(ContentFormatter.suggestedActions(for: "{{branch}}"), [.urlEncode], "模板占位符不应被误判为 JSON")
    }

    // MARK: 模板变量

    func testTemplateExtractDedupesKeepsOrderAndDefaults() {
        let specs = TemplateVariables.extract(from: "Hi {{name}} {{city: 北京}} {{name}} {{}} {{ }} {{bad name}} {{line\nbreak}} {{a.b-c_1}} {{x:}}")
        XCTAssertEqual(specs.map(\.name), ["name", "city", "a.b-c_1", "x"])
        XCTAssertEqual(specs.map(\.defaultValue), ["", "北京", "", ""])
        XCTAssertEqual(specs.map(\.id), specs.map(\.name))
    }

    func testTemplateRenderPrefersValueThenDefaultThenKeepsPlaceholder() {
        let template = "Hi {{name}} → {{city:北京}} → {{empty:默认}} → {{none}}"
        XCTAssertEqual(
            TemplateVariables.render(template, values: ["name": "Tom", "city": "上海", "empty": ""]),
            "Hi Tom → 上海 → 默认 → {{none}}"
        )
        XCTAssertEqual(TemplateVariables.render(template, values: [:]), "Hi {{name}} → 北京 → 默认 → {{none}}")
    }

    func testTemplateUnresolvedListsRemainingPlaceholders() {
        XCTAssertEqual(TemplateVariables.unresolved(in: "{{a}} {{b}} {{a}}"), ["a", "b"])
        XCTAssertEqual(TemplateVariables.unresolved(in: TemplateVariables.render("{{a}} {{b}}", values: ["a": "1"])), ["b"])
        XCTAssertEqual(TemplateVariables.unresolved(in: "no vars"), [])
    }
}
