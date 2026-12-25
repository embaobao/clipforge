//! 翻译管线纯逻辑（零 I/O、零异步/HTTP 依赖）：策略判定、受保护片段遮罩/恢复、
//! 防提示词注入包裹、译文守卫、版本化缓存键、本地网关清单与回环 URL 校验。
//! 实际网络请求、代理、Keychain 与 Vision OCR 由 Swift 原生层执行。

use serde::{Deserialize, Serialize};

pub use crate::translate_mask::{mask_protected, unmask_protected, wrap_source_text, MaskResult};

/// 翻译策略：判定一段文本是否值得翻译（字符数、英文单词数、目标语言文字、长度上限）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct TranslatePolicy {
    #[serde(alias = "min_chars")] pub min_chars: usize,
    #[serde(alias = "min_words")] pub min_words: usize,
    #[serde(alias = "han_run")] pub han_run: usize,
    #[serde(alias = "word_run")] pub word_run: usize,
    #[serde(alias = "max_chars")] pub max_chars: usize,
    #[serde(alias = "target_lang")] pub target_lang: String,
}

impl Default for TranslatePolicy {
    fn default() -> Self {
        Self { min_chars: 6, min_words: 2, han_run: 4, word_run: 3, max_chars: 8000, target_lang: "zh-CN".to_string() }
    }
}

/// 不翻译的原因：太短 / 已是目标语言 / 没有足够英文单词 / 超过单段上限。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SkipReason { Short, AlreadyTarget, NoWords, TooLong }

impl SkipReason {
    /// 稳定的 wire 名称（与 serde snake_case 一致）。
    pub fn as_str(self) -> &'static str {
        match self { Self::Short => "short", Self::AlreadyTarget => "already_target", Self::NoWords => "no_words", Self::TooLong => "too_long" }
    }
}

/// 策略判定：可翻译返回 `Ok(())`，否则返回具体跳过原因。
pub fn check_policy(text: &str, policy: &TranslatePolicy) -> Result<(), SkipReason> {
    let trimmed = text.trim();
    let chars = trimmed.chars().count();
    if chars == 0 || chars < policy.min_chars { return Err(SkipReason::Short); }
    if policy.max_chars > 0 && chars > policy.max_chars { return Err(SkipReason::TooLong); }
    if is_target_language(trimmed, &policy.target_lang, policy) { return Err(SkipReason::AlreadyTarget); }
    if count_words(trimmed, policy.word_run) < policy.min_words { return Err(SkipReason::NoWords); }
    Ok(())
}

fn is_han(ch: char) -> bool { matches!(ch, '\u{3400}'..='\u{4DBF}' | '\u{4E00}'..='\u{9FFF}') }

fn count_words(text: &str, word_run: usize) -> usize {
    let need = word_run.max(1);
    let mut count = 0usize;
    let mut run = 0usize;
    for ch in text.chars() {
        if ch.is_ascii_alphabetic() { run += 1; }
        else { if run >= need { count += 1; } run = 0; }
    }
    if run >= need { count += 1; }
    count
}

/// 按目标语言判断文本是否已是目标语言（参数化，不写死中文）。
fn is_target_language(text: &str, target: &str, policy: &TranslatePolicy) -> bool {
    let target = target.trim().to_ascii_lowercase();
    if target.starts_with("zh") {
        let kana = text.chars().filter(|c| matches!(c, '\u{3040}'..='\u{30FF}')).count();
        let hangul = text.chars().filter(|c| matches!(c, '\u{1100}'..='\u{11FF}' | '\u{AC00}'..='\u{D7A3}')).count();
        let han = text.chars().filter(|c| is_han(*c)).count();
        if (kana > 0 && kana * 10 >= han + kana) || (hangul > 0 && hangul * 10 >= han + hangul) {
            return false;
        }
        return han >= policy.han_run.max(1);
    }
    if target == "ja" || target == "jp" {
        let kana = text.chars().filter(|c| matches!(c, '\u{3040}'..='\u{30FF}')).count();
        let han = text.chars().filter(|c| is_han(*c)).count();
        return kana > 0 && kana + han >= policy.han_run.max(1);
    }
    if target == "ko" || target == "kr" {
        let hangul = text.chars().filter(|c| matches!(c, '\u{1100}'..='\u{11FF}' | '\u{AC00}'..='\u{D7A3}')).count();
        return hangul >= policy.han_run.max(1);
    }
    if target == "en" {
        let han = text.chars().filter(|c| is_han(*c)).count();
        return han == 0 && count_words(text, 1) >= policy.min_words.max(1);
    }
    false
}

/// 守卫后的译文：`text` 已恢复占位符；`ok=false` 时表示拒答、空结果或占位符缺失。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GuardedTranslation {
    pub text: String,
    pub ok: bool,
    pub stripped_refusal: bool,
    pub refusal: bool,
    pub missing_placeholders: Vec<String>,
}

const CN_PREFIXES: &[&str] = &[
    "好的，", "好的:", "好的：", "当然，", "没问题，", "以下是翻译：", "以下是翻译:",
    "以下是译文：", "以下是译文:", "以下是中文翻译：", "以下是中文翻译:", "译文如下：",
    "译文如下:", "翻译如下：", "翻译如下:", "翻译结果：", "翻译结果:",
];
const EN_PREFIXES: &[&str] = &[
    "sure,", "sure!", "certainly,", "certainly!", "of course,", "okay,", "ok,", "alright,",
    "here is the translation:", "here is the translation：", "here is your translation:",
    "here is your translation：", "here's the translation:", "here's the translation：",
    "here is the chinese translation:", "here is the translated text:", "translation:",
    "translation：",
];
const CN_SUFFIXES: &[&str] = &[
    "希望这对你有帮助。", "希望这对你有帮助！", "希望这对你有帮助", "希望这有帮助。",
    "希望这有帮助！", "希望这有帮助", "希望对你有帮助。", "希望对你有帮助！", "以上是翻译。",
    "以上是翻译！", "以上为翻译。", "以上为翻译！", "（以上是翻译）", "（以上为翻译）",
];
const EN_SUFFIXES: &[&str] = &[
    "hope this helps!", "hope this helps.", "hope this helps", "hope that helps!",
    "hope that helps.", "hope that helps", "let me know if you need anything else.",
    "let me know if you need anything else", "feel free to ask!", "feel free to ask.",
];

fn strip_prefix_ci(text: &str) -> Option<&str> {
    for prefix in CN_PREFIXES { if let Some(rest) = text.strip_prefix(prefix) { return Some(rest); } }
    for prefix in EN_PREFIXES {
        if text.len() >= prefix.len() && text.is_char_boundary(prefix.len()) && text[..prefix.len()].eq_ignore_ascii_case(prefix) {
            return Some(&text[prefix.len()..]);
        }
    }
    None
}

fn strip_suffix_ci(text: &str) -> Option<&str> {
    for suffix in CN_SUFFIXES { if let Some(head) = text.strip_suffix(suffix) { return Some(head); } }
    for suffix in EN_SUFFIXES {
        let at = text.len().saturating_sub(suffix.len());
        if text.len() >= suffix.len() && text.is_char_boundary(at) && text[at..].eq_ignore_ascii_case(suffix) {
            return Some(&text[..at]);
        }
    }
    None
}

fn strip_refusal_affixes(input: &str) -> (String, bool) {
    let mut text = input.trim().to_string();
    let mut changed = false;
    loop {
        let before = text.clone();
        let mut cur = text.trim().to_string();
        if let Some(rest) = strip_prefix_ci(&cur) { cur = rest.trim_start().to_string(); changed = true; }
        if let Some(rest) = strip_suffix_ci(&cur) { cur = rest.trim_end().to_string(); changed = true; }
        text = cur;
        if text == before { break; }
    }
    (text, changed)
}

fn looks_like_refusal(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    const NEEDLES: &[&str] = &[
        "无法翻译", "不能翻译", "抱歉，我无法", "抱歉,我无法", "抱歉，我不能",
        "i can't translate", "i cannot translate", "i'm unable to translate", "as an ai",
    ];
    NEEDLES.iter().any(|needle| lower.contains(needle))
}

/// 译文守卫：剥离中英文拒答/寒暄前后缀，校验占位符完整度，并恢复占位符。
pub fn guard_translation(original_masked: &str, translated: &str, placeholders: &[String]) -> GuardedTranslation {
    let (stripped, stripped_refusal) = strip_refusal_affixes(translated);
    let refusal = stripped.is_empty() || looks_like_refusal(&stripped);
    let missing_placeholders: Vec<String> = placeholders.iter().enumerate().filter_map(|(idx, _)| {
        if placeholders[idx].is_empty() { return None; }
        let token = format!("{{{{__CF{idx}__}}}}");
        (original_masked.contains(&token) && !stripped.contains(&token)).then_some(token)
    }).collect();
    GuardedTranslation {
        text: unmask_protected(&stripped, placeholders),
        ok: !refusal && missing_placeholders.is_empty(),
        stripped_refusal,
        refusal,
        missing_placeholders,
    }
}

fn fnv1a(bytes: &[u8], seed: u64) -> u64 {
    let mut hash = seed;
    for byte in bytes { hash ^= u64::from(*byte); hash = hash.wrapping_mul(0x100000001b3); }
    hash
}

/// 版本化确定性缓存键（`v1-` + 双 FNV-1a 64 位，零新依赖）：模型/目标语言/代码注释模式/原文任一变化都会变键。
pub fn translate_cache_key(model: &str, target_lang: &str, translate_code: bool, text: &str) -> String {
    let mode = if translate_code { "c" } else { "b" };
    let payload = format!("v1\0{model}\0{target_lang}\0{mode}\0{}", text.trim());
    let bytes = payload.as_bytes();
    let first = fnv1a(bytes, 0xcbf29ce484222325);
    let second = fnv1a(bytes, 0x84222325cbf29ce4 ^ (bytes.len() as u64).wrapping_mul(0x9e3779b97f4a7c15));
    format!("v1-{first:016x}{second:016x}")
}

/// 内置本地 OpenAI 兼容网关描述（仅元数据；真实网络请求由 Swift URLSession 执行）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalGatewaySpec {
    pub id: String,
    pub label: String,
    pub base_url: String,
    pub default_key_hint: String,
}

/// 默认本地网关清单：Ollama / LM Studio / Magpie，全部指向本机回环地址。
pub fn default_local_gateways() -> Vec<LocalGatewaySpec> {
    vec![
        LocalGatewaySpec { id: "ollama".into(), label: "Ollama".into(), base_url: "http://127.0.0.1:11434/v1".into(), default_key_hint: String::new() },
        LocalGatewaySpec { id: "lmstudio".into(), label: "LM Studio".into(), base_url: "http://127.0.0.1:1234/v1".into(), default_key_hint: String::new() },
        LocalGatewaySpec { id: "magpie".into(), label: "Magpie".into(), base_url: "http://127.0.0.1:3425/v1".into(), default_key_hint: "magpie".into() },
    ]
}

fn valid_port(port: &str) -> bool {
    !port.is_empty() && port.len() <= 5 && port.chars().all(|c| c.is_ascii_digit())
}

/// 判断 URL 是否指向本机回环地址：仅接受字面 `127.0.0.1`、`[::1]`、`localhost`，防 SSRF。
pub fn is_loopback_url(url: &str) -> bool {
    let trimmed = url.trim();
    let rest = if trimmed.len() >= 7 && trimmed.as_bytes()[..7].eq_ignore_ascii_case(b"http://") { &trimmed[7..] }
        else if trimmed.len() >= 8 && trimmed.as_bytes()[..8].eq_ignore_ascii_case(b"https://") { &trimmed[8..] }
        else { return false; };
    let authority = rest.split(|c| matches!(c, '/' | '?' | '#')).next().unwrap_or("");
    if authority.is_empty() || authority.chars().any(|c| c.is_whitespace() || c.is_control()) { return false; }
    let host_port = authority.rsplit('@').next().unwrap_or("");
    let host = if let Some(after_bracket) = host_port.strip_prefix('[') {
        let Some(close) = after_bracket.find(']') else { return false };
        let tail = &after_bracket[close + 1..];
        if !tail.is_empty() {
            let Some(port) = tail.strip_prefix(':') else { return false };
            if !valid_port(port) { return false; }
        }
        &after_bracket[..close]
    } else {
        let (host, port) = match host_port.rsplit_once(':') { Some((h, p)) => (h, Some(p)), None => (host_port, None) };
        if let Some(port) = port { if !valid_port(port) { return false; } }
        host
    };
    host.eq_ignore_ascii_case("localhost") || host == "127.0.0.1" || host == "::1"
}
