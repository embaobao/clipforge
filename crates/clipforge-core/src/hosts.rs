//! Hosts 管理内核：SwitchHosts 式方案持久化、托管区块安全合并、写入前强校验、自动备份回滚、原子写与审计。
//! 默认存储在 `~/Library/Application Support/ClipForgeNative/hosts.json`；绝不触碰真实 `/etc/hosts`。

use std::collections::BTreeMap;
use std::fs;
use std::net::IpAddr;
use std::path::{Path, PathBuf};
use std::str::FromStr;
use std::time::{SystemTime, UNIX_EPOCH};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use crate::audit_log::{append_event, default_log_dir, AuditEntry};
use crate::diff::{compute_line_diff, DiffLineKind};

/// 托管区块起始标记（逐字节固定）。
pub const HOSTS_START_MARKER: &str = "# --- ClipForge Hosts START ---";
/// 托管区块结束标记（逐字节固定）。
pub const HOSTS_END_MARKER: &str = "# --- ClipForge Hosts END ---";
/// 自动备份最多保留份数。
pub const MAX_HOSTS_BACKUPS: usize = 50;

fn native_support_dir() -> PathBuf {
    let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("."));
    home.join("Library").join("Application Support").join("ClipForgeNative")
}
fn env_path(key: &str) -> Option<PathBuf> {
    std::env::var_os(key).filter(|v| !v.is_empty()).map(PathBuf::from)
}
/// 默认方案库路径：`~/Library/Application Support/ClipForgeNative/hosts.json`。
pub fn default_hosts_store_path() -> PathBuf {
    env_path("CLIPFORGE_NATIVE_HOSTS_STORE").unwrap_or_else(|| native_support_dir().join("hosts.json"))
}
/// 默认目标 hosts 路径：`/etc/hosts`。
pub fn default_hosts_target_path() -> PathBuf {
    env_path("CLIPFORGE_NATIVE_HOSTS_TARGET").unwrap_or_else(|| PathBuf::from("/etc/hosts"))
}
/// 默认备份目录：`~/Library/Application Support/ClipForgeNative/hosts-backups`。
pub fn default_hosts_backup_dir() -> PathBuf {
    env_path("CLIPFORGE_NATIVE_HOSTS_BACKUP_DIR").unwrap_or_else(|| native_support_dir().join("hosts-backups"))
}

/// 一次 Hosts 操作涉及的全部路径（可由请求 JSON 覆盖，便于测试与沙箱隔离）。
#[derive(Clone, Debug)]
pub struct HostPaths { pub store_path: PathBuf, pub target_path: PathBuf, pub backup_dir: PathBuf, pub log_dir: PathBuf }
impl HostPaths {
    /// 从请求读取 `storePath/targetPath/backupDir/logDir` 覆盖项，缺省走标准默认路径。
    pub fn from_request(req: &Value) -> Self {
        let pick = |key: &str, fallback: PathBuf| {
            req.get(key).and_then(Value::as_str).filter(|t| !t.trim().is_empty()).map(PathBuf::from).unwrap_or(fallback)
        };
        Self { store_path: pick("storePath", default_hosts_store_path()),
            target_path: pick("targetPath", default_hosts_target_path()),
            backup_dir: pick("backupDir", default_hosts_backup_dir()), log_dir: pick("logDir", default_log_dir()) }
    }
}

/// 一条 Hosts 方案（camelCase 序列化）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostProfile {
    pub id: String, pub title: String, pub enabled: bool, pub kind: String, pub content: String,
    #[serde(default, skip_serializing_if = "Option::is_none")] pub remote_url: Option<String>,
    pub updated_at: String, pub updated_by: String,
}
/// 校验结果：错误列表、非阻断告警与有效条目数。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct HostsValidation { pub errors: Vec<String>, pub warnings: Vec<String>, pub entry_count: usize }
impl HostsValidation {
    /// 无错误即视为通过校验。
    pub fn valid(&self) -> bool { self.errors.is_empty() }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
struct HostStore {
    #[serde(default)] version: u32,
    #[serde(default)] profiles: Vec<HostProfile>,
}
fn now_secs() -> i64 { SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0) }
fn now_nanos() -> u128 { SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0) }
/// 公历日期换算（Howard Hinnant civil_from_days），零外部依赖。
fn civil(secs: i64) -> (i64, i64, i64, i64, i64, i64) {
    let days = secs.div_euclid(86_400); let rem = secs.rem_euclid(86_400);
    let z = days + 719_468; let era = z.div_euclid(146_097); let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365; let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153; let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 }; let year = yoe + era * 400 + i64::from(month <= 2);
    (year, month, day, rem / 3600, (rem % 3600) / 60, rem % 60)
}
fn iso8601_from_secs(secs: i64) -> String { let (y, m, d, h, mi, s) = civil(secs); format!("{y:04}-{m:02}-{d:02}T{h:02}:{mi:02}:{s:02}Z") }
fn now_iso8601() -> String { iso8601_from_secs(now_secs()) }
fn compact_ts(secs: i64) -> String { let (y, m, d, h, mi, s) = civil(secs); format!("{y:04}{m:02}{d:02}-{h:02}{mi:02}{s:02}") }
fn content_lines(content: &str) -> impl Iterator<Item = (usize, &str)> {
    content.split(|c| c == '\n' || c == '\r').enumerate().map(|(i, line)| (i + 1, line))
}
fn is_hostname(token: &str) -> bool {
    !token.is_empty() && token.len() <= 253
        && token.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_'))
}
fn parsed_domains(content: &str) -> Vec<String> {
    let mut domains = Vec::new();
    for (_, line) in content_lines(content) {
        let code = line.split('#').next().unwrap_or("").trim();
        if code.is_empty() { continue; }
        let mut tokens = code.split_whitespace();
        let Some(ip) = tokens.next() else { continue };
        if IpAddr::from_str(ip).is_ok() { domains.extend(tokens.filter(|t| is_hostname(t)).map(|t| t.to_ascii_lowercase())); }
    }
    domains
}

/// 校验单段 Hosts 内容：拒绝 NUL/非法控制字符/非法 IP/非法域名，覆盖保留域名产出告警。
pub fn validate_hosts_content(content: &str) -> HostsValidation {
    let mut out = HostsValidation::default();
    let mut line_no = 1usize;
    for ch in content.chars() {
        if ch == '\n' { line_no += 1; continue; }
        if ch == '\0' { out.errors.push(format!("第 {line_no} 行包含非法 NUL 字符")); }
        else if ch.is_control() && !matches!(ch, '\r' | '\t') { out.errors.push(format!("第 {line_no} 行包含非法控制字符 U+{:04X}", ch as u32)); }
    }
    for (idx, raw) in content_lines(content) {
        let code = raw.split('#').next().unwrap_or("").trim();
        if code.is_empty() { continue; }
        let mut tokens = code.split_whitespace(); let ip_token = tokens.next().unwrap_or("");
        if IpAddr::from_str(ip_token).is_err() { out.errors.push(format!("第 {idx} 行 IP 非法: {ip_token}")); continue; }
        let domains: Vec<&str> = tokens.collect();
        if domains.is_empty() { out.errors.push(format!("第 {idx} 行缺少域名")); continue; }
        let mut line_ok = true;
        for domain in &domains {
            if !is_hostname(domain) { out.errors.push(format!("第 {idx} 行域名非法: {domain}")); line_ok = false; continue; }
            let lower = domain.to_ascii_lowercase();
            if lower == "localhost" || lower == "broadcasthost" { out.warnings.push(format!("第 {idx} 行覆盖系统保留域名 {domain}")); }
        }
        if line_ok { out.entry_count += 1; }
    }
    out
}

/// 校验一组方案：内容错误带方案标题前缀，跨方案重复域名产出非阻断告警。
pub fn validate_profiles(profiles: &[HostProfile]) -> HostsValidation {
    let mut out = HostsValidation::default();
    let mut seen: BTreeMap<String, (String, String)> = BTreeMap::new();
    for profile in profiles {
        let single = validate_hosts_content(&profile.content);
        out.errors.extend(single.errors.into_iter().map(|e| format!("方案「{}」: {e}", profile.title)));
        out.warnings.extend(single.warnings.into_iter().map(|w| format!("方案「{}」: {w}", profile.title)));
        out.entry_count += single.entry_count;
        for domain in parsed_domains(&profile.content) {
            match seen.get(&domain) {
                Some((title, id)) if id != &profile.id =>
                    out.warnings.push(format!("域名 {domain} 在方案「{title}」与「{}」中重复", profile.title)),
                Some(_) => {}, None => { seen.insert(domain, (profile.title.clone(), profile.id.clone())); }
            }
        }
    }
    out
}

/// 定位托管区块标记行；发现孤立/重复/顺序错误标记一律报错（fail-closed）。
pub fn locate_managed_block(base: &str) -> Result<Option<(usize, usize, usize, usize)>, String> {
    let (mut start, mut end, mut offset) = (None, None, 0usize);
    for line in base.split_inclusive('\n') {
        let bare = line.trim_end_matches('\n').trim_end_matches('\r');
        if bare == HOSTS_START_MARKER {
            if start.is_some() { return Err("发现重复的 HOSTS_START_MARKER，拒绝修改".to_string()); }
            start = Some((offset, offset + line.len()));
        } else if bare == HOSTS_END_MARKER {
            if end.is_some() { return Err("发现重复的 HOSTS_END_MARKER，拒绝修改".to_string()); }
            end = Some((offset, offset + line.len()));
        } offset += line.len();
    }
    match (start, end) {
        (None, None) => Ok(None),
        (Some((s0, s1)), Some((e0, e1))) =>
            if e0 < s1 { Err("托管区块标记顺序错误：END 在 START 之前".to_string()) } else { Ok(Some((s0, s1, e0, e1))) },
        _ => Err("托管区块标记不完整：START 与 END 必须成对出现".to_string()),
    }
}
fn split_outside(base: &str) -> Result<(String, String, bool), String> {
    match locate_managed_block(base)? {
        None => Ok((base.to_string(), String::new(), false)),
        Some((s0, _s1, _e0, e1)) => Ok((base[..s0].to_string(), base[e1..].to_string(), true)),
    }
}

/// 由启用方案生成单个托管区块文本（无启用方案时返回空串）。
pub fn managed_block(profiles: &[HostProfile]) -> String {
    let enabled: Vec<&HostProfile> = profiles.iter().filter(|p| p.enabled).collect();
    if enabled.is_empty() { return String::new(); }
    let mut out = String::from(HOSTS_START_MARKER); out.push('\n');
    for profile in enabled {
        out.push_str(&format!("# Profile: {} ({})\n", profile.title.trim(), profile.id));
        let body = profile.content.replace("\r\n", "\n").replace('\r', "\n");
        let body = body.trim_matches('\n');
        if !body.trim().is_empty() { out.push_str(body); out.push('\n'); }
    }
    out.push_str(HOSTS_END_MARKER); out.push('\n');
    out
}

/// 合并系统 hosts 与启用方案：标记外内容逐字节保留；无启用方案时移除托管区块。
pub fn compose_etc_hosts(base: &str, profiles: &[HostProfile]) -> Result<String, String> {
    let (prefix, suffix, _) = split_outside(base)?;
    let block = managed_block(profiles);
    if block.is_empty() { return Ok(format!("{prefix}{suffix}")); }
    let mut out = prefix;
    if !out.is_empty() && !out.ends_with('\n') { out.push('\n'); }
    out.push_str(&block); out.push_str(&suffix);
    Ok(out)
}

fn read_target(path: &Path) -> Result<String, String> {
    match fs::read_to_string(path) { Ok(text) => Ok(text), Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
        Err(e) => Err(format!("读取目标 hosts 失败: {e}")) }
}
fn target_writable(path: &Path) -> bool {
    if path.exists() { return fs::OpenOptions::new().write(true).open(path).is_ok(); }
    path.parent().map(|p| p.is_dir() && !fs::metadata(p).map(|m| m.permissions().readonly()).unwrap_or(true)).unwrap_or(false)
}
fn target_owner(path: &Path) -> String {
    #[cfg(unix)] {
        use std::os::unix::fs::MetadataExt;
        if let Ok(meta) = fs::metadata(path) { return format!("{}:{}", meta.uid(), meta.gid()); }
    }
    String::new()
}
fn line_delta(old: &str, new: &str) -> (usize, usize) {
    let lines = compute_line_diff(old, new);
    (lines.iter().filter(|l| l.kind == DiffLineKind::Add).count(), lines.iter().filter(|l| l.kind == DiffLineKind::Del).count())
}

/// 读取 hosts.json 方案库（文件不存在返回空列表）。
pub fn load_profiles(path: &Path) -> Result<Vec<HostProfile>, String> {
    match fs::read_to_string(path) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Vec::new()),
        Err(e) => Err(format!("读取 hosts 方案失败: {e}")),
        Ok(text) => {
            let value: Value = serde_json::from_str(&text).map_err(|e| format!("hosts.json 解析失败: {e}"))?;
            if value.is_array() { serde_json::from_value(value).map_err(|e| format!("hosts.json 方案无效: {e}")) }
            else { serde_json::from_value::<HostStore>(value).map(|s| s.profiles).map_err(|e| format!("hosts.json 方案无效: {e}")) }
        }
    }
}
fn temp_path_for(path: &Path) -> PathBuf { let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("hosts.tmp"); path.with_file_name(format!(".{name}.{}.{}.tmp", std::process::id(), now_nanos())) }
fn atomic_write(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let tmp = temp_path_for(path); fs::write(&tmp, bytes)?;
    if let Err(err) = fs::rename(&tmp, path) { let _ = fs::remove_file(&tmp); return Err(err); }
    Ok(())
}
/// 原子保存方案库（tmp + rename）。
pub fn save_profiles(path: &Path, profiles: &[HostProfile]) -> Result<(), String> {
    if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
        fs::create_dir_all(parent).map_err(|e| format!("创建 hosts 配置目录失败: {e}"))?;
    }
    let text = serde_json::to_string_pretty(&HostStore { version: 1, profiles: profiles.to_vec() })
        .map_err(|e| format!("序列化 hosts 方案失败: {e}"))?;
    atomic_write(path, text.as_bytes()).map_err(|e| format!("保存 hosts 方案失败: {e}"))
}

fn backup_files(backup_dir: &Path) -> Vec<(String, PathBuf)> {
    let mut items = Vec::new();
    if let Ok(entries) = fs::read_dir(backup_dir) {
        for entry in entries.flatten() {
            let path = entry.path();
            if path.extension().and_then(|e| e.to_str()) != Some("hosts") { continue; }
            if let Some(stem) = path.file_stem().and_then(|s| s.to_str()) { items.push((stem.to_string(), path)); }
        }
    } items.sort_by(|a, b| b.0.cmp(&a.0)); items
}
fn write_backup(backup_dir: &Path, content: &str) -> Result<String, String> {
    fs::create_dir_all(backup_dir).map_err(|e| format!("创建 hosts 备份目录失败: {e}"))?;
    let stamp = compact_ts(now_secs()); let mut seq = 1u32;
    let id = loop { let candidate = format!("{stamp}-{seq}");
        if !backup_dir.join(format!("{candidate}.hosts")).exists() { break candidate; } seq += 1; };
    fs::write(backup_dir.join(format!("{id}.hosts")), content.as_bytes())
        .map_err(|e| format!("写入 hosts 备份失败: {e}"))?;
    for (_, path) in backup_files(backup_dir).into_iter().skip(MAX_HOSTS_BACKUPS) { let _ = fs::remove_file(path); }
    Ok(id)
}
fn backup_infos(backup_dir: &Path) -> Vec<Value> {
    backup_files(backup_dir).into_iter().map(|(id, path)| {
        let meta = fs::metadata(&path).ok(); let size = meta.as_ref().map(|m| m.len()).unwrap_or(0);
        let created_at = meta.as_ref().and_then(|m| m.modified().ok())
            .map(|t| t.duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0))
            .map(iso8601_from_secs).unwrap_or_default();
        let lines = fs::read_to_string(&path).map(|t| t.lines().count()).unwrap_or(0);
        json!({ "id": id, "createdAt": created_at, "size": size, "lines": lines, "path": path.to_string_lossy() })
    }).collect()
}

/// 写目标 hosts：先同目录 temp + rename；目录不可写时回退直接覆写可写文件，否则提示授权。
fn write_target(path: &Path, content: &str) -> Result<Option<String>, String> {
    if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
        if !parent.exists() { fs::create_dir_all(parent).map_err(|e| format!("创建目标目录失败: {e}"))?; }
    }
    let tmp = temp_path_for(path); let atomic_result = fs::write(&tmp, content.as_bytes()).and_then(|_| fs::rename(&tmp, path));
    match atomic_result {
        Ok(()) => Ok(None),
        Err(err) if err.kind() == std::io::ErrorKind::PermissionDenied => {
            let _ = fs::remove_file(&tmp);
            match fs::write(path, content.as_bytes()) {
                Ok(()) => Ok(Some("目标目录不可写，已直接覆写目标文件（变更前备份已完成）".to_string())),
                Err(d) if d.kind() == std::io::ErrorKind::PermissionDenied =>
                    Err("无写入权限，请先在设置 → Hosts 管理完成一次授权".to_string()),
                Err(d) => Err(format!("写入目标 hosts 失败: {d}")),
            }
        }
        Err(err) => { let _ = fs::remove_file(&tmp); Err(format!("原子写入目标 hosts 失败: {err}")) }
    }
}

fn enabled_profiles(profiles: &[HostProfile]) -> Vec<HostProfile> {
    profiles.iter().filter(|p| p.enabled).cloned().collect()
}
fn audit(paths: &HostPaths, actor: &str, action: &str, detail: String) {
    let _ = append_event(&paths.log_dir, AuditEntry {
        plugin: "hosts".to_string(), action: action.to_string(), engine: actor.to_string(),
        status: "ok".to_string(), detail: Some(detail), ..AuditEntry::default()
    });
}

fn apply_internal(paths: &HostPaths, profiles: &[HostProfile], actor: &str, preview_only: bool) -> Result<Value, String> {
    let enabled = enabled_profiles(profiles); let validation = validate_profiles(&enabled);
    if !validation.valid() { return Err(format!("Hosts 校验失败: {}", validation.errors.join("; "))); }
    let base = read_target(&paths.target_path)?; let composed = compose_etc_hosts(&base, &enabled)?;
    let (added, removed) = line_delta(&base, &composed);
    if preview_only {
        return Ok(json!({ "ok": true, "applied": false, "previewOnly": true, "backupId": Value::Null,
            "addedLines": added, "removedLines": removed, "warnings": validation.warnings, "composed": composed }));
    }
    let mut warnings = validation.warnings; let mut backup_id: Option<String> = None;
    if composed != base {
        backup_id = Some(write_backup(&paths.backup_dir, &base)?);
        if let Some(warning) = write_target(&paths.target_path, &composed)? { warnings.push(warning); }
    }
    audit(paths, actor, "apply", format!("profiles={} enabled={} added={} removed={} backup={}",
        profiles.len(), enabled.len(), added, removed, backup_id.clone().unwrap_or_default()));
    Ok(json!({ "ok": true, "applied": true, "previewOnly": false, "backupId": backup_id,
        "addedLines": added, "removedLines": removed, "warnings": warnings, "composed": composed }))
}

fn status_value(paths: &HostPaths) -> Result<Value, String> {
    let profiles = load_profiles(&paths.store_path)?; let base = read_target(&paths.target_path)?;
    let present = locate_managed_block(&base)?.is_some(); let backups = backup_infos(&paths.backup_dir);
    let last_applied = backups.first().and_then(|b| b.get("createdAt").cloned()).unwrap_or(Value::Null);
    let enabled = enabled_profiles(&profiles);
    Ok(json!({ "ok": true, "writable": target_writable(&paths.target_path), "owner": target_owner(&paths.target_path),
        "targetPath": paths.target_path.to_string_lossy(), "managedBlockPresent": present,
        "profileCount": profiles.len(), "enabledCount": enabled.len(), "backupCount": backups.len(),
        "lastAppliedAt": last_applied, "activeEntriesCount": validate_profiles(&enabled).entry_count }))
}
fn list_value(paths: &HostPaths) -> Result<Value, String> {
    let profiles = load_profiles(&paths.store_path)?; let validation = validate_profiles(&profiles);
    if !validation.valid() { return Err(format!("Hosts 校验失败: {}", validation.errors.join("; "))); }
    let base = read_target(&paths.target_path)?; let (prefix, suffix, _) = split_outside(&base)?;
    Ok(json!({ "ok": true, "profiles": profiles, "systemHosts": format!("{prefix}{suffix}"),
        "managedBlock": managed_block(&profiles), "status": status_value(paths)?, "warnings": validation.warnings }))
}
fn preview_value(paths: &HostPaths) -> Result<Value, String> {
    let profiles = load_profiles(&paths.store_path)?; let enabled = enabled_profiles(&profiles);
    let validation = validate_profiles(&enabled);
    if !validation.valid() { return Err(format!("Hosts 校验失败: {}", validation.errors.join("; "))); }
    let base = read_target(&paths.target_path)?; let composed = compose_etc_hosts(&base, &enabled)?;
    let (added, removed) = line_delta(&base, &composed);
    Ok(json!({ "ok": true, "composed": composed, "managedBlock": managed_block(&enabled),
        "addedLines": added, "removedLines": removed, "warnings": validation.warnings }))
}

fn new_profile_id() -> String { format!("p-{:x}", now_nanos() ^ u128::from(std::process::id())) }
fn str_field(v: &Value, key: &str) -> Option<String> { v.get(key).and_then(Value::as_str).map(str::to_string) }
fn bool_field(v: &Value, key: &str) -> Option<bool> { v.get(key).and_then(Value::as_bool) }
fn req_str(req: &Value, key: &str) -> Result<String, String> {
    str_field(req, key).filter(|t| !t.trim().is_empty()).ok_or_else(|| format!("missing string field `{key}`"))
}
fn resolve_actor(req: &Value, default_actor: &str) -> String {
    match req.get("actor").or_else(|| req.get("updatedBy")).and_then(Value::as_str) {
        Some("human") => "human".to_string(), Some("mcp") => "mcp".to_string(), _ => default_actor.to_string(),
    }
}
fn maybe_apply(out: &mut Value, paths: &HostPaths, profiles: &[HostProfile], req: &Value, actor: &str) -> Result<(), String> {
    if bool_field(req, "apply").unwrap_or(false) {
        let applied = apply_internal(paths, profiles, actor, false)?;
        out["applied"] = json!(applied["applied"].as_bool().unwrap_or(true));
    }
    Ok(())
}
fn upsert_value(paths: &HostPaths, req: &Value, actor: &str) -> Result<Value, String> {
    let raw = req.get("profile").filter(|v| v.is_object()).unwrap_or(req);
    let get = |key: &str| str_field(raw, key).or_else(|| str_field(req, key));
    let id = get("id").filter(|t| !t.trim().is_empty()).unwrap_or_else(new_profile_id);
    let title = get("title").filter(|t| !t.trim().is_empty()).unwrap_or_else(|| id.clone());
    let kind = get("kind").map(|t| t.trim().to_ascii_lowercase()).unwrap_or_else(|| "local".to_string());
    if !matches!(kind.as_str(), "local" | "remote") { return Err(format!("invalid profile kind: {kind}")); }
    let content = get("content").unwrap_or_default();
    let validation = validate_hosts_content(&content);
    if !validation.valid() { return Err(format!("Hosts 内容校验失败: {}", validation.errors.join("; "))); }
    let remote_url = get("remoteUrl").or_else(|| str_field(raw, "remote_url"));
    let enabled = bool_field(raw, "enabled").or_else(|| bool_field(req, "enabled")).unwrap_or(true);
    let mut profiles = load_profiles(&paths.store_path)?;
    let profile = HostProfile { id: id.clone(), title, enabled, kind, content, remote_url,
        updated_at: now_iso8601(), updated_by: actor.to_string() };
    match profiles.iter().position(|item| item.id == id) {
        Some(pos) => profiles[pos] = profile.clone(), None => profiles.push(profile.clone()),
    }
    save_profiles(&paths.store_path, &profiles)?;
    let warnings = validate_profiles(&profiles).warnings;
    let mut out = json!({ "ok": true, "profile": profile, "profiles": profiles, "warnings": warnings });
    maybe_apply(&mut out, paths, &profiles, req, actor)?;
    Ok(out)
}
fn toggle_value(paths: &HostPaths, req: &Value, actor: &str) -> Result<Value, String> {
    let id = req_str(req, "id")?; let mut profiles = load_profiles(&paths.store_path)?;
    let pos = profiles.iter().position(|item| item.id == id).ok_or_else(|| format!("profile not found: {id}"))?;
    profiles[pos].enabled = bool_field(req, "enabled").unwrap_or(!profiles[pos].enabled);
    profiles[pos].updated_at = now_iso8601();
    profiles[pos].updated_by = actor.to_string();
    let profile = profiles[pos].clone(); save_profiles(&paths.store_path, &profiles)?;
    let mut out = json!({ "ok": true, "profile": profile, "profiles": profiles });
    maybe_apply(&mut out, paths, &profiles, req, actor)?;
    Ok(out)
}
fn delete_value(paths: &HostPaths, req: &Value, actor: &str) -> Result<Value, String> {
    let id = req_str(req, "id")?; let mut profiles = load_profiles(&paths.store_path)?;
    let pos = profiles.iter().position(|item| item.id == id).ok_or_else(|| format!("profile not found: {id}"))?;
    profiles.remove(pos); save_profiles(&paths.store_path, &profiles)?;
    let mut out = json!({ "ok": true, "deleted": true, "profiles": profiles });
    maybe_apply(&mut out, paths, &profiles, req, actor)?;
    Ok(out)
}
fn rollback_value(paths: &HostPaths, req: &Value, actor: &str) -> Result<Value, String> {
    let backups = backup_files(&paths.backup_dir);
    let requested = str_field(req, "id").or_else(|| str_field(req, "backupId"));
    let (id, path) = match requested {
        Some(raw) => {
            let stem = raw.trim().trim_end_matches(".hosts").to_string();
            if stem.is_empty() || stem.contains('/') || stem.contains('\\') || stem.contains("..") {
                return Err("invalid backup id".to_string());
            }
            let path = paths.backup_dir.join(format!("{stem}.hosts"));
            if !path.is_file() { return Err(format!("backup not found: {raw}")); }
            (stem, path)
        }
        None => backups.first().cloned().ok_or_else(|| "没有可用备份".to_string())?,
    };
    let content = fs::read_to_string(&path).map_err(|e| format!("读取备份失败: {e}"))?;
    let current = match fs::read_to_string(&paths.target_path) { Ok(text) => Some(text),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None, Err(e) => return Err(format!("读取目标 hosts 失败: {e}")) };
    let safety = match current { Some(text) => Some(write_backup(&paths.backup_dir, &text)?), None => None };
    let _ = write_target(&paths.target_path, &content)?;
    audit(paths, actor, "rollback", format!("restored={id} safety={}", safety.clone().unwrap_or_default()));
    Ok(json!({ "ok": true, "restoredBackupId": id, "safetyBackupId": safety }))
}
fn validate_value(req: &Value) -> Result<Value, String> {
    let report = match req.get("content") {
        Some(Value::String(text)) => validate_hosts_content(text),
        _ => validate_profiles(&load_profiles(&HostPaths::from_request(req).store_path)?),
    };
    Ok(json!({ "ok": true, "valid": report.valid(), "errors": report.errors,
        "warnings": report.warnings, "entryCount": report.entry_count }))
}

/// 统一 Hosts 动作分发（C ABI 与 MCP 共用）；`default_actor` 指定缺省修改来源。
pub fn dispatch(req: &Value, default_actor: &str) -> Result<Value, String> {
    let action = req.get("action").and_then(Value::as_str).unwrap_or("").trim();
    let paths = HostPaths::from_request(req);
    let actor = resolve_actor(req, default_actor);
    match action {
        "status" => status_value(&paths),
        "list" => list_value(&paths),
        "upsert" => upsert_value(&paths, req, &actor),
        "toggle" => toggle_value(&paths, req, &actor),
        "delete" => delete_value(&paths, req, &actor),
        "preview" => preview_value(&paths),
        "apply" => apply_internal(&paths, &load_profiles(&paths.store_path)?, &actor,
            bool_field(req, "previewOnly").unwrap_or(false)),
        "backups" => Ok(json!({ "ok": true, "backups": backup_infos(&paths.backup_dir) })),
        "rollback" => rollback_value(&paths, req, &actor),
        "validate" => validate_value(req),
        other => Err(format!("unknown hosts action: {other}")),
    }
}
