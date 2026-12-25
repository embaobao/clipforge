//! 提示词守卫（纯函数，零外部依赖、零 Token）：占位符提取与丢失校验、敏感凭据检测与脱敏。
//! 供优化前预检（prompt_optimize_inspect）与优化后校验（Done.missingPlaceholders）共用。

use serde::{Deserialize, Serialize};

/// 凭据类别；序列化为 snake_case 字符串（如 "sk_ant"），脱敏标记复用同一名称。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum SecretKind {
    Sk,
    SkAnt,
    GithubToken,
    AwsAccessKey,
    Bearer,
    PrivateKey,
    ApiKey,
}

impl SecretKind {
    /// 脱敏标记 `[REDACTED:<name>]` 使用的类别名，与序列化值一致。
    fn as_str(self) -> &'static str {
        match self {
            Self::Sk => "sk",
            Self::SkAnt => "sk_ant",
            Self::GithubToken => "github_token",
            Self::AwsAccessKey => "aws_access_key",
            Self::Bearer => "bearer",
            Self::PrivateKey => "private_key",
            Self::ApiKey => "api_key",
        }
    }
}

/// 敏感凭据命中：只含类别、脱敏预览与位置，绝不携带完整秘钥。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SecretMatch {
    pub(crate) kind: SecretKind,
    /// 最多保留前 6 个字符 + 总长度，如 `sk-pro…(44 字符)`。
    pub(crate) masked_preview: String,
    /// 命中片段起始处的字节偏移，供前端定位高亮。
    pub(crate) offset: usize,
}

/// prompt_optimize_inspect 的本地预检报告。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct PromptInspectReport {
    pub(crate) placeholders: Vec<String>,
    pub(crate) secrets: Vec<SecretMatch>,
    pub(crate) total_chars: usize,
}

/// 命中区间：字节偏移，左闭右开。
#[derive(Clone, Copy)]
struct Hit {
    start: usize,
    end: usize,
    kind: SecretKind,
}

/// 前缀型凭据：(前缀, 类别, 前缀之后至少多少个 token 字符才算命中)。
const PREFIXED_SECRETS: &[(&str, SecretKind, usize)] = &[
    ("sk-ant-", SecretKind::SkAnt, 20),
    ("sk-", SecretKind::Sk, 16),
    ("github_pat_", SecretKind::GithubToken, 50),
    ("ghp_", SecretKind::GithubToken, 30),
    ("gho_", SecretKind::GithubToken, 30),
    ("ghu_", SecretKind::GithubToken, 30),
    ("ghs_", SecretKind::GithubToken, 30),
    ("AKIA", SecretKind::AwsAccessKey, 16),
];
/// `api_key=` 型参数名（大小写不敏感）。
const KEY_PARAMS: &[&str] = &["api_key", "api-key", "apikey"];
/// 参数值 / Bearer 令牌的最短长度，低于此长度视为普通单词（如 "Bearer token"）。
const MIN_SECRET_LEN: usize = 16;
/// 常见 HTML 排版标签：裸标签形式（如 `<br>`、`<p>`）不算占位符；闭合/带属性标签天然不匹配。
const HTML_TAGS: &[&str] = &[
    "a", "b", "blockquote", "body", "br", "code", "div", "em", "footer", "h1", "h2", "h3", "h4", "h5",
    "h6", "head", "header", "hr", "html", "i", "img", "li", "nav", "ol", "p", "pre", "s", "section",
    "small", "span", "strong", "sub", "sup", "table", "tbody", "td", "th", "thead", "tr", "u", "ul",
];
/// `{{var}}` 内侧的最大字节数。
const MAX_BRACE_BYTES: usize = 128;

/// `{key}` 键名与 `<tag>` 标签名允许的字符集。
fn is_name_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'.' | b':')
}

/// 凭据主体允许的字符集（字母数字与 `_` `-`）。
fn is_token_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-')
}

/// 位置 at 之前是否紧邻 token 字符（用于排除 task-manager 这类单词中段的前缀误报）。
fn has_token_before(bytes: &[u8], at: usize) -> bool {
    at > 0 && is_token_byte(bytes[at - 1])
}

/// 大小写不敏感的 ASCII 子串搜索（无正则依赖）。
fn find_ci(text: &str, needle: &str, from: usize) -> Option<usize> {
    let (bytes, needle) = (text.as_bytes(), needle.as_bytes());
    if bytes.len() < needle.len() {
        return None;
    }
    (from..=bytes.len() - needle.len())
        .find(|&at| bytes[at..at + needle.len()].eq_ignore_ascii_case(needle))
}

/// 提取占位符与变量（去重保序）：`{{var}}`、`<tag_name>`、`$ENV_VAR`、`{key}`。
/// 排除常见 HTML 排版标签、JSON 对象、含空白的花括号片段与泛型写法（如 `List<String>`）。
pub(crate) fn extract_placeholders(text: &str) -> Vec<String> {
    let bytes = text.as_bytes();
    let mut found = Vec::new();
    let mut index = 0;
    while index < bytes.len() {
        let rest = &bytes[index..];
        let matched = match rest[0] {
            b'{' => brace_placeholder(&text[index..]),
            b'$' => env_placeholder(rest).map(|len| (text[index..index + len].to_string(), len)),
            b'<' => tag_placeholder(rest).map(|len| (text[index..index + len].to_string(), len)),
            _ => None,
        };
        index += match matched {
            Some((placeholder, len)) => {
                if !found.contains(&placeholder) {
                    found.push(placeholder);
                }
                len
            }
            None => 1,
        };
    }
    found
}

/// `{{var}}`（内侧空白归一为 `{{var}}`）或 `{key}`（单花括号，键名无空白/引号）。返回 (占位符, 消费字节数)。
fn brace_placeholder(rest: &str) -> Option<(String, usize)> {
    let bytes = rest.as_bytes();
    if bytes.get(1) == Some(&b'{') {
        let end = rest.find("}}")?;
        let inner = rest[2..end].trim();
        let clean = end <= MAX_BRACE_BYTES && !inner.is_empty() && !inner.contains(['{', '}', '\n']);
        return clean.then(|| (format!("{{{{{inner}}}}}"), end + 2));
    }
    let len = bytes[1..].iter().take_while(|byte| is_name_byte(**byte)).count();
    let matched = (1..=64).contains(&len) && bytes.get(1 + len) == Some(&b'}');
    matched.then(|| (rest[..len + 2].to_string(), len + 2))
}

/// `$ENV_VAR`：全大写、至少 2 个字符，且其后不接标识符字符。返回消费字节数。
fn env_placeholder(rest: &[u8]) -> Option<usize> {
    let len = rest[1..]
        .iter()
        .take_while(|byte| {
            byte.is_ascii_uppercase() || byte.is_ascii_digit() || **byte == b'_'
        })
        .count();
    let starts_upper = rest.get(1).is_some_and(|byte| byte.is_ascii_uppercase());
    let ends_clean = !rest
        .get(1 + len)
        .is_some_and(|byte| byte.is_ascii_alphanumeric() || *byte == b'_');
    (starts_upper && len >= 2 && ends_clean).then_some(len + 1)
}

/// `<tag_name>`：小写命名（可含数字 `_` `-` `.` `:`）或至少 2 个大写字母的全大写命名，
/// 并排除常见 HTML 排版标签；因此跳过 `List<String>`、`Vec<T>` 这类泛型。返回标签名字节数。
fn tag_placeholder(rest: &[u8]) -> Option<usize> {
    let name = &rest[1..1 + rest[1..].iter().take_while(|byte| is_name_byte(**byte)).count()];
    let after = &rest[1 + name.len()..];
    let padding = after.iter().take_while(|byte| **byte == b' ').count();
    if after.get(padding) != Some(&b'>') {
        return None;
    }
    let name = std::str::from_utf8(name).ok()?;
    let lower = !name.bytes().any(|byte| byte.is_ascii_uppercase());
    let shout = !name.bytes().any(|byte| byte.is_ascii_lowercase())
        && name.bytes().filter(|byte| byte.is_ascii_alphabetic()).count() >= 2;
    let first_ok = name
        .as_bytes()
        .first()
        .is_some_and(|byte| byte.is_ascii_alphabetic() || *byte == b'_');
    (first_ok && (lower || shout) && !HTML_TAGS.contains(&name)).then_some(name.len() + padding + 2)
}

/// 返回原文有、改写后丢失的占位符（保序去重）。
pub(crate) fn find_missing_placeholders(original: &str, optimized: &str) -> Vec<String> {
    let kept = extract_placeholders(optimized);
    extract_placeholders(original)
        .into_iter()
        .filter(|placeholder| !kept.contains(placeholder))
        .collect()
}

/// 检测疑似敏感凭据；返回值只含类别、脱敏预览与偏移，绝不返回完整秘钥。
/// 覆盖：`sk-` / `sk-ant-` / `ghp_` 等 GitHub 令牌 / `AKIA` / `Bearer <token>` /
/// PEM 私钥头 / 长 `api_key=`；重叠命中只保留最靠前的一条。
pub(crate) fn detect_secrets(text: &str) -> Vec<SecretMatch> {
    detect_hits(text)
        .into_iter()
        .map(|hit| SecretMatch {
            kind: hit.kind,
            masked_preview: mask(&text[hit.start..hit.end]),
            offset: hit.start,
        })
        .collect()
}

/// 把命中的凭据替换为 `[REDACTED:<kind>]`；PEM 私钥整块替换，其余原文保持不变。
#[allow(dead_code)] // 跨端共享内核 API：当前 Tauri 壳的文案不外发原文，SwiftUI 阶段经 uniffi 直接消费。
pub(crate) fn redact_secrets(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut cursor = 0;
    for hit in detect_hits(text) {
        if hit.start < cursor {
            continue;
        }
        let mut end = hit.end;
        if hit.kind == SecretKind::PrivateKey {
            end = private_key_block_end(text, hit.start).unwrap_or(end);
        }
        out.push_str(&text[cursor..hit.start]);
        out.push_str("[REDACTED:");
        out.push_str(hit.kind.as_str());
        out.push(']');
        cursor = end;
    }
    out.push_str(&text[cursor..]);
    out
}

/// 本地预检（零 Token）：占位符列表 + 疑似凭据命中 + 总字符数。
pub(crate) fn inspect_prompt(content: &str) -> PromptInspectReport {
    PromptInspectReport {
        placeholders: extract_placeholders(content),
        secrets: detect_secrets(content),
        total_chars: content.chars().count(),
    }
}

/// 脱敏预览：最多保留前 len/3（上限 6）个字符，其余只给长度，短秘钥零泄露。
fn mask(secret: &str) -> String {
    let len = secret.chars().count();
    let head: String = secret.chars().take((len / 3).min(6)).collect();
    format!("{head}…({len} 字符)")
}

/// PEM 私钥块的结束偏移（含 `-----END …-----` 行）；找不到 END 行时返回 None。
fn private_key_block_end(text: &str, header_start: usize) -> Option<usize> {
    let tail = header_start + text[header_start..].find("-----END")? + "-----END".len();
    Some(tail + text[tail..].find("-----")? + "-----".len())
}

/// `api_key=<value>` 的值结束偏移（兼容 `"api_key": "…"`、`apikey = …`）；不是赋值形式或值过短返回 None。
fn param_value_range(bytes: &[u8], from: usize) -> Option<(usize, usize)> {
    let is_quote = |byte: u8| byte == b'"' || byte == b'\'';
    let is_value = |byte: u8| !byte.is_ascii_whitespace() && !b"'\",;&<>}])".contains(&byte);
    if bytes.get(from).is_some_and(|byte| is_token_byte(*byte)) {
        return None;
    }
    let mut at = skip_while(bytes, from, is_quote);
    at = skip_while(bytes, at, |byte| byte.is_ascii_whitespace());
    if !matches!(bytes.get(at), Some(b'=') | Some(b':')) {
        return None;
    }
    at = skip_while(bytes, at + 1, |byte| byte.is_ascii_whitespace());
    let start = skip_while(bytes, at, is_quote);
    let end = skip_while(bytes, start, is_value);
    (end - start >= MIN_SECRET_LEN).then_some((start, end))
}

/// 从 at 起跳过满足 pred 的字节，返回新的偏移。
fn skip_while(bytes: &[u8], at: usize, pred: fn(u8) -> bool) -> usize {
    let mut at = at;
    while bytes.get(at).is_some_and(|byte| pred(*byte)) {
        at += 1;
    }
    at
}

/// 扫描全部凭据命中并按起点排序、去重叠。
fn detect_hits(text: &str) -> Vec<Hit> {
    let bytes = text.as_bytes();
    let mut hits = Vec::new();
    for (prefix, kind, min_after) in PREFIXED_SECRETS {
        for start in text.match_indices(prefix).map(|(at, _)| at) {
            let body = bytes[start + prefix.len()..]
                .iter()
                .take_while(|byte| is_token_byte(**byte))
                .count();
            if !has_token_before(bytes, start) && body >= *min_after {
                hits.push(Hit {
                    start,
                    end: start + prefix.len() + body,
                    kind: *kind,
                });
            }
        }
    }
    for (at, window) in bytes.windows(7).enumerate() {
        if window.eq_ignore_ascii_case(b"bearer ") && !has_token_before(bytes, at) {
            let start = skip_while(bytes, at + 7, |byte| byte == b' ');
            let end = skip_while(bytes, start, |byte| {
                byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~' | b'+' | b'/')
            });
            if end - start >= MIN_SECRET_LEN {
                hits.push(Hit {
                    start,
                    end,
                    kind: SecretKind::Bearer,
                });
            }
        }
    }
    let mut line_start = 0;
    for line in text.split_inclusive('\n') {
        let body = line.trim();
        let lead = line.len() - line.trim_start().len();
        let is_pem = body.len() >= 15
            && body.starts_with("-----BEGIN")
            && body.ends_with("-----")
            && body.contains("PRIVATE KEY")
            && body[10..body.len() - 5]
                .bytes()
                .all(|byte| byte.is_ascii_uppercase() || byte == b' ');
        if is_pem {
            hits.push(Hit {
                start: line_start + lead,
                end: line_start + lead + body.len(),
                kind: SecretKind::PrivateKey,
            });
        }
        line_start += line.len();
    }
    for name in KEY_PARAMS {
        let mut from = 0;
        while let Some(at) = find_ci(text, name, from) {
            if let Some((start, end)) = param_value_range(bytes, at + name.len()) {
                hits.push(Hit {
                    start,
                    end,
                    kind: SecretKind::ApiKey,
                });
            }
            from = at + name.len();
        }
    }
    hits.sort_by_key(|hit| (hit.start, std::cmp::Reverse(hit.end)));
    let mut merged: Vec<Hit> = Vec::with_capacity(hits.len());
    for hit in hits {
        if merged.last().is_none_or(|last| hit.start >= last.end) {
            merged.push(hit);
        }
    }
    merged
}