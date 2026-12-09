use super::capture_worker::{self, CaptureJob, CAPTURE_QUEUE_CAPACITY};
use clipboard_rs::{ClipboardHandler, ClipboardWatcher, ClipboardWatcherContext};
use std::sync::mpsc::{self, SyncSender};
use std::thread;
use std::time::{Duration, Instant};
use tauri::{Emitter, Runtime};

pub fn init<R>(app_handle: tauri::AppHandle<R>)
where
    R: Runtime,
{
    // 双实例隔离开关：dev/测试实例设置 CLIPFORGE_DISABLE_CAPTURE=1 时跳过剪贴板监听，
    // 避免与正式实例同时采集造成重复入库（2026-09-10 双实例互相触发污染剪贴板历史）。
    if std::env::var("CLIPFORGE_DISABLE_CAPTURE").as_deref() == Ok("1") {
        crate::log_to_file(
            "warn",
            "clipboard-monitor",
            "capture disabled: CLIPFORGE_DISABLE_CAPTURE=1 (secondary instance)",
        );
        return;
    }

    start_log_maintenance_thread();

    // 采集工作线程先于轮询线程启动：轮询回调只做「读板 + 指纹 + 入队」，
    // 设置过滤、入库、应用上下文与事件推送在工作线程按复制顺序执行。
    // 线程起不来时接收端随闭包丢弃，入队会退回任务，轮询线程退回内联采集。
    let (capture_tx, capture_rx) = mpsc::sync_channel(CAPTURE_QUEUE_CAPACITY);
    let worker_app_handle = app_handle.clone();
    if let Err(error) = capture_worker::spawn(capture_rx, move |job| {
        process_capture_job(&worker_app_handle, job)
    }) {
        crate::log_to_file(
            "error",
            "clipboard-monitor",
            &format!("spawn capture worker failed, capturing inline: {}", error),
        );
    }
    let spawn_result = thread::Builder::new()
        .name("clipforge-clipboard-watcher".to_string())
        .spawn(move || {
            // 自动重连守护循环：clipboard-rs 在系统休眠唤醒或剪贴板异常后可能退出 start_watch，
            // 退避重建 watcher，根治剪贴板监听偶发永久失效。
            let mut restart_count: u64 = 0;
            let mut backoff_ms: u64 = 500;
            loop {
                let started_at = Instant::now();
                let mut monitor = ClipboardMonitor::new(app_handle.clone(), capture_tx.clone());
                if restart_count == 0 {
                    crate::log_to_file(
                        "info",
                        "clipboard-monitor",
                        "priming: reading clipboard before watcher start",
                    );
                    monitor.process_current_clipboard();
                }

                let mut watcher = match build_watcher_context::<R>() {
                    Ok(watcher) => watcher,
                    Err(error) => {
                        restart_count += 1;
                        crate::log_to_file(
                            "error",
                            "clipboard-monitor",
                            &format!(
                                "watcher init failed (attempt={}, retry_ms={}): {}",
                                restart_count, backoff_ms, error
                            ),
                        );
                        thread::sleep(Duration::from_millis(backoff_ms));
                        backoff_ms = (backoff_ms * 2).min(5_000);
                        continue;
                    }
                };

                let priming_detected = monitor.detected_seq;
                let priming_state_changes = monitor.observe.state_seq;
                crate::log_to_file(
                    "info",
                    "clipboard-monitor",
                    &format!(
                        "watcher started, mode={}, restarts={}, priming_detected={}, state_changes={}, queue={}",
                        watcher_mode(),
                        restart_count,
                        priming_detected,
                        priming_state_changes,
                        CAPTURE_QUEUE_CAPACITY
                    ),
                );
                watcher.add_handler(monitor);
                watcher.start_watch();
                let uptime_secs = started_at.elapsed().as_secs();
                if uptime_secs >= 60 {
                    backoff_ms = 500;
                }
                restart_count += 1;
                crate::log_to_file(
                    "warn",
                    "clipboard-monitor",
                    &format!(
                        "watcher stopped, reason=start_watch_returned, uptime_secs={}, restarting_in_ms={}",
                        uptime_secs, backoff_ms
                    ),
                );
                thread::sleep(Duration::from_millis(backoff_ms));
                backoff_ms = (backoff_ms * 2).min(5_000);
            }
        });

    if let Err(error) = spawn_result {
        crate::log_to_file(
            "error",
            "clipboard-monitor",
            &format!("spawn watcher thread failed: {}", error),
        );
    }
}

/// 日志用的短指纹：不足 8 字符或非 ASCII 边界时原样返回，避免切片 panic。
/// 指纹本身是十六进制字符串，这里只做防御性截断，不参与任何去重判定。
fn short_hash(hash: &str) -> &str {
    hash.get(..8).unwrap_or(hash)
}

/// 监听可观测性状态：边沿记录暂停/抑制/正常状态，30 秒窗口聚合重复跳过原因。
#[derive(Debug)]
struct ObserveState {
    last_state: &'static str,
    state_seq: u64,
    last_skip_reason: &'static str,
    skip_window_started: Instant,
    skip_suppressed: u64,
}

impl ObserveState {
    fn new() -> Self {
        Self {
            last_state: "",
            state_seq: 0,
            last_skip_reason: "",
            skip_window_started: Instant::now(),
            skip_suppressed: 0,
        }
    }

    /// 记录监听状态边沿。只有状态真正切换才落日志，用于区分「监听挂了」与「内容没变」。
    fn observe_state(&mut self, state: &'static str) {
        if self.last_state == state {
            return;
        }
        let previous = if self.last_state.is_empty() {
            "init"
        } else {
            self.last_state
        };
        self.state_seq += 1;
        crate::log_to_file(
            "info",
            "clipboard-monitor",
            &format!(
                "monitor state: {} -> {}, seq={}",
                previous, state, self.state_seq
            ),
        );
        self.last_state = state;
    }

    /// 记录一次「本轮跳过采集」的原因，同原因 30 秒内只聚合不逐条落盘。
    fn observe_skip(&mut self, reason: &'static str, detail: &str) {
        let reason_changed = self.last_skip_reason != reason;
        if !reason_changed && self.skip_window_started.elapsed() < Duration::from_secs(30) {
            self.skip_suppressed += 1;
            return;
        }
        crate::log_to_file(
            "info",
            "clipboard-monitor",
            &format!(
                "skip: reason={}, {}, suppressed={}",
                reason, detail, self.skip_suppressed
            ),
        );
        self.last_skip_reason = reason;
        self.skip_window_started = Instant::now();
        self.skip_suppressed = 0;
    }
}

struct ClipboardMonitor<R: Runtime> {
    app_handle: tauri::AppHandle<R>,
    last_fingerprint: String,
    last_change_count: Option<i64>,
    consecutive_errors: u64,
    last_log_time: Instant,
    observe: ObserveState,
    detected_seq: u64,
    /// 入队通道；队列满或 worker 退出时退回内联采集。
    capture_tx: SyncSender<CaptureJob>,
    /// 内联回退最近一次告警的时刻：每分钟最多告警一次，队列长期满时不刷屏，
    /// 也不会让后出现的另一种故障（worker 退出）被首次告警吞掉。
    inline_fallback_logged_at: Option<Instant>,
}

impl<R> ClipboardMonitor<R>
where
    R: Runtime,
{
    fn new(app_handle: tauri::AppHandle<R>, capture_tx: SyncSender<CaptureJob>) -> Self {
        Self {
            app_handle,
            capture_tx,
            last_fingerprint: String::new(),
            last_change_count: None,
            consecutive_errors: 0,
            last_log_time: Instant::now(),
            observe: ObserveState::new(),
            detected_seq: 0,
            inline_fallback_logged_at: None,
        }
    }

    /// 轮询线程侧：读板 + raw 指纹去重 + 入队。慢步骤（设置过滤、入库、事件推送）全部在
    /// 工作线程的 `process_capture_job`，回调因此能在读板耗时内返回，不漏掉连发复制。
    fn process_current_clipboard(&mut self) {
        if crate::is_listen_paused() {
            self.observe.observe_state("paused");
            return;
        }
        self.observe.observe_state("active");

        let current_change_count = super::read::pasteboard_change_count();
        let read_started_at = Instant::now();
        match super::read_clipboard_payload() {
            Ok(Some(raw_payload)) => {
                super::read::record_observed_change_count(current_change_count);
                if self.consecutive_errors > 0 {
                    crate::log_to_file(
                        "info",
                        "clipboard-monitor",
                        &format!(
                            "read error recovered after {} consecutive failures",
                            self.consecutive_errors
                        ),
                    );
                    self.consecutive_errors = 0;
                    self.last_log_time = Instant::now();
                }
                let raw_fingerprint = crate::clipboard_payload_fingerprint(&raw_payload);
                // 精确指纹写回抑制：仅抑制与 ClipForge 刚写回内容一致的指纹；
                // 用户在粘贴后立即复制的新内容照常捕获，且同时刷新 changeCount 防止后续「复复制原内容」被吞。
                if crate::should_skip_writeback_for(&raw_fingerprint) {
                    self.last_change_count = current_change_count;
                    self.last_fingerprint = raw_fingerprint;
                    self.observe.observe_state("writeback-suppressed");
                    return;
                }
                // 仅当指纹与系统 changeCount 均未变化时才跳过（解决「复制A→粘贴B→再复制A」被旧指纹吞掉）。
                let change_count_same =
                    current_change_count.is_some() && current_change_count == self.last_change_count;
                if raw_fingerprint == self.last_fingerprint
                    && (change_count_same || current_change_count.is_none())
                {
                    self.observe.observe_skip(
                        "unchanged",
                        &format!("raw={}", short_hash(&raw_fingerprint)),
                    );
                    return;
                }
                self.last_change_count = current_change_count;
                self.last_fingerprint = raw_fingerprint.clone();

                let now = crate::now_millis().unwrap_or(0);
                self.detected_seq += 1;
                // processed 指纹要等设置过滤之后才有，由工作线程的 `recorded` 行给出；
                // 这里落 raw 与读板耗时，排队不排队都能从日志判定。
                crate::log_to_file(
                    "info",
                    "clipboard-monitor",
                    &format!(
                        "detected change, seq={}, raw={}, read_ms={}, ts={}",
                        self.detected_seq,
                        short_hash(&raw_fingerprint),
                        read_started_at.elapsed().as_millis(),
                        now
                    ),
                );

                let job = CaptureJob {
                    payload: raw_payload,
                    raw_fingerprint,
                    seq: self.detected_seq,
                    detected_at: Instant::now(),
                    observed_at: now,
                };
                match capture_worker::enqueue(&self.capture_tx, job) {
                    Ok(()) => {}
                    Err(job) => {
                        // 队列满或 worker 已退出：退回内联采集，宁可阻塞轮询也不丢这一条。
                        let silent = self
                            .inline_fallback_logged_at
                            .is_some_and(|at| at.elapsed() < Duration::from_secs(60));
                        if !silent {
                            self.inline_fallback_logged_at = Some(Instant::now());
                            crate::log_to_file(
                                "warn",
                                "clipboard-monitor",
                                "capture queue unavailable (full or worker exited), capturing inline",
                            );
                        }
                        process_capture_job(&self.app_handle, job);
                    }
                }
            }
            Ok(None) => {
                self.observe.observe_skip("no-payload", "read returned empty");
            }
            Err(error) => {
                self.consecutive_errors += 1;
                if self.consecutive_errors <= 3 || self.consecutive_errors % 100 == 0 {
                    let elapsed = self.last_log_time.elapsed().as_secs();
                    if elapsed > 60 || self.consecutive_errors <= 3 {
                        crate::log_to_file(
                            "warn",
                            "clipboard-monitor",
                            &format!("read error ({}): {}", self.consecutive_errors, error),
                        );
                        self.last_log_time = Instant::now();
                    }
                }
            }
        }
    }
}

/// 工作线程侧的采集：设置过滤 → 入库（含应用上下文）→ 事件推送。
///
/// 为什么搬出轮询线程：这些步骤同步执行实测每次 331–807ms，留在 clipboard-rs 回调里
/// 会让回调期间的剪贴板变化读不到。失败时指纹不回滚（P1 待修缺陷），行为与搬出前一致。
fn process_capture_job<R: Runtime>(app_handle: &tauri::AppHandle<R>, job: CaptureJob) {
    let CaptureJob {
        payload,
        raw_fingerprint,
        seq,
        detected_at,
        observed_at,
    } = job;
    let payload = match crate::apply_capture_settings(payload) {
        Ok(Some(payload)) => payload,
        Ok(None) => {
            crate::log_to_file(
                "info",
                "clipboard-monitor",
                &format!(
                    "capture skipped by settings, seq={}, hash={}",
                    seq,
                    short_hash(&raw_fingerprint)
                ),
            );
            return;
        }
        Err(error) => {
            crate::log_to_file(
                "warn",
                "clipboard-monitor",
                &format!(
                    "capture skipped by settings error, seq={}, hash={}, reason={}",
                    seq,
                    short_hash(&raw_fingerprint),
                    error
                ),
            );
            return;
        }
    };
    let fingerprint = crate::clipboard_payload_fingerprint(&payload);
    if fingerprint.is_empty() {
        crate::log_to_file(
            "info",
            "clipboard-monitor",
            &format!(
                "capture skipped, seq={}, hash={}, reason=empty-fingerprint",
                seq,
                short_hash(&raw_fingerprint)
            ),
        );
        return;
    }

    // raw / processed 双指纹在此对照，验证「设置改写 payload 导致指纹漂移」；
    // queue_wait_ms 与 capture_ms 把端到端延迟拆成排队与处理两段。
    let capture_started_at = Instant::now();
    let capture_result =
        crate::capture_clip_payload(payload, Some("Clipboard".to_string()), observed_at);
    let capture_ms = capture_started_at.elapsed().as_millis();
    match capture_result {
        Ok(payload) => {
            crate::log_to_file(
                "debug",
                "clipboard-monitor",
                &format!(
                    "recorded: status={}, id={}, seq={}, raw={}, processed={}, identical={}, queue_wait_ms={}, capture_ms={}",
                    payload.status,
                    payload.item.id,
                    seq,
                    short_hash(&raw_fingerprint),
                    short_hash(&fingerprint),
                    raw_fingerprint == fingerprint,
                    capture_started_at.duration_since(detected_at).as_millis(),
                    capture_ms
                ),
            );
            let payload_json = crate::ClipboardChangePayload {
                change_count: observed_at,
                has_change: true,
                preview: Some(payload.item.plain_text.chars().take(40).collect()),
                preview_len: Some(payload.item.plain_text.chars().count() as i64),
            };
            if let Err(error) = app_handle.emit("clipboard-changed", payload_json) {
                crate::log_to_file(
                    "warn",
                    "clipboard-monitor",
                    &format!("emit clipboard-changed failed: {}", error),
                );
            }
        }
        Err(error) => {
            // 指纹在 capture 之前已提交且失败不回滚（P1 待修缺陷）。
            // 这里只把「指纹被保留」写进证据，不改动任何回滚行为。
            crate::log_to_file(
                "error",
                "clipboard-monitor",
                &format!(
                    "capture failed: seq={}, processed={}, error={}, fingerprint_kept=true",
                    seq,
                    short_hash(&fingerprint),
                    error
                ),
            );
        }
    }
}

impl<R> ClipboardHandler for ClipboardMonitor<R>
where
    R: Runtime,
{
    fn on_clipboard_change(&mut self) {
        self.process_current_clipboard();
    }
}

fn build_watcher_context<R: Runtime>() -> Result<ClipboardWatcherContext<ClipboardMonitor<R>>, String> {
    #[cfg(target_os = "windows")]
    {
        ClipboardWatcherContext::new().map_err(|error| error.to_string())
    }
    #[cfg(not(target_os = "windows"))]
    {
        ClipboardWatcherContext::new_with_interval(Duration::from_millis(120))
            .map_err(|error| error.to_string())
    }
}

fn watcher_mode() -> &'static str {
    #[cfg(target_os = "macos")]
    { "macos-poll-120ms" }
    #[cfg(target_os = "windows")]
    { "windows-event-driven" }
    #[cfg(all(unix, not(target_os = "macos")))]
    { "unix-poll-120ms" }
}

fn start_log_maintenance_thread() {
    let spawn_result = thread::Builder::new()
        .name("clipforge-log-maintenance".to_string())
        .spawn(move || {
            let mut last_cleanup_run = Instant::now();
            loop {
                thread::sleep(Duration::from_secs(60));
                let cfg = crate::read_log_cleanup_settings();
                if cfg.auto_cleanup
                    && last_cleanup_run.elapsed()
                        >= Duration::from_secs(cfg.interval_min.saturating_mul(60))
                {
                    crate::cleanup_logs_if_needed();
                    last_cleanup_run = Instant::now();
                }
            }
        });

    if let Err(error) = spawn_result {
        crate::log_to_file(
            "warn",
            "clipboard-monitor",
            &format!("spawn log maintenance failed: {}", error),
        );
    }
}
