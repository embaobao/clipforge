//! 独立详情宽窗（S4）：按需创建 / 复用聚焦 / 销毁 `detail` 窗口，并维护打开载荷与上下文同步。
//! 边界：窗口关闭即销毁、不隐藏常驻；打开载荷先落内存再建窗，新窗口挂载后经
//! `get_detail_window_payload` 拉取，避免「事件早于监听注册」丢参数。

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard};

use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Emitter, LogicalSize, Manager, WebviewUrl, WebviewWindowBuilder};
use crate::log_to_file;

/// 详情窗口标签：前端 detail.html 所在 webview 的唯一标识。
pub(crate) const DETAIL_WINDOW_LABEL: &str = "detail";
/// 详情窗口默认宽度（逻辑像素）。
pub(crate) const DETAIL_DEFAULT_WIDTH: f64 = 820.0;
/// 详情窗口默认高度（逻辑像素）。
pub(crate) const DETAIL_DEFAULT_HEIGHT: f64 = 620.0;
/// 详情窗口最小宽度（逻辑像素）。
pub(crate) const DETAIL_MIN_WIDTH: f64 = 680.0;
/// 详情窗口最小高度（逻辑像素）。
pub(crate) const DETAIL_MIN_HEIGHT: f64 = 520.0;
/// 左侧上下文列表上限：超出部分截断，避免把主面板整份列表塞进宽窗。
pub(crate) const DETAIL_CONTEXT_MAX_ITEMS: usize = 20;
/// 窗口标题：lib.rs `native_tr` 暂无详情窗键，先固定英文（补键后可换 native_tr）。
const DETAIL_WINDOW_TITLE: &str = "ClipForge Detail";
/// 窗口已存在时推送新打开载荷的事件名。
const DETAIL_OPEN_CLIP_EVENT: &str = "detail:open-clip";
/// 上下文列表变更事件名。
const DETAIL_CONTEXT_UPDATED_EVENT: &str = "detail:context-updated";

/// 最近一次打开载荷：新窗口挂载时读取，兜住事件竞态。
static DETAIL_PAYLOAD: Mutex<Option<DetailWindowPayload>> = Mutex::new(None);
/// 载荷代际号：每写入一次递增，供日志对账与单测断言先后。
static DETAIL_GENERATION: AtomicU64 = AtomicU64::new(0);

/// 上下文列表条目：主面板传入的轻量摘要（不含正文）。
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct DetailWindowContextItem {
    pub(crate) id: String,
    pub(crate) title: String,
    pub(crate) payload_kind: String,
}

/// 打开载荷：宽窗要展示的条目、上下文列表与是否展开提示词优化器。
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct DetailWindowPayload {
    pub(crate) clip_id: String,
    pub(crate) context_items: Vec<DetailWindowContextItem>,
    pub(crate) open_optimizer: Option<bool>,
}

/// 取载荷锁：临界区只有一次赋值 / clone，不会 panic；万一中毒也直接复用内部值。
fn lock_payload() -> MutexGuard<'static, Option<DetailWindowPayload>> {
    DETAIL_PAYLOAD.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// 读取最近一次打开载荷的快照。
fn stored_payload() -> Option<DetailWindowPayload> {
    lock_payload().clone()
}

/// 就地截断上下文列表到上限：open / update 两条写入路径共用，落内存与广播的列表都不超限。
fn clamp_context_items(items: &mut Vec<DetailWindowContextItem>) {
    items.truncate(DETAIL_CONTEXT_MAX_ITEMS);
}

/// 写入最近一次打开载荷并递增代际号，返回新代际号（先落载荷再递增，读方见到新代际号时载荷必已就绪）。
fn store_payload(mut payload: DetailWindowPayload) -> u64 {
    clamp_context_items(&mut payload.context_items);
    *lock_payload() = Some(payload);
    DETAIL_GENERATION.fetch_add(1, Ordering::Relaxed) + 1
}

/// 置前详情窗口：show → 激活 App（macOS Accessory 策略下窗口不会自动拿到 key）→ 原生聚焦 → set_focus。
fn present_detail_window<R: tauri::Runtime>(window: &tauri::WebviewWindow<R>) -> Result<(), String> {
    window
        .show()
        .map_err(|error| crate::command_error("DETAIL_WINDOW_SHOW_FAILED", error.to_string()))?;
    crate::activate_settings_app();
    crate::focus_settings_window_native(window);
    window
        .set_focus()
        .map_err(|error| crate::command_error("DETAIL_WINDOW_FOCUS_FAILED", error.to_string()))
}

/// 打开（或聚焦）详情宽窗：已存在则推送载荷并置前；否则按需创建 820×620 可缩放窗口，关闭即销毁。
/// `context_items` 为 None 时沿用最近一次同步的列表（主面板可先 update_detail_context 再开窗）。
#[tauri::command]
pub(crate) fn open_detail_window<R: tauri::Runtime>(
    app: AppHandle<R>,
    clip_id: String,
    context_items: Option<Vec<DetailWindowContextItem>>,
    open_optimizer: Option<bool>,
) -> Result<(), String> {
    crate::set_regular_activation_policy(&app)?;
    let context_items = context_items
        .unwrap_or_else(|| stored_payload().map(|payload| payload.context_items).unwrap_or_default());
    let payload = DetailWindowPayload {
        clip_id: clip_id.clone(),
        context_items,
        open_optimizer,
    };
    // 先落载荷再建窗 / 发事件：新窗口挂载后读到的必是本次打开的参数。
    let generation = store_payload(payload.clone());

    if let Some(window) = app.get_webview_window(DETAIL_WINDOW_LABEL) {
        app.emit(DETAIL_OPEN_CLIP_EVENT, payload)
            .map_err(|error| crate::command_error("DETAIL_WINDOW_EMIT_FAILED", error.to_string()))?;
        present_detail_window(&window)?;
        log_to_file(
            "info",
            "detail-window",
            &format!("reused detail window clipId={clip_id} generation={generation}"),
        );
        return Ok(());
    }

    let window = WebviewWindowBuilder::new(&app, DETAIL_WINDOW_LABEL, WebviewUrl::App("detail.html".into()))
        .title(DETAIL_WINDOW_TITLE)
        .inner_size(DETAIL_DEFAULT_WIDTH, DETAIL_DEFAULT_HEIGHT)
        .min_inner_size(DETAIL_MIN_WIDTH, DETAIL_MIN_HEIGHT)
        .resizable(true)
        .decorations(true)
        .transparent(false)
        .always_on_top(false)
        .visible_on_all_workspaces(false)
        .build()
        .map_err(|error| crate::command_error("DETAIL_WINDOW_BUILD_FAILED", error.to_string()))?;
    if let Err(error) = window.set_size(LogicalSize::new(DETAIL_DEFAULT_WIDTH, DETAIL_DEFAULT_HEIGHT)) {
        log_to_file("warn", "detail-window", &format!("set size failed: {error}"));
    }
    if let Err(error) = window.center() {
        log_to_file("warn", "detail-window", &format!("center failed: {error}"));
    }
    present_detail_window(&window)?;
    log_to_file(
        "info",
        "detail-window",
        &format!("created detail window clipId={clip_id} generation={generation}"),
    );
    Ok(())
}

/// 读取初始打开载荷：detail 窗口挂载时调用（应在注册 detail:open-clip 监听之后）。
#[tauri::command]
pub(crate) fn get_detail_window_payload() -> Result<Option<DetailWindowPayload>, String> {
    Ok(stored_payload())
}

/// 关闭并销毁详情窗口（窗口不存在时静默成功）。
#[tauri::command]
pub(crate) fn close_detail_window<R: tauri::Runtime>(app: AppHandle<R>) -> Result<(), String> {
    let Some(window) = app.get_webview_window(DETAIL_WINDOW_LABEL) else {
        return Ok(());
    };
    window
        .close()
        .map_err(|error| crate::command_error("DETAIL_WINDOW_CLOSE_FAILED", error.to_string()))
}

/// 同步上下文列表：更新内存载荷（已存在时），窗口存在则广播 detail:context-updated。
#[tauri::command]
pub(crate) fn update_detail_context<R: tauri::Runtime>(
    app: AppHandle<R>,
    mut context_items: Vec<DetailWindowContextItem>,
) -> Result<(), String> {
    clamp_context_items(&mut context_items);
    if let Some(payload) = lock_payload().as_mut() {
        payload.context_items = context_items.clone();
    }
    if app.get_webview_window(DETAIL_WINDOW_LABEL).is_some() {
        app.emit(DETAIL_CONTEXT_UPDATED_EVENT, context_items)
            .map_err(|error| crate::command_error("DETAIL_CONTEXT_EMIT_FAILED", error.to_string()))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn item(n: usize) -> DetailWindowContextItem {
        DetailWindowContextItem {
            id: format!("clip-{n}"),
            title: format!("标题 {n}"),
            payload_kind: "text".to_string(),
        }
    }

    /// 纯函数：上下文列表就地截断到上限，保留最前面的条目；未超限原样保留。
    #[test]
    fn context_items_truncate_to_limit() {
        let mut items: Vec<DetailWindowContextItem> = (0..DETAIL_CONTEXT_MAX_ITEMS + 5).map(item).collect();
        clamp_context_items(&mut items);
        assert_eq!(items.len(), DETAIL_CONTEXT_MAX_ITEMS);
        assert_eq!(items.first().map(|entry| entry.id.as_str()), Some("clip-0"));
        assert_eq!(items.last().map(|entry| entry.id.as_str()), Some("clip-19"));
        let mut short = vec![item(1), item(2)];
        clamp_context_items(&mut short);
        assert_eq!(short.len(), 2);
    }

    /// 存储 / 覆盖 / 代际号 / 写入截断共用模块级静态状态，合并在单个测试内串行断言，避免并行测试互相污染。
    #[test]
    fn payload_store_overwrite_generation_and_clamp() {
        let before = DETAIL_GENERATION.load(Ordering::Relaxed);
        let first = DetailWindowPayload {
            clip_id: "clip-a".to_string(),
            context_items: (0..3).map(item).collect(),
            open_optimizer: None,
        };
        assert_eq!(store_payload(first), before + 1);
        let stored = stored_payload().expect("payload stored");
        assert_eq!(stored.clip_id, "clip-a");
        assert_eq!(stored.context_items.len(), 3);
        assert_eq!(stored.open_optimizer, None);

        // 覆盖：后一次打开整体替换前一次（上下文与 open_optimizer 一并替换），
        // 超限上下文在写入时截断，代际号再 +1。
        let second = DetailWindowPayload {
            clip_id: "clip-b".to_string(),
            context_items: (0..DETAIL_CONTEXT_MAX_ITEMS + 8).map(item).collect(),
            open_optimizer: Some(true),
        };
        assert_eq!(store_payload(second), before + 2);
        let stored = stored_payload().expect("payload overwritten");
        assert_eq!(stored.clip_id, "clip-b");
        assert_eq!(stored.open_optimizer, Some(true));
        assert_eq!(stored.context_items.len(), DETAIL_CONTEXT_MAX_ITEMS);
        assert_eq!(DETAIL_GENERATION.load(Ordering::Relaxed), before + 2);
    }
}
