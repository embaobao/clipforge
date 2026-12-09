// 垃圾箱/删除域（S5 从 App.tsx 迁出）：软删、恢复、硬删、清空垃圾箱。
import { invoke } from "@tauri-apps/api/core";
import { toast } from "sonner";
import type { TranslationKey } from "../i18n";
import type { ClipItem } from "./clip-model";
import { invalidateViewClipCache } from "./use-clip-cache-invalidation";
import { logAppError } from "./panel-shared";

export function useClipTrash(options: {
  clips: ClipItem[];
  filteredClips: ClipItem[];
  selectedId: string | null;
  clipsRef: { current: ClipItem[] };
  setClips: React.Dispatch<React.SetStateAction<ClipItem[]>>;
  setSelectedId: React.Dispatch<React.SetStateAction<string | null>>;
  setSelectedIds: React.Dispatch<React.SetStateAction<Set<string>>>;
  setMultiSelectMode: React.Dispatch<React.SetStateAction<boolean>>;
  setNativeStatus: (status: string) => void;
  tr: (key: TranslationKey, params?: Record<string, string | number>) => string;
  formatNativeError: (error: unknown) => string;
}) {
  const {
    clips,
    filteredClips,
    selectedId,
    clipsRef,
    setClips,
    setSelectedId,
    setSelectedIds,
    setMultiSelectMode,
    setNativeStatus,
    tr,
    formatNativeError,
  } = options;

  async function deleteClips(ids: string[]) {
    const now = Date.now();
    // 收藏条目永久受保护：前端预过滤并提示，后端同样做 favorite = 0 强约束。
    const protectedFavIds = new Set(clips.filter((item) => item.favorite && ids.includes(item.id)).map((item) => item.id));
    const deletableIds = ids.filter((id) => !protectedFavIds.has(id));
    if (protectedFavIds.size > 0 && deletableIds.length === 0) {
      toast.info(tr("main.toast.favoriteProtected"));
      return;
    }
    // 删除后锚定到「被删项当前位置的下一项」；若已是最后一项则锚定上一项；都没有则不锚定。
    const deleteIndex = filteredClips.findIndex((item) => deletableIds.includes(item.id));
    const remaining = filteredClips.filter((item) => !deletableIds.includes(item.id));
    const nextSelectedId =
      deleteIndex >= 0 && remaining.length > 0
        ? (remaining[Math.min(deleteIndex, remaining.length - 1)]?.id ?? null)
        : null;
    const shouldReselect = selectedId != null && deletableIds.includes(selectedId);
    let actualDeletedIds = deletableIds;
    try {
      const payload = await invoke<{ deletedIds?: string[] }>("soft_delete_clip_records", { ids: deletableIds });
      if (Array.isArray(payload?.deletedIds)) actualDeletedIds = payload.deletedIds;
      if (actualDeletedIds.length > 0) {
        setNativeStatus(tr("main.status.movedToTrash", { count: actualDeletedIds.length }));
        toast.success(tr("main.toast.deletedCount", { count: actualDeletedIds.length }));
      }
      if (protectedFavIds.size > 0 || actualDeletedIds.length < deletableIds.length) {
        toast.info(tr("main.toast.favoriteProtected"));
      }
    } catch (error) {
      logAppError("warn", "Soft delete failed", String(error));
      setNativeStatus(formatNativeError(error));
      return;
    }
    if (!actualDeletedIds.length) return;
    invalidateViewClipCache();
    setClips((current) => {
      const next = current.map((item) => (actualDeletedIds.includes(item.id) ? { ...item, deletedAt: now } : item));
      clipsRef.current = next;
      return next;
    });
    setSelectedIds(new Set());
    setMultiSelectMode(false);
    if (shouldReselect) setSelectedId(nextSelectedId);
  }

  async function restoreClips(ids: string[]) {
    try {
      await invoke("restore_clip_records", { ids });
      setNativeStatus(tr("main.status.restoredCount", { count: ids.length }));
    } catch (error) {
      logAppError("warn", "Restore failed", String(error));
      setNativeStatus(formatNativeError(error));
      return;
    }
    invalidateViewClipCache();
    setClips((current) => {
      const next = current.map((item) =>
        ids.includes(item.id) ? { ...item, deletedAt: null, bucket: "history" as const } : item,
      );
      clipsRef.current = next;
      return next;
    });
    setSelectedIds(new Set());
    setMultiSelectMode(false);
  }

  async function hardDeleteClips(ids: string[]) {
    const protectedFavIds = new Set(clips.filter((item) => item.favorite && ids.includes(item.id)).map((item) => item.id));
    const deletableIds = ids.filter((id) => !protectedFavIds.has(id));
    if (protectedFavIds.size > 0 && deletableIds.length === 0) {
      toast.info(tr("main.toast.favoriteProtected"));
      return;
    }
    const deleteIndex = filteredClips.findIndex((item) => deletableIds.includes(item.id));
    const remaining = filteredClips.filter((item) => !deletableIds.includes(item.id));
    const nextSelectedId =
      deleteIndex >= 0 && remaining.length > 0
        ? (remaining[Math.min(deleteIndex, remaining.length - 1)]?.id ?? null)
        : null;
    const shouldReselect = selectedId != null && deletableIds.includes(selectedId);
    let actualDeletedIds = deletableIds;
    try {
      const payload = await invoke<{ hardDeletedIds?: string[] }>("hard_delete_clip_records", { ids: deletableIds });
      if (Array.isArray(payload?.hardDeletedIds)) actualDeletedIds = payload.hardDeletedIds;
      if (actualDeletedIds.length > 0) {
        setNativeStatus(tr("main.status.hardDeletedCount", { count: actualDeletedIds.length }));
      }
      if (protectedFavIds.size > 0 || actualDeletedIds.length < deletableIds.length) {
        toast.info(tr("main.toast.favoriteProtected"));
      }
    } catch (error) {
      logAppError("warn", "Hard delete failed", String(error));
      setNativeStatus(formatNativeError(error));
      return;
    }
    if (!actualDeletedIds.length) return;
    invalidateViewClipCache();
    setClips((current) => {
      const next = current.filter((item) => !actualDeletedIds.includes(item.id));
      clipsRef.current = next;
      return next;
    });
    setSelectedIds(new Set());
    setMultiSelectMode(false);
    if (shouldReselect) setSelectedId(nextSelectedId);
  }

  async function emptyTrash() {
    const trashIds = clips.filter((item) => item.deletedAt).map((item) => item.id);
    if (!trashIds.length) {
      setNativeStatus(tr("main.status.trashEmpty"));
      return;
    }
    if (!window.confirm(tr("main.confirm.emptyTrash", { count: trashIds.length }))) {
      return;
    }
    await hardDeleteClips(trashIds);
  }

  return { deleteClips, restoreClips, hardDeleteClips, emptyTrash };
}
