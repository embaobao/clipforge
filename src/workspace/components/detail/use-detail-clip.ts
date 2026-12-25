/** 详情页局部水合 hook：瘦投影条目按 id 拉取完整正文，结果只进 detailCache，不写回主列表 clips 状态。
 *  优先读缓存（零 IPC）；切换稳定后空闲预取 prev/next 各 1 条；保存/改标签后由调用方 invalidate。 */
import { invoke } from "@tauri-apps/api/core";
import { useCallback, useEffect, useRef, useState } from "react";
import type { AppSettings, ClipItem } from "../../../App";
import { detailCache } from "./detail-cache";

/** 可将后端原始 payload 归一化为完整 ClipItem 的纯函数（由上层注入，避免 hook 耦合 clip-model）。 */
export type NormalizeClip = (raw: Partial<ClipItem>, settings: AppSettings) => ClipItem | null;

/** 详情条目水合入参：当前摘要条目、相邻条目与写回所需快照。 */
export type UseDetailClipOptions = {
  summaryClip: ClipItem | null;
  prevClip: ClipItem | null;
  nextClip: ClipItem | null;
  settingsRef: { current: AppSettings };
  normalizeClip: NormalizeClip;
};

/** 详情条目水合结果：完整条目 + 加载/错误/重试；clip 在加载中回退为摘要条目以保证界面可浏览。 */
export type UseDetailClipResult = {
  clip: ClipItem | null;
  loading: boolean;
  error: string | null;
  retry: () => void;
};

type FetchState = {
  key: string;
  clip: ClipItem | null;
  error: string | null;
  status: "idle" | "loading" | "ready" | "error";
};

type IdleHandle = { kind: "idle"; id: number } | { kind: "timeout"; id: number };

/** requestIdleCallback 兜底 setTimeout，返回可取消句柄。 */
function scheduleIdle(task: () => void, timeout = 1200): IdleHandle {
  if (typeof window.requestIdleCallback === "function") {
    return { kind: "idle", id: window.requestIdleCallback(task, { timeout }) };
  }
  return { kind: "timeout", id: window.setTimeout(task, 80) };
}

function cancelIdle(handle: IdleHandle) {
  if (handle.kind === "idle") {
    window.cancelIdleCallback?.(handle.id);
  } else {
    window.clearTimeout(handle.id);
  }
}

/** 保存/改标签成功后调用：清理该条目所有版本的详情缓存，下次进入重新拉取最新内容。 */
export function invalidateDetailClip(clipId: string) {
  detailCache.invalidate(clipId);
}

/** 拉取并归一化单条完整详情；失败返回 null（预取静默，不抛错）。 */
async function fetchDetail(
  target: ClipItem,
  normalizeClip: NormalizeClip,
  settingsRef: { current: AppSettings },
): Promise<ClipItem | null> {
  const cached = detailCache.get(target.id, target.updatedAt);
  if (cached) return cached;
  const raw = await invoke<Partial<ClipItem>>("get_clip_detail", { id: target.id });
  const full = normalizeClip({ ...raw, isSummary: false }, settingsRef.current);
  if (full) detailCache.set(target.id, target.updatedAt, full);
  return full;
}

/**
 * 详情页局部水合：
 * - 非摘要条目直接返回（零 IPC）；
 * - 摘要条目先查 detailCache，命中即返回完整条目；
 * - 未命中调用 get_clip_detail，仅维护局部 state，不触碰主列表；
 * - 切换稳定后空闲预取 prev/next 各 1 条。
 */
export function useDetailClip({
  summaryClip,
  prevClip,
  nextClip,
  settingsRef,
  normalizeClip,
}: UseDetailClipOptions): UseDetailClipResult {
  const summary = summaryClip;
  const needsHydration = Boolean(summary?.isSummary);
  const cacheKey = summary ? `${summary.id}:${summary.updatedAt ?? ""}` : "";
  const [state, setState] = useState<FetchState>({ key: "", clip: null, error: null, status: "idle" });
  const [retryTick, setRetryTick] = useState(0);
  const normalizeRef = useRef(normalizeClip);
  normalizeRef.current = normalizeClip;

  // 缓存命中在 render 直接读取（LRU get 只刷新顺序），保证预取/外部失效后立即可见。
  const cached = summary && needsHydration ? detailCache.get(summary.id, summary.updatedAt) : null;

  useEffect(() => {
    if (!summary || !summary.isSummary) return;
    const key = `${summary.id}:${summary.updatedAt ?? ""}`;
    const hit = detailCache.get(summary.id, summary.updatedAt);
    if (hit) {
      setState({ key, clip: hit, error: null, status: "ready" });
      return;
    }
    let cancelled = false;
    setState((prev) => (prev.key === key && prev.status === "ready" ? prev : { key, clip: null, error: null, status: "loading" }));
    fetchDetail(summary, normalizeRef.current, settingsRef)
      .then((full) => {
        if (cancelled) return;
        if (!full) {
          setState({ key, clip: null, error: "detail_empty", status: "error" });
          return;
        }
        setState({ key, clip: full, error: null, status: "ready" });
      })
      .catch((cause: unknown) => {
        if (cancelled) return;
        setState({ key, clip: null, error: String(cause ?? "detail_load_failed"), status: "error" });
      });
    return () => {
      cancelled = true;
    };
  }, [summary?.id, summary?.updatedAt, summary?.isSummary, settingsRef, retryTick]);

  // 切换稳定后空闲预取相邻条目；仅摘要条目需要补全，已缓存则跳过。
  useEffect(() => {
    if (!summary) return;
    const targets = [prevClip, nextClip].filter(
      (item): item is ClipItem => Boolean(item?.isSummary && !detailCache.get(item.id, item.updatedAt)),
    );
    if (!targets.length) return;
    let cancelled = false;
    const handle = scheduleIdle(() => {
      for (const target of targets) {
        if (cancelled) return;
        void fetchDetail(target, normalizeRef.current, settingsRef).catch(() => {
          /* 预取失败静默，不打扰前台浏览 */
        });
      }
    });
    return () => {
      cancelled = true;
      cancelIdle(handle);
    };
  }, [summary?.id, summary?.updatedAt, prevClip?.id, prevClip?.updatedAt, nextClip?.id, nextClip?.updatedAt, settingsRef]);

  const retry = useCallback(() => setRetryTick((tick) => tick + 1), []);

  const loading = Boolean(needsHydration && !cached && state.key === cacheKey && state.status === "loading");
  const error = needsHydration && !cached && state.key === cacheKey && state.status === "error" ? state.error : null;
  const resolved = cached ?? (state.key === cacheKey && state.status === "ready" ? state.clip : null);
  const clip = resolved ?? summary ?? null;

  return { clip, loading, error, retry };
}
