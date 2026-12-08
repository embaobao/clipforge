//! settings_service schema 与标签规则重置单测：防前端字段漏登记与重置遗漏回归。

use serde_json::json;

use super::validate_settings_patch;
use super::write::prepare_reset;

#[test]
fn builtin_tag_rules_valid_patch_passes_schema() {
    let valid = json!({
        "builtinTagRules": {
            "link": true,
            "markdown": false,
            "hashtag": true
        }
    });
    assert!(
        validate_settings_patch(&valid).is_ok(),
        "合法 builtinTagRules 应通过 schema 校验"
    );
}

#[test]
fn builtin_tag_rules_rejects_unknown_key_and_non_bool() {
    let unknown_key = json!({
        "builtinTagRules": {
            "link": true,
            "unknownFlag": true
        }
    });
    let err = validate_settings_patch(&unknown_key).expect_err("未知子键必须被拒绝");
    assert!(err.contains("$.builtinTagRules.unknownFlag"));

    let wrong_type = json!({
        "builtinTagRules": {
            "hashtag": "yes"
        }
    });
    let err = validate_settings_patch(&wrong_type).expect_err("非布尔值必须被拒绝");
    assert!(err.contains("$.builtinTagRules.hashtag"));
}

#[test]
fn reset_tags_scope_clears_builtin_tag_rules_and_tag_rules() {
    let current = json!({
        "tagMode": "rules",
        "builtinTagRules": { "link": true, "markdown": true, "hashtag": false },
        "tagRules": [{ "id": "r1", "label": "work", "query": "jira" }],
        "theme": "dark"
    });
    let draft = prepare_reset(&current, "tags", None).expect("tags scope 重置应成功");
    let obj = draft.next.as_object().expect("settings 应为 JSON 对象");
    assert!(!obj.contains_key("tagMode"));
    assert!(!obj.contains_key("builtinTagRules"));
    assert!(!obj.contains_key("tagRules"));
    assert_eq!(obj.get("theme").and_then(|v| v.as_str()), Some("dark"));
}
