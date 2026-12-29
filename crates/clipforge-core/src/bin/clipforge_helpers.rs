//! `clipforge` CLI 辅助模块：全局选项任意位置解析、子命令选项、内容来源读取、
//! Hosts 项目声明同步与 `init-project` 模板；全部复用 `clipforge_core` 单源逻辑。

use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

use serde_json::{json, Map, Value};

use clipforge_core::app_config::default_app_config_path;
use clipforge_core::hosts::{self, DEFAULT_GROUP_NAME};

/// 带退出码的 CLI 错误：1 = 业务/校验失败，2 = 参数错误。
#[derive(Clone, Debug)]
pub struct CliError { pub code: i32, pub message: String }
impl CliError {
    pub fn usage(message: impl Into<String>) -> Self { Self { code: 2, message: message.into() } }
    pub fn fail(message: impl Into<String>) -> Self { Self { code: 1, message: message.into() } }
}

/// 可出现在任意位置的全局选项（`--json` 默认 false，`actor` 默认 `cli`）。
#[derive(Clone, Debug, Default)]
pub struct Globals {
    pub json: bool, pub help: bool,
    pub store: Option<PathBuf>, pub target: Option<PathBuf>,
    pub backup_dir: Option<PathBuf>, pub log_dir: Option<PathBuf>,
    pub config: Option<PathBuf>, pub db: Option<PathBuf>, pub actor: String,
}
impl Globals {
    /// MCP 工具配置路径：`--config` 优先，否则走统一默认 `app-config.json`。
    pub fn config_path(&self) -> PathBuf { self.config.clone().unwrap_or_else(default_app_config_path) }
    /// 把 `--store/--target/--backup-dir/--log-dir` 注入 hosts 请求对象。
    pub fn apply_hosts_paths(&self, map: &mut Map<String, Value>) {
        let pairs: [(&str, &Option<PathBuf>); 4] = [
            ("storePath", &self.store), ("targetPath", &self.target),
            ("backupDir", &self.backup_dir), ("logDir", &self.log_dir),
        ];
        for (key, value) in pairs {
            if let Some(path) = value { map.insert(key.to_string(), json!(path.to_string_lossy())); }
        }
    }
}

const GLOBAL_VALUE_FLAGS: &[&str] = &["actor", "store", "target", "backup-dir", "log-dir", "config", "db"];

/// 第一遍扫描：抽取全局选项（`--flag value` 或 `--flag=value`），其余 token 原样返回。
pub fn parse_globals(args: &[String]) -> Result<(Globals, Vec<String>), CliError> {
    let mut globals = Globals { actor: "cli".to_string(), ..Globals::default() };
    let mut rest = Vec::new();
    let mut index = 0usize;
    while index < args.len() {
        let arg = &args[index];
        if arg == "--json" { globals.json = true; index += 1; continue; }
        if arg == "-h" || arg == "--help" { globals.help = true; index += 1; continue; }
        let Some(body) = arg.strip_prefix("--") else { rest.push(arg.clone()); index += 1; continue; };
        let (name, inline) = match body.split_once('=') { Some((n, v)) => (n, Some(v.to_string())), None => (body, None) };
        if !GLOBAL_VALUE_FLAGS.contains(&name) { rest.push(arg.clone()); index += 1; continue; }
        let value = inline.or_else(|| { index += 1; args.get(index).cloned() })
            .ok_or_else(|| CliError::usage(format!("全局选项 --{name} 缺少值")))?;
        if value.trim().is_empty() { return Err(CliError::usage(format!("全局选项 --{name} 不能为空"))); }
        match name {
            "actor" => globals.actor = value,
            "store" => globals.store = Some(PathBuf::from(value)),
            "target" => globals.target = Some(PathBuf::from(value)),
            "backup-dir" => globals.backup_dir = Some(PathBuf::from(value)),
            "log-dir" => globals.log_dir = Some(PathBuf::from(value)),
            "config" => globals.config = Some(PathBuf::from(value)),
            "db" => globals.db = Some(PathBuf::from(value)),
            _ => unreachable!(),
        }
        index += 1;
    }
    Ok((globals, rest))
}

/// 子命令选项解析结果：位置参数与 `--flag[=value]` 选项列表。
pub struct CmdArgs { pub positional: Vec<String>, entries: Vec<(String, Option<String>)> }

/// 解析子命令剩余参数；只接受白名单内的值选项与布尔选项，未知选项算参数错误。
pub fn parse_args(tokens: &[String], value_flags: &[&str], bool_flags: &[&str]) -> Result<CmdArgs, CliError> {
    let mut positional = Vec::new();
    let mut entries = Vec::new();
    let mut index = 0usize;
    while index < tokens.len() {
        let token = &tokens[index];
        if let Some(body) = token.strip_prefix("--") {
            let (name, inline) = match body.split_once('=') { Some((n, v)) => (n, Some(v.to_string())), None => (body, None) };
            if bool_flags.contains(&name) {
                if inline.is_some() { return Err(CliError::usage(format!("选项 --{name} 不接受值"))); }
                entries.push((name.to_string(), None));
            } else if value_flags.contains(&name) {
                let value = inline.or_else(|| { index += 1; tokens.get(index).cloned() })
                    .ok_or_else(|| CliError::usage(format!("选项 --{name} 缺少值")))?;
                entries.push((name.to_string(), Some(value)));
            } else {
                return Err(CliError::usage(format!("未知选项: {token}")));
            }
        } else if token.starts_with('-') && token != "-" {
            return Err(CliError::usage(format!("未知选项: {token}")));
        } else {
            positional.push(token.clone());
        }
        index += 1;
    }
    Ok(CmdArgs { positional, entries })
}

impl CmdArgs {
    /// 取值选项（同名以最后一次为准）；布尔选项返回 None。
    pub fn get(&self, key: &str) -> Option<&str> {
        self.entries.iter().rev().find(|(n, v)| n == key && v.is_some()).and_then(|(_, v)| v.as_deref())
    }
    pub fn has(&self, key: &str) -> bool { self.entries.iter().any(|(n, _)| n == key) }
    /// 解析 `true|false` 值选项；非法值算参数错误。
    pub fn bool_opt(&self, key: &str) -> Result<Option<bool>, CliError> {
        match self.get(key) { None => Ok(None), Some(raw) => parse_bool(raw).map(Some).ok_or_else(|| CliError::usage(format!("选项 --{key} 需要 true 或 false，实际为: {raw}"))) }
    }
    /// 拒绝意外的位置参数。
    pub fn ensure_no_positional(&self, context: &str) -> Result<(), CliError> {
        match self.positional.first() { Some(extra) => Err(CliError::usage(format!("{context} 不接受位置参数: {extra}"))), None => Ok(()) }
    }
}

fn parse_bool(raw: &str) -> Option<bool> {
    match raw.trim().to_ascii_lowercase().as_str() { "true" | "1" | "yes" => Some(true), "false" | "0" | "no" => Some(false), _ => None }
}

/// 读取 `--content <文本> | --file <路径> | --stdin` 三个互斥来源之一。
pub fn read_content(args: &CmdArgs, required: bool) -> Result<Option<String>, CliError> {
    let mut sources = Vec::new();
    if args.get("content").is_some() { sources.push("--content"); }
    if args.get("file").is_some() { sources.push("--file"); }
    if args.has("stdin") { sources.push("--stdin"); }
    if sources.len() > 1 { return Err(CliError::usage(format!("以下来源只能指定一个: {}", sources.join(" / ")))); }
    let content = match sources.first().copied() {
        Some("--content") => Some(args.get("content").unwrap_or_default().to_string()),
        Some("--file") => { let path = args.get("file").unwrap_or_default(); Some(fs::read_to_string(path).map_err(|e| CliError::fail(format!("读取文件失败 {path}: {e}")))?) }
        Some("--stdin") => { let mut text = String::new(); io::stdin().read_to_string(&mut text).map_err(|e| CliError::fail(format!("读取标准输入失败: {e}")))?; Some(text) }
        _ => None,
    };
    if required && content.is_none() { return Err(CliError::usage("缺少内容来源：请指定 --content、--file 或 --stdin")); }
    Ok(content)
}

/// 构造 hosts 请求：合并 `action`、路径覆盖与可选字段（`extra` 应为 JSON 对象）。
pub fn hosts_request(globals: &Globals, action: &str, extra: Value) -> Value {
    let mut map = match extra { Value::Object(map) => map, _ => Map::new() };
    map.insert("action".to_string(), json!(action));
    globals.apply_hosts_paths(&mut map);
    Value::Object(map)
}

/// 项目同步条目（解析 `.json` 声明或纯 Hosts 文件后归一化）。
struct SyncEntry { id: String, title: String, group: Option<String>, enabled: Option<bool>, content: String, remote_url: Option<String> }

/// `hosts sync`：幂等 upsert 到共享 `hosts.json`；`--apply` 且非 `--dry-run` 时末尾只应用一次。
pub fn sync_hosts(
    globals: &Globals, file: &str, group_override: Option<&str>, apply: bool, dry_run: bool,
) -> Result<Value, CliError> {
    let path = Path::new(file);
    let text = fs::read_to_string(path).map_err(|e| CliError::fail(format!("读取同步文件失败 {file}: {e}")))?;
    let is_json = path.extension().and_then(|ext| ext.to_str()).map(|ext| ext.eq_ignore_ascii_case("json")).unwrap_or(false);
    let cli_group = group_override.map(str::trim).filter(|g| !g.is_empty()).map(str::to_string);
    let mut entries = Vec::new();
    let mut used_ids: Vec<String> = Vec::new();
    let output_group;

    if is_json {
        let value: Value = serde_json::from_str(&text).map_err(|e| CliError::fail(format!("sync JSON 解析失败: {e}")))?;
        let (doc_group, items) = parse_json_profiles(&value)?;
        for (index, item) in items.iter().enumerate() {
            let title = item.get("title").and_then(Value::as_str).map(str::trim).filter(|t| !t.is_empty())
                .ok_or_else(|| CliError::fail(format!("profiles[{index}] 缺少非空 title")))?.to_string();
            let content = item.get("content").and_then(Value::as_str).ok_or_else(|| CliError::fail(format!("profiles[{index}] 缺少字符串 content")))?.to_string();
            let id = match item.get("id").and_then(Value::as_str).map(str::trim).filter(|t| !t.is_empty()) { Some(id) => id.to_string(), None => unique_slug(&title, index + 1, &used_ids) };
            used_ids.push(id.clone());
            let group = item.get("group").and_then(Value::as_str).map(str::trim).filter(|g| !g.is_empty()).map(str::to_string).or_else(|| cli_group.clone()).or_else(|| doc_group.clone());
            let enabled = match item.get("enabled") { None => None, Some(Value::Bool(flag)) => Some(*flag), Some(_) => return Err(CliError::fail(format!("profiles[{index}].enabled 必须是布尔值"))) };
            let remote_url = item.get("remoteUrl").or_else(|| item.get("remote_url")).and_then(Value::as_str).map(str::trim).filter(|u| !u.is_empty()).map(str::to_string);
            entries.push(SyncEntry { id, title, group, enabled, content, remote_url });
        }
        output_group = cli_group.or(doc_group);
    } else {
        let title = path.file_stem().and_then(|stem| stem.to_str()).filter(|stem| !stem.trim().is_empty()).or_else(|| path.file_name().and_then(|name| name.to_str())).unwrap_or("hosts").to_string();
        let group = cli_group.or_else(|| default_dir_group(path));
        let id = unique_slug(&title, 1, &used_ids);
        entries.push(SyncEntry { id, title, group: group.clone(), enabled: Some(true), content: text, remote_url: None });
        output_group = group;
    }

    let store_path = globals.store.clone().unwrap_or_else(hosts::default_hosts_store_path);
    let existing = hosts::load_profiles(&store_path).map_err(CliError::fail)?;
    let mut profiles_out = Vec::new();
    let mut warnings: Vec<String> = Vec::new();
    for entry in &entries {
        let enabled = entry.enabled.unwrap_or_else(|| existing.iter().find(|p| p.id == entry.id).map(|p| p.enabled).unwrap_or(true));
        let mut request = json!({ "id": entry.id, "title": entry.title, "enabled": enabled, "content": entry.content });
        if let Some(group) = &entry.group { request["group"] = json!(group); }
        if let Some(url) = &entry.remote_url { request["remoteUrl"] = json!(url); }
        let out = hosts::dispatch(&hosts_request(globals, "upsert", request), &globals.actor)
            .map_err(|e| CliError::fail(format!("同步方案 {} 失败: {e}", entry.id)))?;
        if let Some(profile) = out.get("profile") { profiles_out.push(profile.clone()); }
        collect_warnings(&out, &mut warnings);
    }

    let mut applied = false;
    let mut preview_only = dry_run;
    if apply && !dry_run {
        let out = hosts::dispatch(&hosts_request(globals, "apply", json!({})), &globals.actor)
            .map_err(|e| CliError::fail(format!("合并应用失败: {e}")))?;
        applied = out.get("applied").and_then(Value::as_bool).unwrap_or(true);
        collect_warnings(&out, &mut warnings);
    } else if dry_run {
        let out = hosts::dispatch(&hosts_request(globals, "apply", json!({ "previewOnly": true })), &globals.actor)
            .map_err(|e| CliError::fail(format!("预览校验失败: {e}")))?;
        preview_only = true;
        collect_warnings(&out, &mut warnings);
    }
    Ok(json!({
        "ok": true, "syncedCount": entries.len(), "group": output_group,
        "applied": applied, "previewOnly": preview_only, "profiles": profiles_out, "warnings": warnings,
    }))
}

fn parse_json_profiles(value: &Value) -> Result<(Option<String>, Vec<Map<String, Value>>), CliError> {
    let (file_group, items) = match value {
        Value::Array(items) => (None, items.as_slice()),
        Value::Object(obj) => {
            let group = obj.get("group").and_then(Value::as_str).map(str::trim).filter(|g| !g.is_empty()).map(str::to_string);
            (group, obj.get("profiles").and_then(Value::as_array).ok_or_else(|| CliError::fail("sync JSON 缺少 profiles 数组"))?.as_slice())
        }
        _ => return Err(CliError::fail("sync JSON 需为对象（含 profiles）或顶层数组")),
    };
    let mut profiles = Vec::new();
    for (index, item) in items.iter().enumerate() {
        profiles.push(item.as_object().ok_or_else(|| CliError::fail(format!("profiles[{index}] 必须是 JSON 对象")))?.clone());
    }
    Ok((file_group, profiles))
}

fn collect_warnings(out: &Value, warnings: &mut Vec<String>) {
    for item in out.get("warnings").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str) {
        if !warnings.iter().any(|w| w == item) { warnings.push(item.to_string()); }
    }
}

fn slugify(title: &str, ordinal: usize) -> String {
    let mut slug = String::new();
    for ch in title.trim().chars() {
        if ch.is_alphanumeric() { slug.extend(ch.to_lowercase()); }
        else if (ch.is_whitespace() || matches!(ch, '-' | '_' | '.' | '/' | '\\' | ':')) && !slug.is_empty() && !slug.ends_with('-') { slug.push('-'); }
    }
    let slug = slug.trim_matches('-').to_string();
    if slug.is_empty() { format!("profile-{ordinal}") } else { slug }
}

fn unique_slug(title: &str, ordinal: usize, used: &[String]) -> String {
    let base = slugify(title, ordinal);
    if !used.iter().any(|id| id == &base) { return base; }
    let mut suffix = 2usize;
    loop {
        let candidate = format!("{base}-{suffix}");
        if !used.iter().any(|id| id == &candidate) { return candidate; }
        suffix += 1;
    }
}

fn cwd_name() -> Option<String> {
    std::env::current_dir().ok().and_then(|cwd| cwd.file_name().map(|name| name.to_string_lossy().to_string())).filter(|name| !name.trim().is_empty())
}

fn default_dir_group(path: &Path) -> Option<String> {
    let name = path.parent().filter(|p| !p.as_os_str().is_empty()).and_then(|dir| dir.file_name().and_then(|name| name.to_str()).map(str::to_string)).or_else(cwd_name);
    name.map(|name| name.trim().to_string()).filter(|name| !name.is_empty())
}

/// `hosts init-project`：生成 `.clipforge/hosts.json` 声明模板（默认含一条禁用示例方案）。
pub fn init_project(dir: Option<&str>, group: Option<&str>, force: bool) -> Result<Value, CliError> {
    let dir_path = PathBuf::from(dir.unwrap_or(".clipforge"));
    let file_path = dir_path.join("hosts.json");
    if file_path.exists() && !force {
        return Err(CliError::fail(format!("项目声明文件已存在: {}（如需覆盖请加 --force）", file_path.display())));
    }
    let resolved_group = group.map(str::trim).filter(|g| !g.is_empty()).map(str::to_string).unwrap_or_else(default_project_group);
    let content = "# 项目示例方案：确认后把 enabled 改为 true 再执行同步\n127.0.0.1 api.local\n";
    let template = json!({
        "group": resolved_group,
        "profiles": [{ "id": "example-local", "title": "示例方案（默认禁用）", "group": resolved_group, "enabled": false, "content": content }]
    });
    let text = serde_json::to_string_pretty(&template).map_err(|e| CliError::fail(format!("序列化模板失败: {e}")))?;
    fs::create_dir_all(&dir_path).map_err(|e| CliError::fail(format!("创建目录失败 {}: {e}", dir_path.display())))?;
    fs::write(&file_path, format!("{text}\n")).map_err(|e| CliError::fail(format!("写入声明文件失败 {}: {e}", file_path.display())))?;
    Ok(json!({ "ok": true, "path": file_path.to_string_lossy(), "group": resolved_group, "created": true }))
}

fn default_project_group() -> String { cwd_name().unwrap_or_else(|| DEFAULT_GROUP_NAME.to_string()) }
