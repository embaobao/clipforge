//! 流式运行共享设施：全局取消注册表、C 回调安全包装与统一事件 JSON 构造。
//! 所有回调只允许在工作线程内顺序触发；秘钥与原文不会进入错误信息。

use std::collections::HashMap;
use std::ffi::{c_void, CString};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

use crate::acp_client::AgentRunResult;

/// 取消时统一写入 `AgentRunResult.error` 的固定文本。
pub(crate) const CANCELLED_ERROR: &str = "cancelled";

/// C 侧流式事件回调：第二参数为 UTF-8 JSON C 字符串，由核心库负责生命周期。
pub type StreamCallback =
    Option<unsafe extern "C" fn(*mut std::ffi::c_void, *const std::os::raw::c_char)>;

/// 全局取消表：runId → 取消标志；由 `register_run` / `cancel_run` 维护。
static REGISTRY: OnceLock<Mutex<HashMap<String, Arc<AtomicBool>>>> = OnceLock::new();
static NEXT_RUN: AtomicU64 = AtomicU64::new(1);

fn registry() -> &'static Mutex<HashMap<String, Arc<AtomicBool>>> {
    REGISTRY.get_or_init(|| Mutex::new(HashMap::new()))
}

/// 运行结束守卫：Drop 时仅移除自己注册的标志，避免误删同 runId 的新运行。
pub struct RunGuard {
    run_id: String,
    flag: Arc<AtomicBool>,
}

impl Drop for RunGuard {
    fn drop(&mut self) {
        let mut map = registry().lock().unwrap_or_else(|e| e.into_inner());
        if map.get(&self.run_id).is_some_and(|flag| Arc::ptr_eq(flag, &self.flag)) {
            map.remove(&self.run_id);
        }
    }
}

/// 注册一次可取消运行，返回共享取消标志与自动注销守卫。
pub fn register_run(run_id: &str) -> (Arc<AtomicBool>, RunGuard) {
    let flag = Arc::new(AtomicBool::new(false));
    let mut map = registry().lock().unwrap_or_else(|e| e.into_inner());
    map.insert(run_id.to_string(), flag.clone());
    (flag.clone(), RunGuard { run_id: run_id.to_string(), flag })
}

/// 请求取消指定 runId：找到并置位返回 true，未找到返回 false。
pub fn cancel_run(run_id: &str) -> bool {
    let map = registry().lock().unwrap_or_else(|e| e.into_inner());
    match map.get(run_id) {
        Some(flag) => {
            flag.store(true, Ordering::SeqCst);
            true
        }
        None => false,
    }
}

/// 解析请求中的 runId；为空时生成进程内唯一标识，确保事件与取消可追踪。
pub fn resolve_run_id(requested: Option<&str>) -> String {
    if let Some(id) = requested.map(str::trim).filter(|s| !s.is_empty()) {
        return id.to_string();
    }
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let seq = NEXT_RUN.fetch_add(1, Ordering::Relaxed);
    format!("run-{}-{nanos}-{seq}", std::process::id())
}

/// 构造 `phase` 事件 JSON。
pub fn phase_event(run_id: &str, phase: &str, elapsed_ms: u64) -> Value {
    json!({ "event": "phase", "runId": run_id, "phase": phase, "elapsedMs": elapsed_ms })
}

/// 构造 `delta` 事件 JSON。
pub fn delta_event(run_id: &str, text: &str, elapsed_ms: u64, ttft_ms: u64) -> Value {
    json!({
        "event": "delta",
        "runId": run_id,
        "text": text,
        "elapsedMs": elapsed_ms,
        "ttftMs": ttft_ms,
    })
}

/// 构造 `done` 事件 JSON（携带完整 AgentRunResult）。
pub fn done_event(run_id: &str, result: &AgentRunResult) -> Value {
    let result = serde_json::to_value(result).unwrap_or(Value::Null);
    json!({ "event": "done", "runId": run_id, "result": result })
}

/// 通过 C 回调发送一条事件 JSON；回调为空或序列化失败时静默忽略。
pub fn emit_event(callback: StreamCallback, ctx: *mut c_void, value: &Value) {
    let Some(callback) = callback else { return };
    let Ok(text) = serde_json::to_string(value) else { return };
    // 剔除裸 NUL，避免 CString 构造失败；JSON 转义中的 \u0000 不受影响。
    let Ok(c_string) = CString::new(text.replace('\0', "")) else { return };
    // SAFETY: 调用方保证 callback/ctx 在本次运行期间有效，且仅在工作线程顺序调用。
    unsafe { callback(ctx, c_string.as_ptr()) };
}

/// 回调安全包装：持有回调与 ctx 原始指针，只允许同一工作线程顺序触发。
pub struct CallbackSink {
    callback: StreamCallback,
    ctx: *mut c_void,
}

impl CallbackSink {
    /// 创建包装；指针合法性由调用方保证，本类型不实现 Send/Sync。
    pub fn new(callback: StreamCallback, ctx: *mut c_void) -> Self {
        Self { callback, ctx }
    }

    /// 发送单条事件。
    pub fn emit(&self, value: &Value) {
        emit_event(self.callback, self.ctx, value);
    }
}
