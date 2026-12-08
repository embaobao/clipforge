/** 快速面板失焦自动隐藏 hook（从 App.tsx 切出）：blur 后延迟查询 Rust 固定状态，未固定则淡出并隐藏窗口。 */
import { invoke } from "@tauri-apps/api/core";
import { useEffect, useRef } from "react";
import { getCurrentWindowSafe, logAppError } from "./panel-shared";

export type PanelBlurHideOptions = {
  /** 设置窗口实例不注册失焦隐藏（settings 复用同一组件树时为 false）。 */
  enabled: boolean;
  /** 面板关闭淡出状态写入器（zustand usePanelUiStore）。 */
  setPanelClosing: (closing: boolean) => void;
  /** 面板进入动画状态写入器（主体 state，仅写不读）。 */
  setIsPanelEntering: (entering: boolean) => void;
  /** 唤起宽限窗口截止时间戳（showQuickPanel 设置，吸收唤起瞬间的 blur→focus 抖动）。 */
  panelFocusGraceUntilRef: { current: number };
  /** 隐藏流程互斥标记（showQuickPanel / 本 hook 共用）。 */
  blurHideInFlightRef: { current: boolean };
};

/** 失焦自动隐藏：blur → 60ms 延迟 → 查 Rust PANEL_PINNED → 未固定则 180ms 淡出后 hide。
 *  边界：固定判定以 Rust 为唯一权威源（前端 settingsRef 可能与 Rust 不同步）。 */
export function usePanelBlurHide({
  enabled,
  setPanelClosing,
  setIsPanelEntering,
  panelFocusGraceUntilRef,
  blurHideInFlightRef,
}: PanelBlurHideOptions) {
  useEffect(() => {
    if (!enabled) return;
    // 浏览器预览无 Tauri 窗口对象；getCurrentWindow() 同步抛错会触发重挂载死循环。
    const appWindow = getCurrentWindowSafe();
    if (!appWindow) return;
    let hideTimer: number | null = null;
    const cancelHide = () => {
      if (hideTimer) window.clearTimeout(hideTimer);
      hideTimer = null;
      setPanelClosing(false);
    };
    let unlisteners: Array<() => void> = [];
    let pendingBlurHide = false;
    // focus 与 guard 是两条通道，focus 可能先于 guard 到达；这段短探测窗
    // 用来区分「reclaim 的夺回」与「用户主动把焦点移回面板」。
    let focusProbeTimer: number | null = null;
    // 失焦隐藏的单一执行体：查 Rust PANEL_PINNED 权威源后原生淡出。
    // 正常 blur（60ms）与宽限期 blur（宽限截止后）共用，避免两份判定逻辑漂移。
    const dispatchBlurHide = async () => {
      pendingBlurHide = false;
      // EcoPaste 式：隐藏决策以 Rust 的 PANEL_PINNED 为唯一权威源。
      // 前端 settingsRef 可能与 Rust 不同步（重启 / 跨窗口写入），且 appWindow.hide()
      // 直连 Tauri 绕过 Rust 守卫——故失焦隐藏前必须查 Rust 是否固定。
      let pinned = false;
      try {
        pinned = await invoke<boolean>("is_panel_pinned_command");
      } catch (error) {
        logAppError("warn", "is_panel_pinned_command failed, assume not pinned", String(error));
      }
      // 日志实证：phantom reclaim 夺回焦点后，focused=true 可能不再伴随 blur，
      // 宽限期计时器到点仍会把正被看着的面板藏掉。隐藏前复核焦点，
      // 有焦点即放弃本次隐藏，等真实失焦再走隐藏链路。
      try {
        if (await appWindow.isFocused()) {
          pendingBlurHide = false;
          blurHideInFlightRef.current = false;
          logAppError("info", "panel-pin: focused panel, blur hide cancelled");
          return;
        }
      } catch (error) {
        logAppError("warn", "isFocused failed, continue hide", String(error));
      }
      if (pinned) {
        blurHideInFlightRef.current = false;
        logAppError("info", "panel-pin: Rust says pinned, blur hide cancelled");
        return;
      }
      // 收起动画走 Rust 原生 NSWindow alpha 淡出（hide_panel 内部）：合成器线程插值,
      // 不触发 WKWebView 重绘,backdrop-filter 不再逐帧重采样（CSS panel-out 方案卡顿根源）。
      logAppError("info", "panel-pin: native fade hide dispatched");
      invoke("hide_quick_panel_command")
        .catch((error) => logAppError("warn", "Hide quick panel failed", String(error)))
        .finally(() => {
          blurHideInFlightRef.current = false;
          setPanelClosing(false);
        });
    };
    // Rust 幻影 blur 自愈信号:后台 app 无用户输入抢 key 时,Rust 已夺回 key 并抢占
    // 在途淡出。此处把随后到达的 blur 当宽限事件忽略——否则前端 60ms 后的 hide
    // invoke 会发起一次真淡出,把刚夺回的面板又藏掉(用户看到「失焦后透明消失」)。
    appWindow
      .listen("clipforge://panel-focus-guard", () => {
        panelFocusGraceUntilRef.current = Date.now() + 600;
        if (focusProbeTimer) {
          window.clearTimeout(focusProbeTimer);
          focusProbeTimer = null;
          // focus 先到、guard 后到：刚才 focused=true 取消了隐藏，
          // 但这是 reclaim 夺回而非用户回归，恢复挂起并重新排隐藏。
          pendingBlurHide = true;
        }
        // guard 可能在 focus 之前或之后到达。只要 blur 还挂着，就按最新
        // deadline 重排（不能只在 hideTimer===null 时排，否则旧 400ms
        // 定时器会先于 guard 的 600ms 宽限触发）。
        if (pendingBlurHide) {
          const waitMs = Math.max(60, panelFocusGraceUntilRef.current - Date.now());
          logAppError("info", "panel-pin: focus guard, re-scheduling pending blur hide");
          if (hideTimer) window.clearTimeout(hideTimer);
          blurHideInFlightRef.current = true;
          hideTimer = window.setTimeout(() => {
            hideTimer = null;
            void dispatchBlurHide();
          }, waitMs);
        }
      })
      .then((unlisten) => {
        unlisteners.push(unlisten);
      })
      .catch((error) => logAppError("warn", "Register focus guard listener failed", String(error)));
    appWindow
      .onFocusChanged(({ payload: focused }) => {
        if (focused) {
          setIsPanelEntering(true);
          if (pendingBlurHide) {
            if (Date.now() < panelFocusGraceUntilRef.current) {
              // guard 刚续期宽限窗：焦点回归可能是 reclaim 夺回，保留计时器，
              // 由面板内真实按键/点击（cancelPendingBlurHide）决定取消。
              logAppError("info", "panel-pin: focus returned inside grace, keep scheduled hide");
              return;
            }
            // 超过宽限窗的人类焦点回归照旧取消；但 focus 通道可能先于 guard
            // 到达，留短探测窗，让随后的 reclaim guard 恢复挂起。
            blurHideInFlightRef.current = false;
            pendingBlurHide = false;
            cancelHide();
            if (focusProbeTimer) window.clearTimeout(focusProbeTimer);
            focusProbeTimer = window.setTimeout(() => {
              focusProbeTimer = null;
            }, 800);
            return;
          }
          blurHideInFlightRef.current = false;
          cancelHide();
          return;
        }
        if (Date.now() < panelFocusGraceUntilRef.current) {
          // 宽限窗只吸收 show/reclaim 瞬间的 blur→focus 抖动，不能无限吞掉真失焦：
          // 改为在宽限截止后照常走隐藏；窗内焦点回来时保留计时器，真实输入会取消。
          const waitMs = Math.max(60, panelFocusGraceUntilRef.current - Date.now());
          logAppError("info", "panel-pin: blur during focus grace, defer hide");
          cancelHide();
          blurHideInFlightRef.current = true;
          pendingBlurHide = true;
          hideTimer = window.setTimeout(() => {
            hideTimer = null;
            void dispatchBlurHide();
          }, waitMs);
          return;
        }
        if (blurHideInFlightRef.current) {
          logAppError("info", "panel-pin: blur ignored, hide already in flight");
          return;
        }
        cancelHide();
        blurHideInFlightRef.current = true;
        pendingBlurHide = true;
        logAppError("info", "panel-pin: blur detected, scheduling hide in 16ms");
        hideTimer = window.setTimeout(() => {
          hideTimer = null;
          void dispatchBlurHide();
        }, 16);
      })
      .catch((error) => logAppError("warn", "Register focus listener failed", String(error)));
    // show 路径只重置 blurHideInFlightRef/宽限（use-panel-show），不清本 hook 的
    // hideTimer/pendingBlurHide。快速 toggle 隐藏再唤起时，旧 600ms 计时器会
    // 到期把刚唤起的面板藏掉；这里在 show 事件上彻底清理挂起状态。
    appWindow
      .listen("clipforge://show-quick-panel", () => {
        cancelHide();
        pendingBlurHide = false;
        if (focusProbeTimer) {
          window.clearTimeout(focusProbeTimer);
          focusProbeTimer = null;
        }
      })
      .then((unlisten) => {
        unlisteners.push(unlisten);
      })
      .catch((error) => logAppError("warn", "Register show listener failed", String(error)));
    // reclaim 夺回焦点若是幻影事件，用户并没有真输入；宽限窗内保留的计时器
    // 必须由面板里的真实按键/点击取消，否则用户正在打字会被 600ms 后藏掉。
    const cancelPendingBlurHide = () => {
      if (focusProbeTimer) {
        window.clearTimeout(focusProbeTimer);
        focusProbeTimer = null;
      }
      if (!pendingBlurHide) return;
      cancelHide();
      pendingBlurHide = false;
      blurHideInFlightRef.current = false;
      logAppError("info", "panel-pin: real input cancelled pending blur hide");
    };
    window.addEventListener("keydown", cancelPendingBlurHide);
    window.addEventListener("mousedown", cancelPendingBlurHide);
    return () => {
      cancelHide();
      if (focusProbeTimer) window.clearTimeout(focusProbeTimer);
      window.removeEventListener("keydown", cancelPendingBlurHide);
      window.removeEventListener("mousedown", cancelPendingBlurHide);
      unlisteners.forEach((unlisten) => unlisten());
    };
  }, [enabled, setPanelClosing, setIsPanelEntering, panelFocusGraceUntilRef, blurHideInFlightRef]);
}

/** 托盘/快捷键唤起与隐藏事件监听（clipforge://show-quick-panel / hide-quick-panel）。
 * 回调经 ref 间接调用：showQuickPanel 依赖链含非稳定引用（captureClipboard 等普通函数），
 * 若直接进 deps，每次唤起引发的连续 setState 会让本 effect 反复重建；cleanup 时 listen
 * promise 若尚未 resolve，unlisten 不会被压入旧数组 → 旧监听泄漏一份。表现为同一次唤起
 * mergeTopClip/manual capture 被执行 N 次（每次都过 osascript 慢路径），列表延迟跳动。 */
export function usePanelWindowListeners({
  enabled,
  setPanelClosing,
  setIsPanelEntering,
  showQuickPanel,
}: {
  enabled: boolean;
  setPanelClosing: (closing: boolean) => void;
  setIsPanelEntering: (entering: boolean) => void;
  showQuickPanel: (reason: "shortcut" | "tray") => void;
}) {
  const showQuickPanelRef = useRef(showQuickPanel);
  useEffect(() => {
    showQuickPanelRef.current = showQuickPanel;
  });
  useEffect(() => {
    if (!enabled) return;
    // 浏览器预览无 Tauri 窗口对象；getCurrentWindow() 同步抛错会触发重挂载死循环。
    const appWindow = getCurrentWindowSafe();
    if (!appWindow) return;
    let disposed = false;
    const unlisteners: Array<() => void> = [];
    appWindow
      .listen<string>("clipforge://show-quick-panel", ({ payload }) => {
        showQuickPanelRef.current(payload === "tray" ? "tray" : "shortcut");
      })
      .then((unlisten) => {
        if (disposed) unlisten();
        else unlisteners.push(unlisten);
      })
      .catch((error) => logAppError("warn", "Register tray listener failed", String(error)));
    appWindow
      .listen<string>("clipforge://hide-quick-panel", () => {
        // 事件在 Rust hide_panel 完成窗口隐藏之后才发出，这里只复位前端动画状态。
        // 不得按本地 panelPinned 拦截——那是「谁拦 hide」的第二个权威源（漂移时把
        // 已隐藏窗口的状态卡在 entering，且 pin 本不该拦显式收起）。
        setIsPanelEntering(false);
        setPanelClosing(false);
      })
      .then((unlisten) => {
        if (disposed) unlisten();
        else unlisteners.push(unlisten);
      })
      .catch((error) => logAppError("warn", "Register quick panel hide listener failed", String(error)));
    return () => {
      // disposed 防竞态：cleanup 先于 listen resolve 时，迟到的 unlisten 自行解绑。
      disposed = true;
      unlisteners.forEach((unlisten) => unlisten());
    };
    // 回调走 ref，effect 只注册一次；额外 deps 均为 setState/store 稳定引用。
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [enabled, setPanelClosing, setIsPanelEntering]);
}
