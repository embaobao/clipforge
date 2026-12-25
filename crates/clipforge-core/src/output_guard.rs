//! 模型输出反吐校验器：拦截空输出、错误载荷回吐、密钥回泄、占位符丢失与明显截断，
//! 并给出是否可自动复制与重试约束建议。所有判断均为纯函数，绝不回显完整秘钥。

use serde::{Deserialize, Serialize};

use crate::guard::{detect_secrets, find_missing_placeholders};

/// 校验问题项（camelCase）；severity 取 `"warn"` 或 `"block"`。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ValidationIssue {
    pub code: String,
    pub severity: String,
    pub message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

/// 输出校验结果（camelCase）；status 取 `"ok"` | `"warn"` | `"block"`。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OutputValidation {
    pub status: String,
    pub safe_to_auto_copy: bool,
    pub issues: Vec<ValidationIssue>,
    pub missing_placeholders: Vec<String>,
    pub leaked_secret_count: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub suggested_retry_constraint: Option<String>,
}

fn issue(code: &str, severity: &str, message: &str, detail: Option<String>) -> ValidationIssue {
    ValidationIssue {
        code: code.to_string(),
        severity: severity.to_string(),
        message: message.to_string(),
        detail,
    }
}

/// 判断输出是否是明显的报错载荷回吐（JSON 错误体、Error 前缀、HTTP 4xx/5xx、超时特征）。
fn looks_like_error(trimmed: &str) -> bool {
    let lower = trimmed.to_lowercase();
    if lower.starts_with("{\"error\":") || lower.starts_with("{ \"error\":") {
        return true;
    }
    if lower.starts_with("error:") {
        return true;
    }
    for prefix in ["http 401", "http 403", "http 429", "http 500", "http 502", "http 503"] {
        if lower.starts_with(prefix) {
            return true;
        }
    }
    const TIMEOUT_MARKERS: &[&str] = &[
        "timed out",
        "timeout",
        "etimedout",
        "request timeout",
        "连接超时",
        "请求超时",
    ];
    TIMEOUT_MARKERS.iter().any(|marker| lower.contains(marker))
}

/// 输出是否以未闭合的 Markdown 代码围栏结束（奇数个 ``` 视为截断）。
fn has_unclosed_fence(output: &str) -> bool {
    output.matches("```").count() % 2 == 1
}

/// 校验一次模型输出：空输出 / 错误回吐 / 密钥回泄为 block；占位符丢失 / 截断为 warn。
/// `expect_redacted=true` 时才会做密钥回泄检测；`leaked_secret_count` 只给数量不回显明文。
pub fn validate_output(original: &str, output: &str, expect_redacted: bool) -> OutputValidation {
    let trimmed = output.trim();
    let mut issues = Vec::new();
    let mut missing_placeholders = Vec::new();
    let mut leaked_secret_count = 0usize;
    let mut suggested_retry_constraint = None;

    if trimmed.is_empty() {
        issues.push(issue("empty", "block", "输出为空，无法使用", None));
    } else {
        if looks_like_error(trimmed) {
            issues.push(issue("error_payload", "block", "输出疑似模型报错载荷回吐", None));
        }
        if expect_redacted {
            let secrets = detect_secrets(output);
            if !secrets.is_empty() {
                leaked_secret_count = secrets.len();
                issues.push(issue(
                    "leaked_secret",
                    "block",
                    &format!("输出中疑似回泄 {} 处敏感凭据，已拦截", secrets.len()),
                    None,
                ));
            }
        }
        missing_placeholders = find_missing_placeholders(original, output);
        if !missing_placeholders.is_empty() {
            let constraint = format!(
                "请严格原样保留以下占位符：{}，只输出最终可用结果。",
                missing_placeholders.join("、")
            );
            issues.push(issue(
                "missing_placeholder",
                "warn",
                "输出丢失了原文中的占位符",
                Some(missing_placeholders.join(", ")),
            ));
            suggested_retry_constraint = Some(constraint);
        }
        if has_unclosed_fence(output) {
            issues.push(issue("truncated", "warn", "输出疑似被截断（代码块未闭合）", None));
        }
    }

    let blocked = issues.iter().any(|item| item.severity == "block");
    let warned = issues.iter().any(|item| item.severity == "warn");
    let status = if blocked {
        "block"
    } else if warned {
        "warn"
    } else {
        "ok"
    };
    OutputValidation {
        status: status.to_string(),
        safe_to_auto_copy: status == "ok",
        issues,
        missing_placeholders,
        leaked_secret_count,
        suggested_retry_constraint,
    }
}
