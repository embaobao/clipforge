//! ClipForge 标准轻量 CLI：零第三方运行时的纯 Rust 入口（std + clipforge_core + serde_json）。
//! 单源复用 Hosts 内核、MCP 工具注册表与统一配置：`hosts` / `tool` / `clips` / `plugins` / `config` / `version`。
//! 约定：`--json` 只输出干净 JSON（错误为 `{"ok":false,"error":"..."}`），退出码 0 成功 / 1 业务失败 / 2 参数错误。

mod clipforge_helpers;

use std::io::{self, Write};

use serde_json::{json, Value};

use clipforge_core::hosts::{self, DEFAULT_GROUP_NAME};
use clipforge_core::mcp_registry::{dispatch_tool, tool_specs};

use clipforge_helpers::{
    hosts_request, init_project, parse_args, parse_globals, read_content, sync_hosts, CliError, CmdArgs, Globals,
};

fn main() {
    let argv: Vec<String> = std::env::args().skip(1).collect();
    let (globals, rest) = match parse_globals(&argv) {
        Ok(parsed) => parsed,
        Err(err) => { report_error(&err, argv.iter().any(|arg| arg == "--json")); std::process::exit(err.code); }
    };
    if globals.help { print_help(); return; }
    let exit_code = match run(&globals, &rest) {
        Ok(()) => 0,
        Err(err) => { report_error(&err, globals.json); err.code }
    };
    std::process::exit(exit_code);
}

fn report_error(err: &CliError, json_mode: bool) {
    if json_mode {
        let value = json!({ "ok": false, "error": err.message });
        write_stdout(&serde_json::to_string(&value).unwrap_or_else(|_| "{\"ok\":false}".to_string()));
    } else {
        eprintln!("错误: {}", err.message);
    }
}

fn write_stdout(text: &str) { let _ = writeln!(io::stdout().lock(), "{text}"); }
fn print_json(value: &Value) { write_stdout(&serde_json::to_string(value).unwrap_or_else(|_| "{}".to_string())); }
fn print_with(globals: &Globals, value: &Value, human: fn(&Value) -> String) {
    if globals.json { print_json(value); } else { write_stdout(&human(value)); }
}
fn print_pretty(globals: &Globals, value: &Value) {
    if globals.json { print_json(value); } else { write_stdout(&serde_json::to_string_pretty(value).unwrap_or_else(|_| "{}".to_string())); }
}

fn parse_cmd(rest: &[String], value_flags: &[&str], bool_flags: &[&str], context: &str) -> Result<CmdArgs, CliError> {
    let args = parse_args(rest, value_flags, bool_flags)?;
    args.ensure_no_positional(context)?;
    Ok(args)
}

fn run(globals: &Globals, rest: &[String]) -> Result<(), CliError> {
    let Some(command) = rest.first() else { print_help(); return Err(CliError::usage("缺少子命令")); };
    let tail = &rest[1..];
    match command.as_str() {
        "version" => cmd_version(globals, tail),
        "hosts" => cmd_hosts(globals, tail),
        "tool" => cmd_tool(globals, tail),
        "clips" => cmd_clips(globals, tail),
        "plugins" => cmd_plugins(globals, tail),
        "config" => cmd_config(globals, tail),
        "help" => { print_help(); Ok(()) }
        other => Err(CliError::usage(format!("未知子命令: {other}（使用 clipforge --help 查看帮助）"))),
    }
}

fn cmd_version(globals: &Globals, tail: &[String]) -> Result<(), CliError> {
    parse_cmd(tail, &[], &[], "version")?;
    let value = json!({
        "ok": true, "name": "clipforge", "version": env!("CARGO_PKG_VERSION"),
        "abiSymbols": 48, "mcpTools": tool_specs().len(),
    });
    print_with(globals, &value, |v| {
        format!("clipforge {}（ABI {} / MCP 工具 {}）", v["version"].as_str().unwrap_or(""), v["abiSymbols"], v["mcpTools"])
    });
    Ok(())
}

fn cmd_hosts(globals: &Globals, tail: &[String]) -> Result<(), CliError> {
    let sub = tail.first().map(String::as_str).ok_or_else(|| {
        CliError::usage("hosts 缺少子命令：status|list|upsert|toggle|delete|preview|apply|validate|backups|rollback|sync|init-project")
    })?;
    let rest = &tail[1..];
    match sub {
        "status" => { parse_cmd(rest, &[], &[], "hosts status")?; dispatch_hosts(globals, hosts_request(globals, "status", json!({})), format_hosts_status) }
        "list" => {
            let args = parse_cmd(rest, &["group"], &[], "hosts list")?;
            let extra = args.get("group").map(|g| json!({ "group": g })).unwrap_or_else(|| json!({}));
            dispatch_hosts(globals, hosts_request(globals, "list", extra), format_hosts_list)
        }
        "upsert" => cmd_hosts_upsert(globals, rest),
        "toggle" => {
            let args = parse_cmd(rest, &["id", "group", "enabled"], &["apply"], "hosts toggle")?;
            let (id, group) = (args.get("id"), args.get("group"));
            match (id, group) {
                (Some(_), Some(_)) => return Err(CliError::usage("--id 与 --group 只能二选一")),
                (None, None) => return Err(CliError::usage("hosts toggle 需要 --id 或 --group")),
                _ => {}
            }
            let mut extra = json!({});
            if let Some(id) = id { extra["id"] = json!(id); }
            if let Some(group) = group { extra["group"] = json!(group); }
            if let Some(enabled) = args.bool_opt("enabled")? { extra["enabled"] = json!(enabled); }
            if args.has("apply") { extra["apply"] = json!(true); }
            dispatch_hosts(globals, hosts_request(globals, "toggle", extra), format_hosts_toggle)
        }
        "delete" => {
            let args = parse_cmd(rest, &["id"], &["apply"], "hosts delete")?;
            let id = args.get("id").ok_or_else(|| CliError::usage("hosts delete 需要 --id"))?;
            let mut extra = json!({ "id": id });
            if args.has("apply") { extra["apply"] = json!(true); }
            dispatch_hosts(globals, hosts_request(globals, "delete", extra), format_hosts_delete)
        }
        "preview" => { parse_cmd(rest, &[], &[], "hosts preview")?; dispatch_hosts(globals, hosts_request(globals, "preview", json!({})), format_hosts_preview) }
        "apply" => {
            let args = parse_cmd(rest, &[], &["dry-run"], "hosts apply")?;
            let extra = if args.has("dry-run") { json!({ "previewOnly": true }) } else { json!({}) };
            dispatch_hosts(globals, hosts_request(globals, "apply", extra), format_hosts_apply)
        }
        "validate" => cmd_hosts_validate(globals, rest),
        "backups" => { parse_cmd(rest, &[], &[], "hosts backups")?; dispatch_hosts(globals, hosts_request(globals, "backups", json!({})), format_hosts_backups) }
        "rollback" => {
            let args = parse_cmd(rest, &["id"], &[], "hosts rollback")?;
            let id = args.get("id").ok_or_else(|| CliError::usage("hosts rollback 需要 --id <backupId>"))?;
            dispatch_hosts(globals, hosts_request(globals, "rollback", json!({ "id": id })), format_hosts_rollback)
        }
        "sync" => {
            let args = parse_cmd(rest, &["file", "group"], &["apply", "dry-run"], "hosts sync")?;
            let file = args.get("file").ok_or_else(|| CliError::usage("hosts sync 需要 --file <path>"))?;
            let out = sync_hosts(globals, file, args.get("group"), args.has("apply"), args.has("dry-run"))?;
            print_with(globals, &out, format_hosts_sync);
            Ok(())
        }
        "init-project" => {
            let args = parse_cmd(rest, &["dir", "group"], &["force"], "hosts init-project")?;
            let out = init_project(args.get("dir"), args.get("group"), args.has("force"))?;
            print_with(globals, &out, format_hosts_init);
            Ok(())
        }
        other => Err(CliError::usage(format!("未知 hosts 子命令: {other}"))),
    }
}

fn dispatch_hosts(globals: &Globals, request: Value, human: fn(&Value) -> String) -> Result<(), CliError> {
    let out = hosts::dispatch(&request, &globals.actor).map_err(CliError::fail)?;
    print_with(globals, &out, human);
    Ok(())
}

fn cmd_hosts_upsert(globals: &Globals, rest: &[String]) -> Result<(), CliError> {
    let value_flags = ["id", "title", "group", "content", "file", "remote-url", "enabled"];
    let args = parse_args(rest, &value_flags, &["stdin", "apply"])?;
    args.ensure_no_positional("hosts upsert")?;
    let id = args.get("id").ok_or_else(|| CliError::usage("hosts upsert 需要 --id"))?;
    let title = args.get("title").ok_or_else(|| CliError::usage("hosts upsert 需要 --title"))?;
    let content = read_content(&args, false)?.unwrap_or_default();
    let mut extra = json!({ "id": id, "title": title, "content": content });
    if let Some(group) = args.get("group") { extra["group"] = json!(group); }
    if let Some(url) = args.get("remote-url") { extra["remoteUrl"] = json!(url); }
    if let Some(enabled) = args.bool_opt("enabled")? { extra["enabled"] = json!(enabled); }
    if args.has("apply") { extra["apply"] = json!(true); }
    dispatch_hosts(globals, hosts_request(globals, "upsert", extra), format_hosts_upsert)
}

fn cmd_hosts_validate(globals: &Globals, rest: &[String]) -> Result<(), CliError> {
    let args = parse_args(rest, &["content", "file"], &["stdin"])?;
    args.ensure_no_positional("hosts validate")?;
    let extra = read_content(&args, false)?.map(|content| json!({ "content": content })).unwrap_or_else(|| json!({}));
    let out = hosts::dispatch(&hosts_request(globals, "validate", extra), &globals.actor).map_err(CliError::fail)?;
    if out.get("valid").and_then(Value::as_bool) == Some(false) {
        let errors = out.get("errors").and_then(Value::as_array)
            .map(|items| items.iter().filter_map(Value::as_str).collect::<Vec<_>>().join("; ")).unwrap_or_default();
        return Err(CliError::fail(format!("Hosts 校验失败: {errors}")));
    }
    print_with(globals, &out, format_hosts_validate);
    Ok(())
}

fn apply_db_env(globals: &Globals) {
    if let Some(db) = &globals.db { std::env::set_var("CLIPFORGE_NATIVE_DB", db); }
}

fn cmd_tool(globals: &Globals, tail: &[String]) -> Result<(), CliError> {
    let args = parse_args(tail, &["args"], &[])?;
    if args.positional.len() != 1 {
        return Err(CliError::usage("tool 需要且只接受一个 MCP 工具名（如 clipforge.hosts.list）"));
    }
    let tool_name = &args.positional[0];
    let mut tool_args: Value = serde_json::from_str(args.get("args").unwrap_or("{}"))
        .map_err(|e| CliError::usage(format!("--args JSON 解析失败: {e}")))?;
    if !tool_args.is_object() { return Err(CliError::usage("--args 必须是 JSON 对象")); }
    if tool_name.starts_with("clipforge.hosts.") {
        if let Some(map) = tool_args.as_object_mut() {
            globals.apply_hosts_paths(map);
            map.entry("actor".to_string()).or_insert_with(|| json!(globals.actor));
        }
    }
    apply_db_env(globals);
    let out = dispatch_tool(&globals.config_path(), tool_name, &tool_args).map_err(CliError::fail)?;
    print_pretty(globals, &out);
    Ok(())
}

fn parse_limit(raw: &str) -> Result<i64, CliError> {
    raw.trim().parse::<i64>().ok().filter(|limit| *limit > 0)
        .ok_or_else(|| CliError::usage(format!("--limit 需要正整数，实际为: {raw}")))
}

fn split_tags(raw: &str) -> Vec<String> {
    raw.split(|ch: char| ch == ',' || ch == '，' || ch.is_whitespace())
        .map(|tag| tag.trim().trim_start_matches('#').trim().to_string())
        .filter(|tag| !tag.is_empty()).collect()
}

fn cmd_clips(globals: &Globals, tail: &[String]) -> Result<(), CliError> {
    let sub = tail.first().map(String::as_str).ok_or_else(|| CliError::usage("clips 缺少子命令：list|search|capture"))?;
    let rest = &tail[1..];
    let (tool_name, tool_args) = match sub {
        "list" => {
            let args = parse_cmd(rest, &["limit", "tag"], &[], "clips list")?;
            let mut map = json!({});
            if let Some(limit) = args.get("limit") { map["limit"] = json!(parse_limit(limit)?); }
            if let Some(tag) = args.get("tag") { map["tag"] = json!(tag); }
            ("clipf.list", map)
        }
        "search" => {
            let args = parse_args(rest, &["limit"], &[])?;
            if args.positional.is_empty() { return Err(CliError::usage("clips search 缺少查询词")); }
            let mut map = json!({ "query": args.positional.join(" ") });
            if let Some(limit) = args.get("limit") { map["limit"] = json!(parse_limit(limit)?); }
            ("clipf.search", map)
        }
        "capture" => {
            let args = parse_args(rest, &["content", "tags"], &["stdin"])?;
            args.ensure_no_positional("clips capture")?;
            let content = read_content(&args, true)?.unwrap_or_default();
            let mut map = json!({ "content": content });
            if let Some(tags) = args.get("tags") { map["tags"] = json!(split_tags(tags)); }
            ("clipf.capture", map)
        }
        other => return Err(CliError::usage(format!("未知 clips 子命令: {other}（list/search/capture）"))),
    };
    apply_db_env(globals);
    let out = dispatch_tool(&globals.config_path(), tool_name, &tool_args).map_err(CliError::fail)?;
    print_with(globals, &out, format_clips);
    Ok(())
}

fn cmd_plugins(globals: &Globals, tail: &[String]) -> Result<(), CliError> {
    let sub = tail.first().map(String::as_str).ok_or_else(|| CliError::usage("plugins 缺少子命令：doctor"))?;
    if sub != "doctor" { return Err(CliError::usage(format!("未知 plugins 子命令: {sub}（仅支持 doctor）"))); }
    parse_cmd(&tail[1..], &[], &[], "plugins doctor")?;
    let out = dispatch_tool(&globals.config_path(), "clipforge.plugins.doctor", &json!({})).map_err(CliError::fail)?;
    print_pretty(globals, &out);
    Ok(())
}

fn cmd_config(globals: &Globals, tail: &[String]) -> Result<(), CliError> {
    let sub = tail.first().map(String::as_str).ok_or_else(|| CliError::usage("config 缺少子命令：get|patch"))?;
    let rest = &tail[1..];
    let out = match sub {
        "get" => {
            parse_cmd(rest, &[], &[], "config get")?;
            dispatch_tool(&globals.config_path(), "clipforge.config.get", &json!({})).map_err(CliError::fail)?
        }
        "patch" => {
            let args = parse_cmd(rest, &["data"], &[], "config patch")?;
            let raw = args.get("data").ok_or_else(|| CliError::usage("config patch 需要 --data '<json>'"))?;
            let patch: Value = serde_json::from_str(raw).map_err(|e| CliError::usage(format!("--data JSON 解析失败: {e}")))?;
            if !patch.is_object() { return Err(CliError::usage("--data 必须是 JSON 对象")); }
            dispatch_tool(&globals.config_path(), "clipforge.config.patch", &json!({ "patch": patch })).map_err(CliError::fail)?
        }
        other => return Err(CliError::usage(format!("未知 config 子命令: {other}（get/patch）"))),
    };
    print_with(globals, &out, |v| {
        format!(
            "配置: channel={} revision={} presets={} gateways={} plugins={}",
            v["config"]["defaultChannel"].as_str().unwrap_or("-"), v["config"]["revision"],
            v["presets"].as_array().map(|items| items.len()).unwrap_or(0),
            v["config"]["gateways"].as_array().map(|items| items.len()).unwrap_or(0),
            v["config"]["plugins"].as_array().map(|items| items.len()).unwrap_or(0)
        )
    });
    Ok(())
}

fn append_warnings(value: &Value, lines: &mut Vec<String>) {
    if let Some(items) = value["warnings"].as_array() {
        for warning in items.iter().filter_map(Value::as_str) { lines.push(format!("警告: {warning}")); }
    }
}

fn append_apply_lines(value: &Value, lines: &mut Vec<String>) {
    if value["applied"].as_bool() == Some(true) {
        let backup = value["backupId"].as_str().map(|id| format!("，备份 {id}")).unwrap_or_default();
        lines.push(format!("已热应用（新增 {} 行，删除 {} 行{backup}）", value["addedLines"], value["removedLines"]));
    }
}

fn format_hosts_status(v: &Value) -> String {
    let writable = if v["writable"].as_bool() == Some(true) { "是" } else { "否" };
    let managed = if v["managedBlockPresent"].as_bool() == Some(true) { "存在" } else { "不存在" };
    let mut lines = vec![
        format!("目标文件: {}", v["targetPath"].as_str().unwrap_or("-")),
        format!("可写: {writable}  属主: {}", v["owner"].as_str().unwrap_or("-")),
        format!("方案数: {}  已启用: {}  活跃条目: {}", v["profileCount"], v["enabledCount"], v["activeEntriesCount"]),
        format!("托管区块: {managed}  备份数: {}", v["backupCount"]),
    ];
    if let Some(last) = v["lastAppliedAt"].as_str() { lines.push(format!("最近应用: {last}")); }
    lines.join("\n")
}

fn format_hosts_list(v: &Value) -> String {
    let groups: Vec<String> = v["groups"].as_array().map(|items| {
        items.iter().map(|g| format!("{}（{}/{} 启用）", g["name"].as_str().unwrap_or("-"), g["enabledCount"], g["profileCount"])).collect()
    }).unwrap_or_default();
    let mut lines = vec![format!("分组: {}", if groups.is_empty() { "（无）".to_string() } else { groups.join(" | ") })];
    let profiles = v["profiles"].as_array().map(|items| items.as_slice()).unwrap_or(&[]);
    lines.push(format!("方案（{} 条）:", profiles.len()));
    for profile in profiles {
        let mark = if profile["enabled"].as_bool() == Some(true) { "[x]" } else { "[ ]" };
        let group = profile["group"].as_str().filter(|g| !g.is_empty()).unwrap_or(DEFAULT_GROUP_NAME);
        let remote = profile["remoteUrl"].as_str().map(|url| format!("  ← {url}")).unwrap_or_default();
        lines.push(format!("  {mark} {}  {}  ({group}){remote}", profile["id"].as_str().unwrap_or(""), profile["title"].as_str().unwrap_or("")));
    }
    append_warnings(v, &mut lines);
    lines.join("\n")
}

fn format_profile_change(v: &Value, verb: &str) -> String {
    let profile = &v["profile"];
    let state = if profile["enabled"].as_bool() == Some(true) { "启用" } else { "停用" };
    let mut lines = vec![format!("{verb}: {}  {}（{state}）", profile["id"].as_str().unwrap_or(""), profile["title"].as_str().unwrap_or(""))];
    append_apply_lines(v, &mut lines);
    append_warnings(v, &mut lines);
    lines.join("\n")
}

fn format_hosts_upsert(v: &Value) -> String { format_profile_change(v, "已保存方案") }

fn format_hosts_toggle(v: &Value) -> String {
    if v["profile"].is_object() { return format_profile_change(v, "已切换方案"); }
    let state = if v["enabled"].as_bool() == Some(true) { "启用" } else { "停用" };
    let count = v["affectedIds"].as_array().map(|items| items.len()).unwrap_or(0);
    let mut lines = vec![format!("已切换分组 {} → {state}（{count} 个方案）", v["group"].as_str().unwrap_or(""))];
    append_apply_lines(v, &mut lines);
    append_warnings(v, &mut lines);
    lines.join("\n")
}

fn format_hosts_delete(v: &Value) -> String {
    let remaining = v["profiles"].as_array().map(|items| items.len()).unwrap_or(0);
    let mut lines = vec![format!("已删除方案（剩余 {remaining} 条）")];
    append_apply_lines(v, &mut lines);
    append_warnings(v, &mut lines);
    lines.join("\n")
}

fn format_hosts_preview(v: &Value) -> String {
    let mut lines = vec![format!("预览：+{} 行 / -{} 行", v["addedLines"], v["removedLines"])];
    lines.push(v["composed"].as_str().unwrap_or("").trim_end().to_string());
    append_warnings(v, &mut lines);
    lines.join("\n")
}

fn format_hosts_apply(v: &Value) -> String {
    let mut lines = Vec::new();
    if v["previewOnly"].as_bool() == Some(true) {
        lines.push(format!("应用预览（未写入）：+{} 行 / -{} 行", v["addedLines"], v["removedLines"]));
        lines.push(v["composed"].as_str().unwrap_or("").trim_end().to_string());
    } else {
        append_apply_lines(v, &mut lines);
    }
    append_warnings(v, &mut lines);
    lines.join("\n")
}

fn format_hosts_validate(v: &Value) -> String {
    let warnings = v["warnings"].as_array().map(|items| items.len()).unwrap_or(0);
    let mut lines = vec![format!("校验通过：有效条目 {}（{warnings} 条告警）", v["entryCount"])];
    append_warnings(v, &mut lines);
    lines.join("\n")
}

fn format_hosts_backups(v: &Value) -> String {
    let backups = v["backups"].as_array().map(|items| items.as_slice()).unwrap_or(&[]);
    if backups.is_empty() { return "暂无备份".to_string(); }
    let mut lines = vec![format!("备份（{} 份，新→旧）:", backups.len())];
    for backup in backups {
        lines.push(format!("  {}  {}  {} 行", backup["id"].as_str().unwrap_or(""), backup["createdAt"].as_str().unwrap_or(""), backup["lines"]));
    }
    lines.join("\n")
}

fn format_hosts_rollback(v: &Value) -> String {
    let safety = v["safetyBackupId"].as_str().map(|id| format!("，回滚前安全备份 {id}")).unwrap_or_default();
    format!("已回滚到备份 {}{safety}", v["restoredBackupId"].as_str().unwrap_or(""))
}

fn format_hosts_sync(v: &Value) -> String {
    let mut lines = vec![format!("已同步 {} 条方案（分组: {}）", v["syncedCount"], v["group"].as_str().unwrap_or("-"))];
    if v["applied"].as_bool() == Some(true) { lines.push("已合并应用".to_string()); }
    else if v["previewOnly"].as_bool() == Some(true) { lines.push("预览模式：未写入目标 hosts".to_string()); }
    else { lines.push("未执行 --apply，仅更新方案库".to_string()); }
    append_warnings(v, &mut lines);
    lines.join("\n")
}

fn format_hosts_init(v: &Value) -> String {
    let path = v["path"].as_str().unwrap_or("");
    format!("已生成项目声明: {path}（分组: {}）\n下一步: clipforge hosts sync --file {path} --apply", v["group"].as_str().unwrap_or(""))
}

fn format_clips(v: &Value) -> String {
    if let Some(clip) = v.get("clip") {
        let inserted = if v["inserted"].as_bool() == Some(true) { "新增" } else { "已存在" };
        let content: String = clip["content"].as_str().unwrap_or("").trim().chars().take(60).collect::<String>().replace('\n', " ");
        return format!("{inserted}: {}  {content}", clip["id"].as_str().unwrap_or(""));
    }
    let clips = v["clips"].as_array().map(|items| items.as_slice()).unwrap_or(&[]);
    if clips.is_empty() { return "（无剪贴板条目）".to_string(); }
    let mut lines = vec![format!("共 {} 条（显示 {} 条）:", v["total"], clips.len())];
    for clip in clips {
        let favorite = if clip["favorite"].as_bool() == Some(true) { "★" } else { " " };
        let content: String = clip["content"].as_str().unwrap_or("").trim().chars().take(60).collect::<String>().replace('\n', " ");
        let tags: Vec<&str> = clip["tags"].as_array().map(|items| items.iter().filter_map(Value::as_str).collect()).unwrap_or_default();
        let tags = if tags.is_empty() { String::new() } else { format!("  #{}", tags.join(" #")) };
        lines.push(format!("{favorite} {}  {content}{tags}", clip["id"].as_str().unwrap_or("")));
    }
    lines.join("\n")
}

fn print_help() {
    write_stdout(
        "ClipForge 标准轻量 CLI（单源复用 clipforge-core，零运行时依赖）

用法: clipforge <子命令> [选项] [--json]

全局选项（任意位置）:
  --json                输出干净 JSON 到 stdout（错误为 {\"ok\":false,\"error\":\"...\"}）
  --store <path>        hosts.json 方案库路径
  --target <path>       目标 hosts 文件（默认 /etc/hosts）
  --backup-dir <path>   Hosts 备份目录
  --log-dir <path>      审计日志目录
  --config <path>       app-config.json 配置路径
  --db <path>           clips.db 原生剪贴板库路径
  --actor <name>        修改来源标记（默认 cli）
  -h, --help            显示本帮助

子命令:
  version
  hosts status | preview | apply [--dry-run] | backups | validate [--content <c>|--file <p>|--stdin]
  hosts list [--group <g>]
  hosts upsert --id <id> --title <t> [--group <g>] [--content <c>|--file <p>|--stdin] [--enabled true|false] [--remote-url <u>] [--apply]
  hosts toggle (--id <id> | --group <g>) [--enabled true|false] [--apply]
  hosts delete --id <id> [--apply]
  hosts rollback --id <backupId>
  hosts sync --file <path> [--group <g>] [--apply] [--dry-run]
  hosts init-project [--dir .clipforge] [--group <g>] [--force]
  tool <mcpToolName> [--args '<json>']
  clips list [--limit N] [--tag T] | clips search <query> [--limit N] | clips capture (--content <c>|--stdin) [--tags a,b]
  plugins doctor
  config get | config patch --data '<json>'

退出码: 0 成功；1 业务/校验失败；2 参数错误/未知子命令",
    );
}
