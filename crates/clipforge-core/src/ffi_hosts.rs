//! Hosts 管理 `extern "C"` JSON ABI：单一入口复用 `hosts::dispatch`，
//! 覆盖 status/list/upsert/toggle/delete/preview/apply/backups/rollback/validate。

use std::ffi::c_char;

use crate::ffi::{guard, read_json_input};
use crate::hosts::dispatch;

/// Hosts 管理单入口（仅新增此 1 个 C 符号）。
/// 输入：`{action, storePath?, targetPath?, backupDir?, logDir?, actor?, ...}`；输出：`{ok, ...}`。
#[no_mangle]
pub extern "C" fn clipforge_core_hosts_dispatch(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        dispatch(&value, "human")
    })
}
