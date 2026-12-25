//! 翻译遮罩与防注入包裹纯逻辑：把围栏代码块、行内代码、URL、POSIX/Windows 路径、`#issue`、
//! scoped npm 包、`{{var}}`、`$ENV` 替换为不碰撞原文的 `{{__CFi__}}` 占位符，并在译文守卫后恢复。
//! 由 `translate_pipeline` 统一 re-export，零外部依赖。

use serde::{Deserialize, Serialize};

/// 遮罩结果：`masked` 中受保护片段替换为 `{{__CF0__}}` 形式占位符，`placeholders` 按索引保存原文。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MaskResult { pub masked: String, pub placeholders: Vec<String> }

struct Masker<'a> { original: &'a str, next: usize, placeholders: Vec<String> }

impl<'a> Masker<'a> {
    fn new(original: &'a str) -> Self { Self { original, next: 0, placeholders: Vec::new() } }
    /// 分配一个不与原文碰撞的占位符并登记原值。
    fn mask_slice(&mut self, out: &mut String, value: &str) {
        loop {
            let token = format!("{{{{__CF{}__}}}}", self.next);
            self.next += 1;
            if !self.original.contains(&token) {
                self.placeholders.push(value.to_string());
                out.push_str(&token);
                return;
            }
            // 索引与占位符表一一对应：碰撞索引留空位，保证 unmask 能按索引恢复。
            self.placeholders.push(String::new());
        }
    }
}

const PATH_PREFIXES: &[&str] = &[
    "/Users/", "/home/", "/etc/", "/var/", "/tmp/", "/opt/", "/usr/", "/bin/", "/lib/",
    "/src/", "/app/", "/mnt/", "/proc/", "/dev/", "/Applications/", "/Library/", "/System/",
    "/Volumes/",
];

/// 遮罩受保护片段；`translate_code_comments=true` 时保留围栏内注释文本供翻译。
pub fn mask_protected(text: &str, translate_code_comments: bool) -> MaskResult {
    let mut masker = Masker::new(text);
    let mut out = String::with_capacity(text.len());
    let lines: Vec<&str> = text.split('\n').collect();
    let mut i = 0usize;
    let mut first = true;
    while i < lines.len() {
        if !first { out.push('\n'); }
        first = false;
        let line = lines[i];
        let trimmed = line.trim_start();
        let Some((ch, len)) = fence_open(trimmed) else {
            out.push_str(&mask_inline(line, &mut masker));
            i += 1;
            continue;
        };
        let mut end = i + 1;
        while end < lines.len() && !is_fence_close(lines[end].trim_start(), ch, len) {
            end += 1;
        }
        if !translate_code_comments {
            let block = lines[i..=end.min(lines.len() - 1)].join("\n");
            masker.mask_slice(&mut out, &block);
            i = end + 1;
            continue;
        }
        masker.mask_slice(&mut out, line);
        i += 1;
        while i < lines.len() && !is_fence_close(lines[i].trim_start(), ch, len) {
            out.push('\n');
            let inner = lines[i];
            let inner_trimmed = inner.trim_start();
            if let Some(prefix_len) = comment_prefix_len(inner_trimmed) {
                let indent = inner.len() - inner_trimmed.len();
                masker.mask_slice(&mut out, &inner[..indent + prefix_len]);
                out.push_str(&mask_inline(&inner[indent + prefix_len..], &mut masker));
            } else {
                masker.mask_slice(&mut out, inner);
            }
            i += 1;
        }
        if i < lines.len() {
            out.push('\n');
            masker.mask_slice(&mut out, lines[i]);
            i += 1;
        }
    }
    MaskResult { masked: out, placeholders: masker.placeholders }
}

fn fence_open(trimmed: &str) -> Option<(char, usize)> {
    let ch = trimmed.chars().next()?;
    if ch != '`' && ch != '~' { return None; }
    let len = trimmed.chars().take_while(|c| *c == ch).count();
    (len >= 3).then_some((ch, len))
}

fn is_fence_close(trimmed: &str, ch: char, len: usize) -> bool {
    let count = trimmed.chars().take_while(|c| *c == ch).count();
    count >= len && trimmed[count..].trim().is_empty()
}

fn comment_prefix_len(trimmed: &str) -> Option<usize> {
    let marker = if trimmed.starts_with("//") || trimmed.starts_with("--") { 2 }
        else if trimmed.starts_with('#') && !trimmed.starts_with("#!") && !trimmed.starts_with("#[") { 1 }
        else { return None; };
    Some(marker + usize::from(trimmed.as_bytes().get(marker) == Some(&b' ')))
}

fn is_word_byte(byte: u8) -> bool { byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'.' | b'-' | b'/' | b'@') }
fn token_boundary(bytes: &[u8], at: usize) -> bool { at == 0 || !is_word_byte(bytes[at - 1]) }
fn is_ident(byte: u8) -> bool { byte.is_ascii_alphanumeric() || byte == b'_' }
fn count_run(bytes: &[u8], at: usize, needle: u8) -> usize { bytes[at..].iter().take_while(|b| **b == needle).count() }

fn find_backtick_close(rest: &str, run: usize) -> Option<usize> {
    let bytes = rest.as_bytes();
    (0..=bytes.len().saturating_sub(run)).find(|&i| bytes[i..i + run].iter().all(|b| *b == b'`'))
}

fn trim_url_len(raw: &str) -> usize {
    let mut end = raw.len();
    loop {
        let Some(ch) = raw[..end].chars().next_back() else { break };
        let unmatched_paren = ch == ')' && raw[..end].matches('(').count() < raw[..end].matches(')').count();
        if matches!(ch, '.' | ',' | ';' | ':' | '!' | '?') || unmatched_paren { end -= ch.len_utf8(); }
        else { break; }
    }
    end
}

fn match_path_at(line: &str, at: usize) -> Option<usize> {
    if !token_boundary(line.as_bytes(), at) { return None; }
    let rest = &line[at..];
    let prefix_len = PATH_PREFIXES.iter().find(|p| rest.starts_with(**p)).map(|p| p.len()).or_else(|| {
        if rest.starts_with("../") { Some(3) } else if rest.starts_with("~/") || rest.starts_with("./") { Some(2) } else { None }
    })?;
    let bytes = line.as_bytes();
    let mut end = at + prefix_len;
    while end < bytes.len() {
        let c = bytes[end];
        if c.is_ascii_whitespace() || matches!(c, b'"' | b'\'' | b'`' | b'<' | b'>' | b')' | b',' | b';' | b':' | b'!' | b'?' | b']' | b'}') { break; }
        end += 1;
    }
    while end > at + prefix_len && matches!(bytes[end - 1], b'.' | b',' | b';' | b':' | b'!' | b'?') { end -= 1; }
    (end > at + prefix_len).then_some(end)
}

fn token_end(bytes: &[u8], at: usize) -> usize {
    let mut end = at;
    while end < bytes.len() && (bytes[end].is_ascii_alphanumeric() || matches!(bytes[end], b'_' | b'.' | b'-' | b'/')) { end += 1; }
    end
}

fn looks_like_rel_path(token: &str) -> bool {
    if !token.contains('/') || token.starts_with('/') || token.contains("://") { return false; }
    let parts: Vec<&str> = token.split('/').collect();
    if parts.len() < 2 { return false; }
    let valid = parts.iter().all(|p| !p.is_empty() && p.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-')));
    if !valid { return false; }
    if parts.len() >= 3 { return true; }
    matches!(parts[1].rsplit_once('.'), Some((_, ext)) if !ext.is_empty() && ext.len() <= 8 && ext.chars().all(|c| c.is_ascii_alphabetic()))
}

fn scoped_package_end(bytes: &[u8], at: usize) -> Option<usize> {
    let mut end = at + 1;
    let name_start = end;
    while end < bytes.len() && (bytes[end].is_ascii_alphanumeric() || matches!(bytes[end], b'.' | b'_' | b'-')) { end += 1; }
    if end == name_start || bytes.get(end) != Some(&b'/') { return None; }
    end += 1;
    let pkg_start = end;
    while end < bytes.len() && (bytes[end].is_ascii_alphanumeric() || matches!(bytes[end], b'.' | b'_' | b'-')) { end += 1; }
    (end > pkg_start).then_some(end)
}

fn brace_placeholder_end(bytes: &[u8], at: usize) -> Option<usize> {
    let limit = (at + 128).min(bytes.len());
    let mut end = at + 2;
    while end + 1 < limit {
        if bytes[end] == b'}' && bytes[end + 1] == b'}' { return (end > at + 2).then_some(end + 2); }
        if bytes[end] == b'\n' { return None; }
        end += 1;
    }
    None
}

fn env_var_end(bytes: &[u8], at: usize) -> Option<usize> {
    let first = *bytes.get(at + 1)?;
    if !(first.is_ascii_uppercase() || first == b'_') { return None; }
    let mut end = at + 1;
    while end < bytes.len() && (bytes[end].is_ascii_uppercase() || bytes[end].is_ascii_digit() || bytes[end] == b'_') { end += 1; }
    if end - (at + 1) < 2 || bytes.get(end).is_some_and(|b| is_ident(*b)) { return None; }
    Some(end)
}

fn mask_inline(line: &str, masker: &mut Masker<'_>) -> String {
    let bytes = line.as_bytes();
    let mut out = String::with_capacity(line.len());
    let mut i = 0usize;
    while i < bytes.len() {
        let b = bytes[i];
        if b == b'`' {
            let run = count_run(bytes, i, b'`');
            if let Some(rel) = find_backtick_close(&line[i + run..], run) {
                let end = i + run + rel + run;
                masker.mask_slice(&mut out, &line[i..end]);
                i = end;
                continue;
            }
        }
        let rest = &line[i..];
        let is_url = (rest.len() >= 7 && rest.as_bytes()[..7].eq_ignore_ascii_case(b"http://"))
            || (rest.len() >= 8 && rest.as_bytes()[..8].eq_ignore_ascii_case(b"https://"));
        if is_url {
            let mut end = i;
            while end < bytes.len() && !bytes[end].is_ascii_whitespace() && !matches!(bytes[end], b'<' | b'>' | b'"' | b'\'' | b'`') { end += 1; }
            let keep = trim_url_len(&line[i..end]);
            if keep > 0 {
                masker.mask_slice(&mut out, &line[i..i + keep]);
                out.push_str(&line[i + keep..end]);
                i = end;
                continue;
            }
        }
        if i + 2 < bytes.len() && bytes[i].is_ascii_alphabetic() && bytes[i + 1] == b':'
            && matches!(bytes[i + 2], b'\\' | b'/') && token_boundary(bytes, i)
        {
            let mut end = i + 3;
            while end < bytes.len() {
                let c = bytes[end];
                if c.is_ascii_whitespace() || matches!(c, b'"' | b'\'' | b'`' | b'<' | b'>' | b'|' | b'*' | b'?') { break; }
                if bytes[i + 2] == b'/' && matches!(c, b')' | b',' | b';') { break; }
                end += 1;
            }
            while end > i + 3 && matches!(bytes[end - 1], b'.' | b',' | b';' | b':' | b'!' | b'?') { end -= 1; }
            if end > i + 3 {
                masker.mask_slice(&mut out, &line[i..end]);
                i = end;
                continue;
            }
        }
        if let Some(end) = match_path_at(line, i) {
            masker.mask_slice(&mut out, &line[i..end]);
            i = end;
            continue;
        }
        if token_boundary(bytes, i) && (b.is_ascii_alphanumeric() || b == b'.') {
            let end = token_end(bytes, i);
            let token = &line[i..end];
            if looks_like_rel_path(token) {
                masker.mask_slice(&mut out, token);
                i = end;
                continue;
            }
        }
        if b == b'#' && (i == 0 || bytes[i - 1].is_ascii_whitespace() || bytes[i - 1] == b'(') {
            let mut j = i + 1;
            while j < bytes.len() && j - i <= 5 && bytes[j].is_ascii_digit() { j += 1; }
            if j > i + 1 && bytes.get(j).is_none_or(|c| !is_ident(*c)) {
                masker.mask_slice(&mut out, &line[i..j]);
                i = j;
                continue;
            }
        }
        if b == b'@' && token_boundary(bytes, i) {
            if let Some(end) = scoped_package_end(bytes, i) {
                masker.mask_slice(&mut out, &line[i..end]);
                i = end;
                continue;
            }
        }
        if b == b'{' && bytes.get(i + 1) == Some(&b'{') {
            if let Some(end) = brace_placeholder_end(bytes, i) {
                masker.mask_slice(&mut out, &line[i..end]);
                i = end;
                continue;
            }
        }
        if b == b'$' {
            if let Some(end) = env_var_end(bytes, i) {
                masker.mask_slice(&mut out, &line[i..end]);
                i = end;
                continue;
            }
        }
        let ch = rest.chars().next().unwrap_or(' ');
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

/// 恢复被遮罩的受保护片段：按索引把 `{{__CFi__}}` 替换回原文。
pub fn unmask_protected(text: &str, placeholders: &[String]) -> String {
    let mut out = text.to_string();
    for (idx, value) in placeholders.iter().enumerate() {
        if value.is_empty() {
            continue;
        }
        let token = format!("{{{{__CF{idx}__}}}}");
        if out.contains(&token) { out = out.replace(&token, value); }
    }
    out
}

/// 用 `<source_text>...</source_text>` 包裹原文；内部 `</source_text>` 插零宽空格防提示词注入。
pub fn wrap_source_text(text: &str) -> String {
    let lower = text.to_ascii_lowercase();
    let mut safe = String::with_capacity(text.len() + 8);
    let mut last = 0usize;
    let mut from = 0usize;
    while let Some(pos) = lower[from..].find("</source_text>") {
        let start = from + pos;
        safe.push_str(&text[last..start]);
        safe.push_str("</source_\u{200b}text>");
        last = start + "</source_text>".len();
        from = last;
    }
    safe.push_str(&text[last..]);
    format!("<source_text>\n{safe}\n</source_text>")
}
