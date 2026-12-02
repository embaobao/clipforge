// 列表数据加载效果（S5 从 App.tsx 迁出）：SWR 快照回放 + search_clip_records 后台校验。
import { invoke } from "@tauri-apps/api/core";
import { useEffect, useRef } from "react";
import type { TranslationKey } from "../i18n";
import type { AppSettings } from "./app-settings";
import type { ClipItem } from "./clip-model";
import { normalizeClip } from "./clip-model";
import { peekViewClipEntry, setViewClipEntry } from "./view-clip-cache";
import { isQueryClipPayload, type QueryClipPayload } from "./use-clipboard-list";
import type { SearchClipsRequest } from "./clip-search";
import { shouldReplaceSnapshotList, type ClipHead } from "./search-snapshot-replace-guard";
import { logAppError } from "./panel-shared";

export function useSearchSnapshotQuery(options: {
  isSettingsWindow: boolean;
  searchRequestKey: string;
  settingsRef: { current: AppSettings };
  clipsRef: { current: ClipItem[] };
  selectedIdRef: { current: string | null };
  searchRequestRef: { current: SearchClipsRequest };
  setClips: React.Dispatch<React.SetStateAction<ClipItem[]>>;
  setSelectedId: React.Dispatch<React.SetStateAction<string | null>>;
  setNextCursor: React.Dispatch<React.SetStateAction<string | null>>;
  setRestoreScroll: React.Dispatch<React.SetStateAction<{ top: number; token: string } | null>>;
  restoreScrollTokenRef: { current: number };
  setNativeStatus: (status: string) => void;
  tr: (key: TranslationKey, params?: Record<string, string | number>) => string;
}) {
  const o = options;
  // setter/ref 经 o 引用总是最新，deps 只需驱动重跑的 searchRequestKey/tr。
  const { searchRequestKey, tr } = o;
  // 当前 clips 归属的请求 key（搜索词/视图/过滤条件之一变化时随之改变）。
  // 守卫据此区分「同请求重复回填」与「换请求后的陈旧列表」，后者必须整表替换。
  const appliedRequestKeyRef = useRef<string | null>(null);
  useEffect(() => {
    if (o.isSettingsWindow) return;
    let cancelled = false;
    const request = JSON.parse(searchRequestKey) as SearchClipsRequest;
    o.searchRequestRef.current = request;
    // SWR(panel-list-perf):先回放缓存快照——命中即零 IPC,列表/游标/选中/滚动一次到位,
    // 消除切视图时「在途期间旧数据被新视图过滤成空态」的闪烁;随后后台拉新校验。
    const cached = peekViewClipEntry(searchRequestKey);
    if (cached) {
      o.clipsRef.current = cached.items;
      o.setClips(cached.items);
      appliedRequestKeyRef.current = searchRequestKey;
      o.setNextCursor(cached.nextCursor);
      o.setSelectedId(
        cached.selectedId && cached.items.some((item) => item.id === cached.selectedId)
          ? cached.selectedId
          : (cached.items[0]?.id ?? null),
      );
    } else {
      // 未命中(首次进视图/写操作已失效):游标先清零,防止旧视图游标冒充新视图的 hasMore。
      o.setNextCursor(null);
    }
    // 每次视图切换都驱动一次滚动恢复:命中用快照 scrollTop,未命中回顶。
    o.restoreScrollTokenRef.current += 1;
    o.setRestoreScroll({ top: cached?.scrollTop ?? 0, token: String(o.restoreScrollTokenRef.current) });
    invoke<QueryClipPayload>("search_clip_records", { input: request })
      .then((payload) => {
        if (cancelled) return;
        if (!isQueryClipPayload(payload)) throw new Error("Invalid search_clip_records payload");
        const items = payload.items
          .map((item) => normalizeClip(item, o.settingsRef.current))
          .filter((item): item is ClipItem => Boolean(item));
        // 替换守卫：换请求后当前列表是上一次查询的残留，即便首条 id+hash 一致也必须整表替换，
        // 否则清空搜索会被旧搜索结果的首条冒充「数据未变」，列表永久停在搜索命中的少数条目。
        // 同请求 + 首条一致时才跳过，保住快照里已分页加载的条数（整表替换会被 limit 截断回 200）。
        const currentHead: ClipHead | null = o.clipsRef.current[0] ?? null;
        const incomingHead: ClipHead | null = items[0] ?? null;
        if (
          shouldReplaceSnapshotList({
            appliedRequestKey: appliedRequestKeyRef.current,
            incomingRequestKey: searchRequestKey,
            currentHead,
            incomingHead,
          })
        ) {
          o.clipsRef.current = items;
          o.setClips(items);
        }
        appliedRequestKeyRef.current = searchRequestKey;
        o.setNextCursor(payload.nextCursor ?? null);
        o.setSelectedId((current) =>
          current && items.some((item) => item.id === current) ? current : (items[0]?.id ?? null),
        );
        // 回写快照:items 取 clipsRef(守卫跳过时保留分页态);scrollTop 沿用快照对象的最新值。
        setViewClipEntry(searchRequestKey, {
          items: o.clipsRef.current,
          nextCursor: payload.nextCursor ?? null,
          scrollTop: cached?.scrollTop ?? 0,
          selectedId: o.selectedIdRef.current,
        });
      })
      .catch((error) => {
        if (!cancelled) {
          logAppError("warn", "Search clip records failed", String(error));
          o.setNativeStatus(tr("main.status.searchFailed"));
        }
      });
    return () => {
      cancelled = true;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [o.isSettingsWindow, searchRequestKey, tr]);
}
