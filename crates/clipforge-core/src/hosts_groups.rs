//! Hosts 分组摘要、有效分组名归一化与内容/跨方案校验辅助；
//! 与 `hosts.rs` 单源共享，保证 C ABI、MCP 与 UI 的分组语义一致。

use std::collections::BTreeMap;
use std::net::IpAddr;
use std::str::FromStr;

use serde::{Deserialize, Deserializer, Serialize};
use serde_json::{json, Value};

use crate::hosts::{
    apply_internal, load_profiles, now_iso8601, save_profiles, HostPaths, HostProfile,
    HostsValidation,
};

/// 缺失或空分组统一归属的展示组名（SwitchHosts 习惯）。
pub const DEFAULT_GROUP_NAME: &str = "默认";

/// 分组汇总（camelCase）：供 UI 与 Agent 直接展示。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostGroupSummary {
    /// 有效分组名（空分组归一为「默认」）。
    pub name: String,
    /// 组内方案总数。
    pub profile_count: usize,
    /// 组内启用方案数。
    pub enabled_count: usize,
    /// 组内是否所有方案均已启用。
    pub all_enabled: bool,
}

/// 归一化分组字符串：trim 后非空才保留，空串/纯空白/None 统一为 None。
pub fn normalize_group(raw: Option<String>) -> Option<String> {
    raw.map(|text| text.trim().to_string())
        .filter(|text| !text.is_empty())
}

/// 反序列化 `group` 字段：兼容旧数据缺失，并把空字符串规范化为 None。
pub(crate) fn deserialize_group<'de, D>(deserializer: D) -> Result<Option<String>, D::Error>
where
    D: Deserializer<'de>,
{
    Ok(normalize_group(Option::<String>::deserialize(deserializer)?))
}

/// 方案对外展示的有效分组名：非空 trim 值优先，否则统一为「默认」。
pub fn effective_group_name(profile: &HostProfile) -> &str {
    profile
        .group
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .unwrap_or(DEFAULT_GROUP_NAME)
}

/// 判断方案是否属于给定有效分组名（入参先 trim）。
pub fn profile_in_group(profile: &HostProfile, group: &str) -> bool {
    effective_group_name(profile) == group.trim()
}

/// 按有效分组名汇总全量方案：默认分组排最前，其余按 name 字典序。
pub fn summarize_groups(profiles: &[HostProfile]) -> Vec<HostGroupSummary> {
    let mut buckets: BTreeMap<&str, (usize, usize)> = BTreeMap::new();
    for profile in profiles {
        let entry = buckets.entry(effective_group_name(profile)).or_insert((0, 0));
        entry.0 += 1;
        if profile.enabled {
            entry.1 += 1;
        }
    }
    let mut groups: Vec<HostGroupSummary> = buckets
        .into_iter()
        .map(|(name, (profile_count, enabled_count))| HostGroupSummary {
            name: name.to_string(),
            profile_count,
            enabled_count,
            all_enabled: profile_count > 0 && enabled_count == profile_count,
        })
        .collect();
    groups.sort_by(|a, b| {
        match (a.name == DEFAULT_GROUP_NAME, b.name == DEFAULT_GROUP_NAME) {
            (true, false) => std::cmp::Ordering::Less,
            (false, true) => std::cmp::Ordering::Greater,
            _ => a.name.cmp(&b.name),
        }
    });
    groups
}

/// 整组切换：省略 enabled 时当前全开则全关、否则全开；apply 仅执行一次校验与热应用。
pub(crate) fn toggle_group_value(
    paths: &HostPaths,
    group: &str,
    req: &Value,
    actor: &str,
) -> Result<Value, String> {
    let group = group.trim();
    let mut profiles = load_profiles(&paths.store_path)?;
    let affected: Vec<usize> = profiles
        .iter()
        .enumerate()
        .filter(|(_, profile)| effective_group_name(profile) == group)
        .map(|(index, _)| index)
        .collect();
    if affected.is_empty() {
        return Err(format!("group not found: {group}"));
    }
    let all_enabled = affected.iter().all(|&index| profiles[index].enabled);
    let enabled = req
        .get("enabled")
        .and_then(Value::as_bool)
        .unwrap_or(!all_enabled);
    let stamp = now_iso8601();
    let mut affected_ids = Vec::with_capacity(affected.len());
    for index in affected {
        let profile = &mut profiles[index];
        profile.enabled = enabled;
        profile.updated_at = stamp.clone();
        profile.updated_by = actor.to_string();
        affected_ids.push(profile.id.clone());
    }
    save_profiles(&paths.store_path, &profiles)?;
    let mut out = json!({
        "ok": true,
        "group": group,
        "enabled": enabled,
        "affectedIds": affected_ids,
        "profiles": profiles,
        "groups": summarize_groups(&profiles),
        "applied": false
    });
    if req.get("apply").and_then(Value::as_bool).unwrap_or(false) {
        let applied = apply_internal(paths, &profiles, actor, false)?;
        out["applied"] = json!(applied["applied"].as_bool().unwrap_or(true));
        for key in ["backupId", "addedLines", "removedLines", "warnings"] {
            if let Some(value) = applied.get(key) {
                out[key] = value.clone();
            }
        }
    }
    Ok(out)
}

fn content_lines(content: &str) -> impl Iterator<Item = (usize, &str)> {
    content
        .split(|c| c == '\n' || c == '\r')
        .enumerate()
        .map(|(i, line)| (i + 1, line))
}

fn is_hostname(token: &str) -> bool {
    !token.is_empty()
        && token.len() <= 253
        && token
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_'))
}

fn parsed_domains(content: &str) -> Vec<String> {
    let mut domains = Vec::new();
    for (_, line) in content_lines(content) {
        let code = line.split('#').next().unwrap_or("").trim();
        if code.is_empty() {
            continue;
        }
        let mut tokens = code.split_whitespace();
        let Some(ip) = tokens.next() else { continue };
        if IpAddr::from_str(ip).is_ok() {
            domains.extend(
                tokens
                    .filter(|t| is_hostname(t))
                    .map(|t| t.to_ascii_lowercase()),
            );
        }
    }
    domains
}

/// 校验单段 Hosts 内容：拒绝 NUL/非法控制字符/非法 IP/非法域名，覆盖保留域名产出告警。
pub fn validate_hosts_content(content: &str) -> HostsValidation {
    let mut out = HostsValidation::default();
    let mut line_no = 1usize;
    for ch in content.chars() {
        if ch == '\n' {
            line_no += 1;
            continue;
        }
        if ch == '\0' {
            out.errors.push(format!("第 {line_no} 行包含非法 NUL 字符"));
        } else if ch.is_control() && !matches!(ch, '\r' | '\t') {
            out.errors
                .push(format!("第 {line_no} 行包含非法控制字符 U+{:04X}", ch as u32));
        }
    }
    for (idx, raw) in content_lines(content) {
        let code = raw.split('#').next().unwrap_or("").trim();
        if code.is_empty() {
            continue;
        }
        let mut tokens = code.split_whitespace();
        let ip_token = tokens.next().unwrap_or("");
        if IpAddr::from_str(ip_token).is_err() {
            out.errors.push(format!("第 {idx} 行 IP 非法: {ip_token}"));
            continue;
        }
        let domains: Vec<&str> = tokens.collect();
        if domains.is_empty() {
            out.errors.push(format!("第 {idx} 行缺少域名"));
            continue;
        }
        let mut line_ok = true;
        for domain in &domains {
            if !is_hostname(domain) {
                out.errors.push(format!("第 {idx} 行域名非法: {domain}"));
                line_ok = false;
                continue;
            }
            let lower = domain.to_ascii_lowercase();
            if lower == "localhost" || lower == "broadcasthost" {
                out.warnings
                    .push(format!("第 {idx} 行覆盖系统保留域名 {domain}"));
            }
        }
        if line_ok {
            out.entry_count += 1;
        }
    }
    out
}

/// 校验一组方案：内容错误带方案标题前缀，跨方案重复域名产出非阻断告警。
pub fn validate_profiles(profiles: &[HostProfile]) -> HostsValidation {
    let mut out = HostsValidation::default();
    let mut seen: BTreeMap<String, (String, String)> = BTreeMap::new();
    for profile in profiles {
        let single = validate_hosts_content(&profile.content);
        out.errors.extend(
            single
                .errors
                .into_iter()
                .map(|e| format!("方案「{}」: {e}", profile.title)),
        );
        out.warnings.extend(
            single
                .warnings
                .into_iter()
                .map(|w| format!("方案「{}」: {w}", profile.title)),
        );
        out.entry_count += single.entry_count;
        for domain in parsed_domains(&profile.content) {
            match seen.get(&domain) {
                Some((title, id)) if id != &profile.id => out.warnings.push(format!(
                    "域名 {domain} 在方案「{title}」与「{}」中重复",
                    profile.title
                )),
                Some(_) => {}
                None => {
                    seen.insert(domain, (profile.title.clone(), profile.id.clone()));
                }
            }
        }
    }
    out
}
