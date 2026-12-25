//! 统一 JSONL 元数据审计日志：默认 `~/Library/Application Support/ClipForgeNative/logs/events.jsonl`，
//! 尊重 `CLIPFORGE_NATIVE_LOG_DIR`；只存元数据，`detail` 自动调用 `guard::redact_secrets` 并截断 ≤120 字符。
//! 进程内 `Mutex` 串行追加，超过 10MB 自动轮转到 `.1`..`.3`。

use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

use crate::guard::redact_secrets;

/// 当前日志文件轮转阈值（10MB）。
pub const MAX_LOG_BYTES: u64 = 10 * 1024 * 1024;
/// 保留的历史轮转文件数量（`.1`..`.3`）。
pub const MAX_BACKUPS: u32 = 3;
/// `detail` 元数据最大字符数。
pub const MAX_DETAIL_CHARS: usize = 120;
const LOG_FILE: &str = "events.jsonl";
// ponytail: 单进程互斥锁足够；若将来多进程写同一目录需换文件锁
static WRITE_LOCK: Mutex<()> = Mutex::new(());

/// 一条审计元数据；camelCase 序列化，绝不包含完整正文或明文密钥。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct AuditEntry {
    pub ts_ms: i64,
    pub plugin: String,
    pub action: String,
    pub engine: String,
    pub status: String,
    pub duration_ms: u64,
    pub cache_hit: bool,
    pub error_code: Option<String>,
    pub detail: Option<String>,
}

/// 审计统计：错误数、缓存命中数、p50/p95 耗时与按插件/引擎计数。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AuditStats {
    pub total: usize,
    pub errors: usize,
    pub cache_hits: usize,
    pub p50_ms: u64,
    pub p95_ms: u64,
    pub by_plugin: BTreeMap<String, usize>,
    pub by_engine: BTreeMap<String, usize>,
}

fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

/// 默认审计日志目录：尊重 `CLIPFORGE_NATIVE_LOG_DIR`，否则 `~/Library/Application Support/ClipForgeNative/logs`。
pub fn default_log_dir() -> PathBuf {
    if let Some(path) = std::env::var_os("CLIPFORGE_NATIVE_LOG_DIR").filter(|value| !value.is_empty()) {
        return PathBuf::from(path);
    }
    let home = std::env::var_os("HOME").filter(|value| !value.is_empty()).map(PathBuf::from).unwrap_or_else(|| PathBuf::from("."));
    home.join("Library/Application Support/ClipForgeNative/logs")
}

fn sanitize(text: &str, max_chars: usize) -> String {
    redact_secrets(text).chars().take(max_chars).collect()
}

/// 追加一条审计事件（默认 10MB 轮转阈值）。
pub fn append_event(log_dir: &Path, entry: AuditEntry) -> Result<PathBuf, String> {
    append_event_with_limit(log_dir, entry, MAX_LOG_BYTES)
}

/// 追加一条审计事件并允许指定轮转阈值（测试用小阈值验证 `.1`..`.3` 轮转）。
/// `ts_ms<=0` 自动填当前毫秒；`detail` 脱敏并截断到 120 字符。
pub fn append_event_with_limit(log_dir: &Path, mut entry: AuditEntry, max_bytes: u64) -> Result<PathBuf, String> {
    if entry.ts_ms <= 0 {
        entry.ts_ms = now_ms();
    }
    if let Some(detail) = entry.detail.as_deref() {
        entry.detail = Some(sanitize(detail, MAX_DETAIL_CHARS));
    }
    if let Some(code) = entry.error_code.as_deref() {
        entry.error_code = Some(sanitize(code, 64));
    }
    let mut line = serde_json::to_string(&entry).map_err(|e| format!("serialize audit entry: {e}"))?;
    line.push('\n');
    let _guard = WRITE_LOCK.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    fs::create_dir_all(log_dir).map_err(|e| format!("failed to create log dir: {e}"))?;
    let path = log_dir.join(LOG_FILE);
    rotate_if_needed(log_dir, &path, line.len() as u64, max_bytes)?;
    let mut file = OpenOptions::new().create(true).append(true).open(&path).map_err(|e| format!("open audit log: {e}"))?;
    file.write_all(line.as_bytes()).map_err(|e| format!("write audit log: {e}"))?;
    Ok(path)
}

fn backup_path(log_dir: &Path, n: u32) -> PathBuf {
    log_dir.join(format!("{LOG_FILE}.{n}"))
}

fn rotate_if_needed(log_dir: &Path, path: &Path, incoming: u64, max_bytes: u64) -> Result<(), String> {
    if max_bytes == 0 {
        return Ok(());
    }
    let size = match fs::metadata(path) {
        Ok(meta) => meta.len(),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(format!("stat audit log: {e}")),
    };
    // 空文件不轮转：单条记录本身超过阈值时也要能落盘
    if size == 0 || size.saturating_add(incoming) <= max_bytes {
        return Ok(());
    }
    let oldest = backup_path(log_dir, MAX_BACKUPS);
    match fs::remove_file(&oldest) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(format!("remove old audit log: {e}")),
    }
    for i in (1..MAX_BACKUPS).rev() {
        let from = backup_path(log_dir, i);
        let to = backup_path(log_dir, i + 1);
        match fs::rename(&from, &to) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(format!("rotate audit log: {e}")),
        }
    }
    fs::rename(path, backup_path(log_dir, 1)).map_err(|e| format!("rotate audit log: {e}"))
}

/// 倒序读取最近审计记录（当前文件最新，备份依次更旧）；`plugin_filter` 非空时只保留该插件。
pub fn recent_events(log_dir: &Path, limit: usize, plugin_filter: Option<&str>) -> Result<Vec<AuditEntry>, String> {
    if limit == 0 {
        return Ok(Vec::new());
    }
    let filter = plugin_filter.map(str::trim).filter(|value| !value.is_empty());
    let mut files = Vec::with_capacity(MAX_BACKUPS as usize + 1);
    files.push(log_dir.join(LOG_FILE));
    for i in 1..=MAX_BACKUPS {
        files.push(backup_path(log_dir, i));
    }
    let mut out = Vec::new();
    for file in files {
        let text = match fs::read_to_string(&file) {
            Ok(text) => text,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            Err(e) => return Err(format!("read audit log: {e}")),
        };
        for line in text.lines().rev() {
            let line = line.trim();
            if line.is_empty() {
                continue;
            }
            let Ok(entry) = serde_json::from_str::<AuditEntry>(line) else { continue };
            if filter.is_some_and(|want| entry.plugin != want) {
                continue;
            }
            out.push(entry);
            if out.len() >= limit {
                return Ok(out);
            }
        }
    }
    Ok(out)
}

/// 汇总审计统计：错误数、缓存命中数、非缓存命中耗时的 p50/p95、按插件/引擎计数。
pub fn summarize_stats(entries: &[AuditEntry]) -> AuditStats {
    let mut stats = AuditStats { total: entries.len(), ..AuditStats::default() };
    let mut durations: Vec<u64> = Vec::new();
    for entry in entries {
        let failed = entry.status.eq_ignore_ascii_case("error")
            || entry.status.eq_ignore_ascii_case("failed")
            || entry.error_code.as_deref().is_some_and(|code| !code.trim().is_empty());
        if failed {
            stats.errors += 1;
        }
        if entry.cache_hit {
            stats.cache_hits += 1;
        } else if entry.duration_ms > 0 {
            durations.push(entry.duration_ms);
        }
        if !entry.plugin.trim().is_empty() {
            *stats.by_plugin.entry(entry.plugin.clone()).or_insert(0) += 1;
        }
        if !entry.engine.trim().is_empty() {
            *stats.by_engine.entry(entry.engine.clone()).or_insert(0) += 1;
        }
    }
    durations.sort_unstable();
    stats.p50_ms = match durations.len() {
        0 => 0,
        n if n % 2 == 0 => (durations[n / 2 - 1] + durations[n / 2]) / 2,
        n => durations[n / 2],
    };
    stats.p95_ms = if durations.is_empty() {
        0
    } else {
        let idx = ((durations.len() as f64 * 0.95).ceil() as usize).saturating_sub(1).min(durations.len() - 1);
        durations[idx]
    };
    stats
}
