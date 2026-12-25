/** 详情页完整条目 LRU 缓存（纯 TS，零 React 依赖）。
 *  键为 `${clipId}:${updatedAt ?? ""}`：条目更新时间变化即视为新版本，避免读到旧正文。
 *  容量默认 32，命中刷新顺序，invalidate 按 clipId 清理该条目所有版本。 */
import type { ClipItem } from "../../../clipboard/clip-model";

/** 详情缓存操作面：get / set / invalidate / clear / size。 */
export type DetailCache<T> = {
  /** 读取缓存并刷新 LRU 顺序；未命中返回 null。 */
  get: (clipId: string, updatedAt?: number | string | null) => T | null;
  /** 写入缓存，超出容量时淘汰最久未使用项。 */
  set: (clipId: string, updatedAt: number | string | null | undefined, value: T) => void;
  /** 按 clipId 清理该条目的所有版本。 */
  invalidate: (clipId: string) => void;
  /** 清空全部缓存。 */
  clear: () => void;
  /** 当前缓存条目数。 */
  readonly size: number;
};

/** 构造缓存键：clipId + 更新时间（空值统一为空段）。 */
export function detailCacheKey(clipId: string, updatedAt?: number | string | null): string {
  return `${clipId}:${updatedAt ?? ""}`;
}

/** 创建指定容量的详情 LRU 缓存。 */
export function createDetailCache<T>(capacity = 32): DetailCache<T> {
  const max = Math.max(1, Math.floor(capacity));
  const store = new Map<string, T>();
  const prefix = (clipId: string) => `${clipId}:`;

  return {
    get(clipId, updatedAt) {
      const key = detailCacheKey(clipId, updatedAt);
      const hit = store.get(key);
      if (hit === undefined) return null;
      // 命中后删除再插入，把该键移到队尾（最近使用）。
      store.delete(key);
      store.set(key, hit);
      return hit;
    },
    set(clipId, updatedAt, value) {
      const key = detailCacheKey(clipId, updatedAt);
      store.delete(key);
      store.set(key, value);
      while (store.size > max) {
        const oldest = store.keys().next().value;
        if (oldest === undefined) break;
        store.delete(oldest);
      }
    },
    invalidate(clipId) {
      const head = prefix(clipId);
      for (const key of Array.from(store.keys())) {
        if (key.startsWith(head)) store.delete(key);
      }
    },
    clear() {
      store.clear();
    },
    get size() {
      return store.size;
    },
  };
}

/** 全局默认详情缓存单例（容量 32）。 */
export const detailCache = createDetailCache<ClipItem>(32);
