import XCTest
import AppKit
@testable import ClipForgeNative

/// 应用规则：精确 / 通配匹配优先级与大小写归一化、禁用态忽略、按 bundleID 去重的增删启停、UserDefaults JSON 持久化回读。
final class AppRulesTests: XCTestCase {
    /// 构造测试规则：名称与 bundleID 相同，默认启用、三个开关全关。
    private func rule(_ bundleID: String, ignore: Bool = false, plain: Bool = false, hotKey: Bool = false, enabled: Bool = true) -> AppRule {
        AppRule(bundleID: bundleID, appName: bundleID, ignoreCapture: ignore, forcePlainTextPaste: plain, disableHotKey: hotKey, enabled: enabled)
    }

    func testNormalizeBundleIDTrimsAndLowercases() {
        XCTAssertEqual(AppRuleMatcher.normalizeBundleID("  COM.Apple.Terminal\n"), "com.apple.terminal")
        XCTAssertEqual(AppRule(bundleID: " Com.Apple.Terminal ", appName: "Terminal").bundleID, "com.apple.terminal") // 构造即归一化
    }

    func testIsValidPatternRequiresBodyAndOnlyTrailingWildcard() {
        for valid in ["com.example.*", " Com.Apple.Terminal ", "com.apple.Terminal"] {
            XCTAssertTrue(AppRuleMatcher.isValidPattern(valid), valid)
        }
        for invalid in ["", "   ", "*", "com.*.foo", "com.example.**"] {
            XCTAssertFalse(AppRuleMatcher.isValidPattern(invalid), "「\(invalid)」")
        }
    }

    func testExactMatchIsCaseInsensitiveAndFlagsComeFromSingleRule() throws {
        let rules = [rule("com.apple.Terminal", plain: true), rule("com.apple.finder", ignore: true, hotKey: true)]
        let hit = try XCTUnwrap(AppRuleMatcher.match(bundleID: " COM.APPLE.TERMINAL ", in: rules))
        XCTAssertEqual(hit.bundleID, "com.apple.terminal")
        XCTAssertTrue(AppRuleMatcher.shouldForcePlainTextPaste(bundleID: "com.apple.terminal", rules: rules))
        XCTAssertFalse(AppRuleMatcher.shouldIgnoreCapture(bundleID: "com.apple.terminal", rules: rules)) // 只看命中规则自身的开关
        XCTAssertFalse(AppRuleMatcher.shouldDisableHotKey(bundleID: "com.apple.terminal", rules: rules))
        XCTAssertTrue(AppRuleMatcher.shouldIgnoreCapture(bundleID: "com.apple.Finder", rules: rules))
        XCTAssertTrue(AppRuleMatcher.shouldDisableHotKey(bundleID: "com.apple.finder", rules: rules))
        XCTAssertNil(AppRuleMatcher.match(bundleID: "com.apple.Safari", in: rules))
        XCTAssertNil(AppRuleMatcher.match(bundleID: nil, in: rules))
        XCTAssertNil(AppRuleMatcher.match(bundleID: "   ", in: rules))
        XCTAssertFalse(AppRuleMatcher.shouldForcePlainTextPaste(bundleID: nil, rules: rules))
    }

    func testExactBeatsWildcardAndLongestPrefixWins() throws {
        let rules = [
            rule("com.*", hotKey: true),
            rule("com.jetbrains.*", plain: true),
            rule("com.jetbrains.intellij", ignore: true)
        ]
        let intellij = try XCTUnwrap(AppRuleMatcher.match(bundleID: "com.JetBrains.IntelliJ", in: rules))
        XCTAssertEqual(intellij.bundleID, "com.jetbrains.intellij") // 精确优先于通配
        XCTAssertTrue(intellij.ignoreCapture)
        XCTAssertFalse(intellij.forcePlainTextPaste)
        XCTAssertFalse(AppRuleMatcher.shouldForcePlainTextPaste(bundleID: "com.jetbrains.intellij", rules: rules))
        XCTAssertEqual(AppRuleMatcher.match(bundleID: "com.jetbrains.pycharm", in: rules)?.bundleID, "com.jetbrains.*") // 长前缀优先于短前缀
        XCTAssertTrue(AppRuleMatcher.shouldForcePlainTextPaste(bundleID: "com.jetbrains.PyCharm", rules: rules))
        XCTAssertFalse(AppRuleMatcher.shouldDisableHotKey(bundleID: "com.jetbrains.pycharm", rules: rules))
        XCTAssertEqual(AppRuleMatcher.match(bundleID: "com.apple.mail", in: rules)?.bundleID, "com.*")
        XCTAssertTrue(AppRuleMatcher.shouldDisableHotKey(bundleID: "com.apple.mail", rules: rules))
        XCTAssertNil(AppRuleMatcher.match(bundleID: "org.jetbrains.x", in: rules)) // 前缀须从开头匹配
    }

    func testDisabledRulesNeverMatchEvenAsExactHit() {
        let rules = [
            rule("com.jetbrains.intellij", ignore: true, plain: true, hotKey: true, enabled: false),
            rule("com.*", hotKey: true, enabled: false),
            rule("com.jetbrains.*", plain: true)
        ]
        XCTAssertNil(AppRuleMatcher.match(bundleID: "com.apple.mail", in: rules)) // 禁用的 com.* 不生效
        XCTAssertFalse(AppRuleMatcher.shouldDisableHotKey(bundleID: "com.apple.mail", rules: rules))
        XCTAssertEqual(AppRuleMatcher.match(bundleID: "com.jetbrains.intellij", in: rules)?.bundleID, "com.jetbrains.*") // 禁用的精确规则让位给启用的通配
        XCTAssertTrue(AppRuleMatcher.shouldForcePlainTextPaste(bundleID: "com.jetbrains.intellij", rules: rules))
        XCTAssertFalse(AppRuleMatcher.shouldIgnoreCapture(bundleID: "com.jetbrains.intellij", rules: rules))
        XCTAssertFalse(AppRuleMatcher.shouldDisableHotKey(bundleID: "com.jetbrains.intellij", rules: rules))
    }

    func testUpsertDedupesByNormalizedBundleIDKeepsPositionAndStampsDate() {
        let old = Date(timeIntervalSince1970: 0)
        var rules = [rule("com.apple.Terminal"), AppRule(bundleID: "com.apple.finder", appName: "Finder", ignoreCapture: true, updatedAt: old)]
        rules = AppRulesStore.upsert(AppRule(bundleID: " COM.APPLE.TERMINAL ", appName: "Terminal", forcePlainTextPaste: true), into: rules)
        XCTAssertEqual(rules.count, 2) // 同 bundleID 不重复
        XCTAssertEqual(rules.map(\.bundleID), ["com.apple.terminal", "com.apple.finder"]) // 原位替换，顺序不变
        XCTAssertEqual(rules[0].appName, "Terminal")
        XCTAssertTrue(rules[0].forcePlainTextPaste)
        XCTAssertGreaterThan(rules[0].updatedAt, old) // upsert 刷新 updatedAt
        XCTAssertEqual(rules[1].updatedAt, old) // 未触及规则保持原样
        rules = AppRulesStore.upsert(rule("com.googlecode.iterm2", plain: true), into: rules)
        XCTAssertEqual(rules.count, 3)
        XCTAssertEqual(rules.last?.bundleID, "com.googlecode.iterm2") // 新规则追加到末尾
    }

    func testRemoveAndToggleEnabled() {
        let first = rule("com.apple.Terminal", ignore: true)
        let second = rule("com.apple.finder", plain: true)
        var rules = AppRulesStore.toggleEnabled(id: first.id, in: [first, second])
        XCTAssertEqual(rules.map(\.enabled), [false, true])
        XCTAssertEqual(rules.map(\.bundleID), ["com.apple.terminal", "com.apple.finder"]) // 仅翻转开关，顺序与其它字段不动
        rules = AppRulesStore.toggleEnabled(id: first.id, in: rules)
        XCTAssertEqual(rules.map(\.enabled), [true, true])
        XCTAssertTrue(rules[0].ignoreCapture)
        XCTAssertEqual(AppRulesStore.toggleEnabled(id: "missing", in: [first, second]), [first, second]) // 未知 id 原样返回
        XCTAssertEqual(AppRulesStore.remove(id: second.id, from: [first, second]), [first])
        XCTAssertEqual(AppRulesStore.remove(id: "missing", from: [first, second]), [first, second])
        XCTAssertEqual(AppRulesStore.remove(id: first.id, from: [first]), [])
    }

    func testStoreRoundTripsThroughIsolatedUserDefaultsSuite() throws {
        let suite = "cf.appRules.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) } // 测试末尾清理 suite，不残留
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(AppRulesStore(defaults: defaults).load(), []) // 空库
        let saved = [
            AppRule(bundleID: "com.apple.Terminal", appName: "Terminal", forcePlainTextPaste: true, updatedAt: stamp),
            AppRule(bundleID: "com.jetbrains.*", appName: "JetBrains", ignoreCapture: true, disableHotKey: true, note: "通配", updatedAt: stamp)
        ]
        AppRulesStore(defaults: defaults).save(saved)
        XCTAssertNotNil(defaults.data(forKey: "cf.appRules")) // 默认 key
        let reloaded = AppRulesStore(defaults: defaults).load() // 新实例回读：真正落盘而非内存缓存
        XCTAssertEqual(reloaded, saved)
        XCTAssertTrue(AppRuleMatcher.shouldForcePlainTextPaste(bundleID: "com.apple.terminal", rules: reloaded))
        XCTAssertTrue(AppRuleMatcher.shouldIgnoreCapture(bundleID: "com.jetbrains.rider", rules: reloaded))
        defaults.set(Data("not json".utf8), forKey: "cf.appRules")
        XCTAssertEqual(AppRulesStore(defaults: defaults).load(), []) // 损坏数据安全回落为空
    }

    func testRuleFromAppURLReadsBundleAndRejectsNonApps() throws {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw XCTSkip("本机未安装 Terminal")
        }
        let rule = try XCTUnwrap(AppRulesStore.ruleFromAppURL(terminal))
        XCTAssertEqual(rule.bundleID, "com.apple.terminal")
        XCTAssertFalse(rule.appName.isEmpty)
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("cf.appRules.\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: plain)
        defer { try? FileManager.default.removeItem(at: plain) }
        XCTAssertNil(AppRulesStore.ruleFromAppURL(plain))
    }

    func testSuggestedPresetsAreUniqueSinglePurposeAndEnabled() {
        let presets = AppRulesStore.suggestedPresets
        XCTAssertEqual(Set(presets.map(\.bundleID)).count, presets.count)
        XCTAssertEqual(Set(presets.map(\.id)).count, presets.count)
        for preset in presets {
            XCTAssertEqual([preset.ignoreCapture, preset.forcePlainTextPaste, preset.disableHotKey].filter { $0 }.count, 1, preset.bundleID)
            XCTAssertTrue(preset.enabled)
        }
        XCTAssertTrue(presets.contains { $0.bundleID == "com.jetbrains.*" }) // 含通配示例
    }
}
