//! 面板原生行为层（S2 债务切片）：NSPanel 淡出/浮窗显示、幻影 blur 自愈与粘贴前隐藏，
//! 自 lib.rs 平移。签名与日志逐字不变；lib.rs 只保留 quick_panel_level 等纯常量查询。

use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};
use tauri::{Emitter, Manager};
#[cfg(target_os = "macos")]
use tauri_nspanel::ManagerExt;
use super::is_panel_pinned;
use crate::{frontmost_app_identity_including_self, log_to_file, now_millis};

#[cfg(target_os = "macos")]
pub(crate) fn hide_panel_before_paste<R: tauri::Runtime>(app: &tauri::AppHandle<R>) {
    if is_panel_pinned() {
        log_to_file(
            "info",
            "paste",
            "hide before paste skipped because panel is pinned",
        );
        return;
    }
    if let Ok(panel) = app.get_webview_panel("main") {
        log_to_file(
            "debug",
            "paste",
            &format!(
                "hide panel before paste: visibleBefore={}",
                panel.is_visible()
            ),
        );
        // 先清 PANEL_LAST_SHOWN_MS，避免 resign_key 触发的 Focused(false) 被误判为幻影 blur 复活面板
        PANEL_LAST_SHOWN_MS.store(0, Ordering::SeqCst);
        panel.resign_key_window();
        panel.hide();
        log_to_file(
            "debug",
            "paste",
            &format!(
                "hide panel before paste: visibleAfter={}",
                panel.is_visible()
            ),
        );
        return;
    }
    if let Some(window) = app.get_webview_window("main") {
        log_to_file(
            "debug",
            "paste",
            &format!(
                "hide window before paste fallback: visibleBefore={} focusedBefore={}",
                window.is_visible().unwrap_or(false),
                window.is_focused().unwrap_or(false)
            ),
        );
        let _ = window.hide();
    }
}

#[cfg(not(target_os = "macos"))]
pub(crate) fn hide_panel_before_paste<R: tauri::Runtime>(app: &tauri::AppHandle<R>) {
    if is_panel_pinned() {
        log_to_file(
            "info",
            "paste",
            "hide before paste skipped because panel is pinned",
        );
        return;
    }
    if let Some(window) = app.get_webview_window("main") {
        log_to_file(
            "debug",
            "paste",
            &format!(
                "hide window before paste: visibleBefore={} focusedBefore={}",
                window.is_visible().unwrap_or(false),
                window.is_focused().unwrap_or(false)
            ),
        );
        let _ = window.hide();
    }
}

/// 最近一次面板 show 的毫秒时间戳（UNIX epoch）：幻影 blur 自愈的时间窗判定基准。
/// 只在 macOS show_floating_window_by_label 成功路径写入；0 表示从未 show 或已重置。
#[cfg(target_os = "macos")]
static PANEL_LAST_SHOWN_MS: AtomicI64 = AtomicI64::new(0);

/// 最近一次幻影 blur 自愈（夺回 key）的毫秒时间戳：同一轮自愈引发的连环 blur
/// （resign_key 波纹会触发多次 focusChanged）只自愈一次，避免与后台 app 反复争抢。
#[cfg(target_os = "macos")]
static PANEL_LAST_RECLAIM_MS: AtomicI64 = AtomicI64::new(0);

/// 最近一次外部鼠标按下时间戳：防止外部点击与 Focused(false) 竞态时被误判为幻影 blur。
#[cfg(target_os = "macos")]
static LAST_OUTSIDE_MOUSE_MS: AtomicI64 = AtomicI64::new(0);

/// 面板当前是否处于「活跃已显示」态（hide 前即刻清零，防止 resign_key 连环 blur 复活面板）。
#[cfg(target_os = "macos")]
pub(crate) fn is_panel_shown_active() -> bool {
    PANEL_LAST_SHOWN_MS.load(Ordering::SeqCst) > 0
}

#[cfg(all(test, target_os = "macos"))]
pub(super) fn test_set_panel_timers(shown_ms: i64, outside_mouse_ms: i64) {
    PANEL_LAST_SHOWN_MS.store(shown_ms, Ordering::SeqCst);
    LAST_OUTSIDE_MOUSE_MS.store(outside_mouse_ms, Ordering::SeqCst);
}

/// 距离最近一次面板主动 show 经过的毫秒数（无记录返回 i64::MAX）。
#[cfg(target_os = "macos")]
pub(crate) fn panel_shown_elapsed_ms(now_ms: i64) -> i64 {
    let shown = PANEL_LAST_SHOWN_MS.load(Ordering::SeqCst);
    if shown > 0 {
        now_ms.saturating_sub(shown)
    } else {
        i64::MAX
    }
}

/// 幻影 blur 判定：面板处于活跃显示且短时间内无任何用户输入时才视为后台 app 抢 key。
/// 已主动隐藏、正在按鼠标键或刚收到外部鼠标按下时一律返回 Some(false)，绝不复活面板。
#[cfg(target_os = "macos")]
pub(crate) fn is_phantom_blur(now_ms: i64) -> Option<bool> {
    #[link(name = "CoreGraphics", kind = "framework")]
    extern "C" {
        fn CGEventSourceSecondsSinceLastEventType(state_id: i32, event_type: i32) -> f64;
    }
    let shown = PANEL_LAST_SHOWN_MS.load(Ordering::SeqCst);
    if shown <= 0 {
        return Some(false);
    }
    let last_mouse = LAST_OUTSIDE_MOUSE_MS.load(Ordering::SeqCst);
    if last_mouse > 0 && now_ms.saturating_sub(last_mouse) < 500 {
        return Some(false);
    }
    if tauri_nspanel::objc2_app_kit::NSEvent::pressedMouseButtons() != 0 {
        return Some(false);
    }
    const USER_INPUT_WINDOW_S: f64 = 0.35;
    const PHANTOM_WINDOW_MS: i64 = 3000;
    let since_input = unsafe { CGEventSourceSecondsSinceLastEventType(0, -1) };
    if !since_input.is_finite() {
        return None;
    }
    let since_show_ms = now_ms - shown;
    Some(since_show_ms <= PHANTOM_WINDOW_MS && since_input >= USER_INPUT_WINDOW_S)
}

/// 幻影 blur 自愈:后台 app 无用户输入抢走 key 时,夺回 key 让面板继续可用。
/// 必须走完整 show 抢占(而非裸 make_key_window):递增代际号取消在途淡出、
/// 复位 alpha=1——否则面板夺回 key 后仍会继续淡没(用户看到「失焦后面板透明消失」)。
/// 去重:RECLAIM 后 800ms 内的连环 blur 直接忽略(resign 波纹会触发多次 focusChanged)。
#[cfg(target_os = "macos")]
pub(crate) fn reclaim_panel_key_after_phantom_blur<R: tauri::Runtime>(
    app: &tauri::AppHandle<R>,
    _window: &tauri::Window<R>,
    now_ms: i64,
) -> bool {
    let last_reclaim = PANEL_LAST_RECLAIM_MS.load(Ordering::Relaxed);
    if last_reclaim > 0 && now_ms - last_reclaim < 800 {
        return false;
    }
    let Some(webview) = app.get_webview_window("main") else {
        return false;
    };
    PANEL_LAST_RECLAIM_MS.store(now_ms, Ordering::Relaxed);
    // 完整抢占:代际号+1 使在途淡出的收尾弃权,alpha 复位 1,order_front + make_key。
    show_floating_window_by_label(app, "main", &webview, false);
    // 同步通知前端把本次 blur 当宽限事件忽略:前端 blur→60ms→hide 链路会在 60ms 后
    // 发起一次真淡出,把刚夺回的面板又藏掉(夺回先行到达,前端收到 focus-guard 后
    // 再收到 blur 时处于宽限窗内,直接 return)。
    let _ = app.emit("clipforge://panel-focus-guard", now_ms);
    log_to_file(
        "info",
        "panel-focus",
        "phantom blur reclaim: background app stole key without user input, re-keyed panel via show preemption",
    );
    true
}

/// 焦点诊断快照:失焦瞬间的 keyWindow 归属与前台 app 身份,一次性拼成短串。
/// 仅诊断路径调用,不参与业务逻辑;拿不到主线程/panel 时逐项降级为占位符。
#[cfg(target_os = "macos")]
pub(crate) fn focus_context_snapshot<R: tauri::Runtime>(window: &tauri::Window<R>) -> String {
    use tauri_nspanel::objc2::msg_send;
    use tauri_nspanel::objc2_app_kit::{NSApplication, NSWindow};
    use tauri_nspanel::objc2_foundation::MainThreadMarker;

    let key_desc = if MainThreadMarker::new().is_some() {
        let app = NSApplication::sharedApplication(MainThreadMarker::new().unwrap());
        let key: Option<tauri_nspanel::objc2::rc::Retained<NSWindow>> =
            unsafe { msg_send![&*app, keyWindow] };
        match key {
            Some(key_window) => format!("keyWindow=ptr:{:?}", &*key_window as *const NSWindow),
            None => "keyWindow=nil".to_string(),
        }
    } else {
        "keyWindow=nonmain".to_string()
    };
    let front = frontmost_app_identity_including_self()
        .map(|(name, bundle)| format!("front={name}|{bundle}"))
        .unwrap_or_else(|| "front=nil".to_string());
    let visible = window.is_visible().unwrap_or(false);
    let focused = window.is_focused().unwrap_or(false);
    format!("{key_desc} {front} winVisible={visible} winFocused={focused}")
}

#[cfg(not(target_os = "macos"))]
pub(crate) fn is_panel_shown_active() -> bool {
    true
}

#[cfg(not(target_os = "macos"))]
pub(crate) fn panel_shown_elapsed_ms(_now_ms: i64) -> i64 {
    i64::MAX
}

#[cfg(not(target_os = "macos"))]
pub(crate) fn focus_context_snapshot<R: tauri::Runtime>(_window: &tauri::Window<R>) -> String {
    String::new()
}

#[cfg(target_os = "macos")]
pub(super) fn show_panel_window<R: tauri::Runtime>(
    app: &tauri::AppHandle<R>,
    window: &tauri::WebviewWindow<R>,
) {
    show_floating_window_by_label(app, "main", window, true);
}

/// 面板原生淡出/显隐代际状态：show 抢占时递增代际号并清零在途标志。
static PANEL_FADE_ACTIVE: AtomicBool = AtomicBool::new(false);
static PANEL_FADE_GENERATION: AtomicI64 = AtomicI64::new(0);

fn next_fade_generation() -> i64 {
    PANEL_FADE_GENERATION.fetch_add(1, Ordering::SeqCst) + 1
}

fn is_panel_fading() -> bool {
    PANEL_FADE_ACTIVE.load(Ordering::SeqCst)
}

/// 面板「用户感知可见」的唯一口径：窗口可见且无隐藏动画在途。
pub(super) fn panel_visible_to_user<R: tauri::Runtime>(
    window: &tauri::WebviewWindow<R>,
) -> bool {
    window.is_visible().unwrap_or(false) && !is_panel_fading()
}

/// 全局外部点击 / 切应用监听是否已安装（仅主线程注册一次，生命周期随进程）。
#[cfg(target_os = "macos")]
static OUTSIDE_DISMISS_INSTALLED: AtomicBool = AtomicBool::new(false);

/// 安装 macOS 全局失焦收起监听：
/// `nonactivating_panel`（`_setPreventsActivation=true`）在点击桌面、菜单栏、已激活应用的窗口
/// 或切到无窗口应用（如 Finder）时，macOS 不会派发 `windowDidResignKey`，导致面板永不自动隐藏。
/// 通过 `NSEvent` 全局鼠标按下监听（仅对本应用之外的点击触发）+ `NSWorkspaceDidActivateApplicationNotification`
/// （过滤无物理输入的幻影 blur），实现全场景 0ms 失焦即收起。
#[cfg(target_os = "macos")]
pub(crate) fn ensure_outside_dismiss_monitors<R: tauri::Runtime>(app: &tauri::AppHandle<R>) {
    use std::ptr::NonNull;
    use tauri_nspanel::objc2::msg_send;
    use tauri_nspanel::objc2::rc::Retained;
    use tauri_nspanel::objc2::runtime::AnyObject;
    use tauri_nspanel::objc2_app_kit::{NSEventMask, NSWorkspace};
    use tauri_nspanel::objc2_foundation::{MainThreadMarker, NSString};

    if OUTSIDE_DISMISS_INSTALLED.load(Ordering::SeqCst) {
        return;
    }
    if MainThreadMarker::new().is_none() {
        let app_main = app.clone();
        let _ = app.run_on_main_thread(move || {
            ensure_outside_dismiss_monitors(&app_main);
        });
        return;
    }
    if OUTSIDE_DISMISS_INSTALLED.swap(true, Ordering::SeqCst) {
        return;
    }

    // 1. 全局鼠标按下监听（仅本应用之外的点击会送达，面板内与托盘点击不触发）
    let app_click = app.clone();
    let click_block = block2::RcBlock::new(move |_event: NonNull<AnyObject>| {
        let now = now_millis().unwrap_or(0);
        LAST_OUTSIDE_MOUSE_MS.store(now, Ordering::SeqCst);
        if is_panel_pinned() {
            return;
        }
        if let Ok(panel) = app_click.get_webview_panel("main") {
            if panel.is_visible() {
                let _ = super::hide_panel(&app_click, "outside-click");
            }
        }
    });
    let mask = NSEventMask::LeftMouseDown
        | NSEventMask::RightMouseDown
        | NSEventMask::OtherMouseDown;
    let monitor: Option<Retained<AnyObject>> = unsafe {
        msg_send![
            tauri_nspanel::objc2::class!(NSEvent),
            addGlobalMonitorForEventsMatchingMask: mask,
            handler: &*click_block
        ]
    };
    if let Some(m) = monitor {
        std::mem::forget(m);
        std::mem::forget(click_block);
    } else {
        log_to_file("warn", "panel-dismiss", "addGlobalMonitorForEventsMatchingMask returned nil");
    }

    // 2. 前台应用切换通知（覆盖 Cmd+Tab、Dock 切到无窗口 Finder 等纯键盘/非点击切应用）
    let app_switch = app.clone();
    let switch_block = block2::RcBlock::new(move |_notif: NonNull<AnyObject>| {
        if is_panel_pinned() || !is_panel_shown_active() {
            return;
        }
        let now = now_millis().unwrap_or(0);
        if panel_shown_elapsed_ms(now) < 80 || is_phantom_blur(now) == Some(true) {
            return;
        }
        if let Ok(panel) = app_switch.get_webview_panel("main") {
            if panel.is_visible() {
                let _ = super::hide_panel(&app_switch, "app-switch");
            }
        }
    });
    let notif_name = NSString::from_str("NSWorkspaceDidActivateApplicationNotification");
    let observer: Option<Retained<AnyObject>> = unsafe {
        let workspace = NSWorkspace::sharedWorkspace();
        let center: Retained<AnyObject> = msg_send![&*workspace, notificationCenter];
        let nil_obj: *const AnyObject = std::ptr::null();
        let nil_queue: *const AnyObject = std::ptr::null();
        msg_send![
            &*center,
            addObserverForName: &*notif_name,
            object: nil_obj,
            queue: nil_queue,
            usingBlock: &*switch_block
        ]
    };
    if let Some(obs) = observer {
        std::mem::forget(obs);
        std::mem::forget(switch_block);
    }
}

#[cfg(target_os = "macos")]
pub(super) fn hide_panel_with_native_fade<R: tauri::Runtime>(
    app: &tauri::AppHandle<R>,
    panel: &std::sync::Arc<dyn tauri_nspanel::Panel<R>>,
) {
    use tauri_nspanel::objc2_foundation::MainThreadMarker;

    // 先清活跃态：无论后续走同步主线程还是派发主线程，立刻阻止 resign_key 触发幻影 blur 复活面板。
    PANEL_LAST_SHOWN_MS.store(0, Ordering::SeqCst);
    next_fade_generation();
    PANEL_FADE_ACTIVE.store(false, Ordering::SeqCst);

    if MainThreadMarker::new().is_none() {
        let app_for_main = app.clone();
        let panel_for_main = panel.clone();
        let _ = app.run_on_main_thread(move || {
            hide_panel_with_native_fade(&app_for_main, &panel_for_main);
        });
        return;
    }
    if !panel.is_visible() {
        return;
    }
    // 同步原生 orderOut（animationBehavior=None）：不改 alpha、不同 tick 调 set_alpha_value(1.0)
    // 防止 AppKit 复活回闪；端到端隐藏 ~1-5ms。
    panel.resign_key_window();
    panel.hide();
    let _ = app.emit("clipforge://panel-fade-finished", "hide");
}

#[cfg(target_os = "macos")]
fn show_floating_window_by_label<R: tauri::Runtime>(
    app: &tauri::AppHandle<R>,
    label: &str,
    window: &tauri::WebviewWindow<R>,
    refresh_phantom_base: bool,
) {
    if let Ok(panel) = app.get_webview_panel(label) {
        if label == "main" {
            ensure_outside_dismiss_monitors(app);
        }
        // show 即抢占:递增淡出代际号使在途淡出全部失效,并清掉在途标志,
        // 防止旧 hide 链在唤起后把面板藏掉或把 alpha 拉回 0(隐形面板 bug)。
        next_fade_generation();
        PANEL_FADE_ACTIVE.store(false, Ordering::SeqCst);
        // 幻影 blur 自愈基准:只随用户主动唤起刷新(refresh_phantom_base)。
        // 自愈 reclaim 复用本函数,若也刷新, reclaim 之后 3s 内的静默失焦全部被当
        // 幻影吞掉——后台 app 反复抢 key 时面板几乎永不隐藏(2026-11-27 用户实测)。
        if refresh_phantom_base {
            if let Ok(now) = now_millis() {
                PANEL_LAST_SHOWN_MS.store(now, Ordering::Relaxed);
            }
        }
        // 原生淡出可能在中途被唤起打断:以 0 时长 animator 复位满透明度。
        // 必须走 animator 而非裸 set_alpha_value:在途的 110ms alpha 动画不会因模型值
        // 改变而停止(CA 动画按自身时间线跑完),裸赋值会让面板先淡没再瞬现(闪烁);
        // 0 时长 animator 赋值替换同 key 的在途动画,presentation 立即回到 1——
        // 这就是「动画随时可被硬需求打断」在 AppKit 侧的落点。
        unsafe {
            use tauri_nspanel::objc2::runtime::AnyObject;
            use tauri_nspanel::objc2_app_kit::NSAnimationContext;
            let raw_panel = panel.as_panel();
            let animator: *mut AnyObject = tauri_nspanel::objc2::msg_send![raw_panel, animator];
            if !animator.is_null() {
                NSAnimationContext::beginGrouping();
                let ctx = NSAnimationContext::currentContext();
                ctx.setDuration(0.0);
                let _: () = tauri_nspanel::objc2::msg_send![animator, setAlphaValue: 1.0f64];
                NSAnimationContext::endGrouping();
            } else {
                panel.set_alpha_value(1.0);
            }
        }
        panel.set_level(crate::quick_panel_level());
        panel.order_front_regardless();
        panel.show_and_make_key();
        // 二次唤起时 NSPanel 已 resign_key，show_and_make_key 后再补一次 webview 级
        // set_focus，确保键盘事件能进面板（修复「第二次触发不聚焦、快捷键不生效」）。
        let _ = window.set_focus();
        focus_webview_for_input(window);
        log_to_file(
            "info",
            "panel-focus",
            &format!(
                "show floating window {}: panelVisible={} windowVisible={} focused={} canBecomeKey={} hidesOnDeactivate={}",
                label,
                panel.is_visible(),
                window.is_visible().unwrap_or(false),
                window.is_focused().unwrap_or(false),
                panel.can_become_key_window(),
                panel.hides_on_deactivate()
            ),
        );
    } else {
        let _ = window.show();
        let _ = window.set_focus();
        log_to_file(
            "warn",
            "panel-focus",
            &format!(
                "show floating window {} fallback window path: visible={} focused={}",
                label,
                window.is_visible().unwrap_or(false),
                window.is_focused().unwrap_or(false)
            ),
        );
    }
}

#[cfg(target_os = "macos")]
fn focus_webview_for_input<R: tauri::Runtime>(window: &tauri::WebviewWindow<R>) {
    use tauri_nspanel::objc2_app_kit::{NSResponder, NSWindow as AppKitNSWindow};
    if let Err(error) = window.with_webview(|webview| unsafe {
        let ns_window: &AppKitNSWindow = &*webview.ns_window().cast::<AppKitNSWindow>();
        let webview_responder: &NSResponder = &*webview.inner().cast::<NSResponder>();
        let accepted = ns_window.makeFirstResponder(Some(webview_responder));
        log_to_file(
            "debug",
            "panel-focus",
            &format!("makeFirstResponder(WKWebView) accepted={}", accepted),
        );
    }) {
        log_to_file(
            "warn",
            "panel-focus",
            &format!("focus WKWebView failed: {}", error),
        );
    }
}

#[cfg(not(target_os = "macos"))]
pub(super) fn show_panel_window<R: tauri::Runtime>(
    app: &tauri::AppHandle<R>,
    window: &tauri::WebviewWindow<R>,
) {
    show_floating_window_by_label(app, "main", window, true);
}

#[cfg(not(target_os = "macos"))]
fn show_floating_window_by_label<R: tauri::Runtime>(
    _app: &tauri::AppHandle<R>,
    _label: &str,
    window: &tauri::WebviewWindow<R>,
    _refresh_phantom_base: bool,
) {
    let _ = window.show();
    let _ = window.set_focus();
}
