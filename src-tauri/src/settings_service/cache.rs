//! settings 进程内配置缓存（system-performance-and-architecture-overhaul B2.2）。
//!
//! 做什么：缓存已解析的 `settings.json5` 对象，并在原子写盘后同步刷新，避免采集热路径
//!   每次复制都重读磁盘文件与重新解析 JSON5。
//! 边界：同时校验文件 `modified` 与 `len`，兼容测试或外部工具直接写盘修改文件。

use serde_json::Value;
use std::path::{Path, PathBuf};
use std::sync::{OnceLock, RwLock};
use std::time::SystemTime;

#[derive(Clone)]
struct CachedSettingsEntry {
    path: PathBuf,
    modified: Option<SystemTime>,
    len: u64,
    settings: Value,
}

static SETTINGS_CACHE: OnceLock<RwLock<Option<CachedSettingsEntry>>> = OnceLock::new();

fn settings_cache() -> &'static RwLock<Option<CachedSettingsEntry>> {
    SETTINGS_CACHE.get_or_init(|| RwLock::new(None))
}

fn file_stamp(path: &Path) -> Option<(Option<SystemTime>, u64)> {
    let meta = std::fs::metadata(path).ok()?;
    Some((meta.modified().ok(), meta.len()))
}

/// 命中当前路径且文件元数据未变时返回缓存配置。
pub(super) fn get_cached_settings(path: &Path) -> Option<Value> {
    let stamp = file_stamp(path)?;
    let guard = settings_cache().read().ok()?;
    let entry = guard.as_ref()?;
    if entry.path == path && entry.len == stamp.1 && entry.modified == stamp.0 {
        Some(entry.settings.clone())
    } else {
        None
    }
}

/// 在首次读取或原子写盘后刷新进程内配置缓存。
pub(super) fn update_settings_cache(path: PathBuf, settings: Value) {
    let (modified, len) = file_stamp(&path).unwrap_or((None, 0));
    if let Ok(mut guard) = settings_cache().write() {
        *guard = Some(CachedSettingsEntry {
            path,
            modified,
            len,
            settings,
        });
    }
}
