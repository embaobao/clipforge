/** 独立详情宽窗根组件（S4）：按 `detail` 窗口载荷以 clipId 水合单条完整条目，复用 ClipDetailWorkspace；
 *  左侧挂可收起的上下文列表（⌘\ 或按钮切换，不回主面板）；保存后 emit detail:clip-updated 通知主面板同步。
 *  关闭（⌘W / 原生关闭 / 顶栏关闭）与切条统一走 ClipDetailWorkspace 的离开保护，有未保存草稿先确认。 */
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { emit, listen } from "@tauri-apps/api/event";
import { invoke } from "@tauri-apps/api/core";
import { openPath, openUrl } from "@tauri-apps/plugin-opener";
import { PanelLeftClose, PanelLeftOpen, Sparkles } from "lucide-react";
import { toast } from "sonner";
import type { AppSettings, ClipItem } from "../App";
import { extractUrls, normalizeClip, normalizeTagList, type ClipPayloadKind } from "../clipboard/clip-model";
import { defaultSettings, mergeSettings } from "../clipboard/panel-settings";
import { getCurrentWindowSafe, logAppError } from "../clipboard/panel-shared";
import { updateClipTagsOnly } from "../clipboard/tag-only-writeback";
import { ocrExtractAndCopy } from "../clipboard/use-ocr-extract";
import { isCaptureClipPayload, type CaptureClipPayload } from "../clipboard/use-clipboard-list";
import { resolveAppLocale, setDocumentLocale, t, type TranslationKey } from "../i18n";
import { pasteClipboard, writeClipboard, type PasteMode } from "../services/clipboard";
import { ClipDetailWorkspace } from "./components/ClipDetailWorkspace";
import type { ClipDetailWorkspaceProps } from "./components/detail/clip-detail-workspace-props";
import { detailCache } from "./components/detail/detail-cache";
import { PromptOptimizerPanel } from "./components/detail/prompt-optimizer-panel";
import type { PromptOptimizerFavoritePayload } from "./components/detail/prompt-optimizer-logic";
import { isEditableTarget } from "./components/detail/detail-state";
import { mergeAiProvenance, parseTagProvenance } from "./components/detail/tag-provenance";
import { invalidateDetailClip } from "./components/detail/use-detail-clip";
import { getPayloadKindLabel, toDetailAgentProviders } from "./components/workspace-detail-shared";

/** 上下文列表条目：与 Rust `DetailWindowContextItem` 的 camelCase 载荷一致（只有摘要，不含正文）。 */
type DetailWindowContextItem = { id: string; title: string; payloadKind: string };
/** 打开载荷：与 Rust `DetailWindowPayload` 一致。 */
type DetailWindowPayload = { clipId: string; contextItems: DetailWindowContextItem[]; openOptimizer: boolean | null };
/** 上下文列表展示上限（Rust 侧同值截断，这里只保证渲染契约）。 */
const CONTEXT_MAX_ITEMS = 20;
/** 与详情顶栏工具按钮同款的小图标按钮样式。 */
const toolButtonClass =
  "relative inline-flex h-7 w-7 shrink-0 items-center justify-center rounded-md text-muted-foreground transition-[color,background-color,transform] hover:bg-black/[0.05] hover:text-foreground active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 dark:hover:bg-white/[0.08]";

/** 保存后清掉本窗详情缓存并广播 detail:clip-updated：主面板据此同步列表与其 detailCache。 */
function notifyClipUpdated(id: string) {
  invalidateDetailClip(id);
  void emit("detail:clip-updated", { id }).catch((error: unknown) => logAppError("warn", "detail-window: notify clip updated failed", String(error)));
}
/** 命令失败统一落 app log（原始错误不进界面）。 */
function reportFailure(message: string) {
  return (error: unknown) => logAppError("warn", message, String(error));
}

export function DetailWindowApp() {
  const [settings, setSettings] = useState<AppSettings>(defaultSettings);
  const settingsRef = useRef(settings);
  settingsRef.current = settings;
  const locale = resolveAppLocale(settings.language);
  const tr = useCallback((key: TranslationKey, params?: Record<string, string | number>) => t(locale, key, params), [locale]);
  const contextLabel = locale === "zh-CN" ? "上下文" : "Context";
  const closeLabel = tr("main.detail.close");
  // 本窗条目列表只含当前条目：updateClipTagsOnly「按 id map 替换」的契约原样复用。
  const [clips, setClips] = useState<ClipItem[]>([]);
  const clipsRef = useRef(clips);
  clipsRef.current = clips;
  const clip = clips[0] ?? null;
  const clipKey = clip ? `${clip.id}:${clip.updatedAt}` : "";
  const [clipId, setClipId] = useState<string | null>(null);
  const clipIdRef = useRef(clipId);
  clipIdRef.current = clipId;
  const [loadingId, setLoadingId] = useState<string | null>(null);
  const [contextItems, setContextItems] = useState<DetailWindowContextItem[]>([]);
  const [sidebarOpen, setSidebarOpen] = useState(true);
  const [optimizerRequested, setOptimizerRequested] = useState(false);
  const [optimizerOpen, setOptimizerOpen] = useState(false);
  const [bootstrapped, setBootstrapped] = useState(false);
  const rootRef = useRef<HTMLDivElement>(null);
  const pendingLeaveRef = useRef<(() => void) | null>(null);
  const closingRef = useRef(false);
  // 读取用户设置（语言 / Agent provider），失败沿用默认值。
  useEffect(() => {
    invoke<{ settings: Partial<AppSettings> } | null>("read_user_settings").then((payload) => setSettings(mergeSettings(payload?.settings))).catch(reportFailure("detail-window: read settings failed"));
  }, []);
  useEffect(() => { setDocumentLocale(locale); }, [locale]);
  // 深色模式跟随系统：原生标题栏随系统外观变化，内容区必须同步切 .dark。
  useEffect(() => {
    const query = window.matchMedia("(prefers-color-scheme: dark)");
    const apply = () => document.documentElement.classList.toggle("dark", query.matches);
    apply();
    query.addEventListener("change", apply);
    return () => query.removeEventListener("change", apply);
  }, []);
  /** 关闭并销毁窗口；先置标记，放行随后由 Rust close() 再次触发的 CloseRequested。 */
  const closeWindow = useCallback(() => {
    closingRef.current = true;
    void invoke("close_detail_window").catch(reportFailure("detail-window: close failed"));
  }, []);
  /** 经 ClipDetailWorkspace 自带的离开保护执行一次离开动作（关闭 / 切条）。草稿状态私有于该组件，这里借它的
   *  「关闭详情」按钮走同一条保护链：放行时 onBack 消费 pendingLeaveRef，取消或保存中则不执行；工作区未渲染时直接执行。 */
  const requestGuardedLeave = useCallback((action: () => void) => {
    const closeButton = Array.from(rootRef.current?.querySelectorAll<HTMLButtonElement>("button") ?? []).find((button) => button.getAttribute("aria-label") === closeLabel);
    if (!closeButton) { action(); return; }
    pendingLeaveRef.current = action;
    closeButton.click(); // 同步派发：返回时保护链已跑完，可安全清掉 pending
    pendingLeaveRef.current = null;
  }, [closeLabel]);
  // 工作区的「关闭 / 返回」：有被守护的待执行动作就执行它，否则关窗。
  const onBack = useCallback(() => {
    const pending = pendingLeaveRef.current;
    pendingLeaveRef.current = null;
    if (pending) pending(); else closeWindow();
  }, [closeWindow]);
  /** 应用一次打开载荷：上下文立即刷新；首次打开直接切条，其余切条经离开保护（取消则留在当前条目）。 */
  const applyOpenPayload = useCallback((payload: DetailWindowPayload) => {
    setContextItems(payload.contextItems.slice(0, CONTEXT_MAX_ITEMS));
    if (payload.clipId === clipIdRef.current) { if (payload.openOptimizer === true) setOptimizerRequested(true); return; }
    const switchTo = () => { setOptimizerRequested(payload.openOptimizer === true); setClipId(payload.clipId); };
    if (clipIdRef.current === null) switchTo(); else requestGuardedLeave(switchTo);
  }, [requestGuardedLeave]);
  const applyOpenPayloadRef = useRef(applyOpenPayload);
  applyOpenPayloadRef.current = applyOpenPayload;
  // 监听 open-clip / context-updated；先挂监听再读初始载荷，两者之间到达的事件由监听承接（重复应用幂等）。
  useEffect(() => {
    let disposed = false;
    const unlisteners: Array<() => void> = [];
    const keep = (registration: Promise<() => void>) => registration.then((fn) => (disposed ? fn() : unlisteners.push(fn))).catch(reportFailure("detail-window: listen failed"));
    keep(listen<DetailWindowPayload>("detail:open-clip", ({ payload }) => applyOpenPayloadRef.current(payload)));
    keep(listen<DetailWindowContextItem[]>("detail:context-updated", ({ payload }) => setContextItems(payload.slice(0, CONTEXT_MAX_ITEMS))));
    invoke<DetailWindowPayload | null>("get_detail_window_payload")
      .then((payload) => { if (!disposed && payload) applyOpenPayloadRef.current(payload); })
      .catch(reportFailure("detail-window: read payload failed"))
      .finally(() => { if (!disposed) setBootstrapped(true); });
    return () => { disposed = true; unlisteners.forEach((unlisten) => unlisten()); };
  }, []);

  // 按 id 拉取完整条目：切换总是取最新（单行 IPC），避免宽窗里的旧版本覆盖主面板刚写入的内容。
  useEffect(() => {
    if (!clipId || clipsRef.current[0]?.id === clipId) return;
    let cancelled = false;
    setLoadingId(clipId);
    invoke<Partial<ClipItem>>("get_clip_detail", { id: clipId })
      .then((raw) => {
        if (cancelled) return;
        const full = normalizeClip({ ...raw, isSummary: false }, settingsRef.current);
        if (full) detailCache.set(full.id, full.updatedAt, full);
        setClips(full ? [full] : []); setLoadingId(null);
      })
      .catch((error: unknown) => {
        if (cancelled) return;
        reportFailure("detail-window: load clip failed")(error);
        setClips([]); setLoadingId(null);
      });
    return () => { cancelled = true; };
  }, [clipId]);

  // ⌘W 关闭（经离开保护）；⌘\ 收起 / 展开上下文栏（输入目标内让位，不干扰编辑器）。
  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (!(event.metaKey || event.ctrlKey) || event.altKey) return;
      if (!event.shiftKey && event.key.toLowerCase() === "w") { event.preventDefault(); event.stopPropagation(); requestGuardedLeave(closeWindow); }
      else if (event.key === "\\" && !isEditableTarget(event.target)) { event.preventDefault(); event.stopPropagation(); setSidebarOpen((open) => !open); }
    };
    window.addEventListener("keydown", onKeyDown, true);
    return () => window.removeEventListener("keydown", onKeyDown, true);
  }, [requestGuardedLeave, closeWindow]);

  // 原生关闭按钮：先拦下 CloseRequested 走离开保护；放行后 close_detail_window 触发真正的关闭。
  useEffect(() => {
    const appWindow = getCurrentWindowSafe();
    if (!appWindow) return;
    const registration = appWindow.onCloseRequested((event) => {
      if (!closingRef.current) { event.preventDefault(); requestGuardedLeave(closeWindow); }
    });
    registration.catch(reportFailure("detail-window: close-requested listener failed"));
    return () => { void registration.then((unlisten) => unlisten(), () => undefined); };
  }, [requestGuardedLeave, closeWindow]);
  // open_optimizer：直接展开独立提示词优化抽屉（不自动发起 AI 调用），同时支持 ⌘⇧O 切换。
  useEffect(() => {
    if (!optimizerRequested || !clipKey) return;
    setOptimizerOpen(true);
    setOptimizerRequested(false);
  }, [optimizerRequested, clipKey]);
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.shiftKey && event.key.toLowerCase() === "o") {
        event.preventDefault();
        setOptimizerOpen((open) => !open);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);
  useEffect(() => { rootRef.current?.querySelector("[data-detail-context-active]")?.scrollIntoView({ block: "nearest" }); }, [clipId, sidebarOpen]);

  /** 命令回包归一化后同步当前条目与 detailCache（id 不是当前条目则不覆盖展示）。 */
  const applyPayload = (payload: Partial<ClipItem>) => {
    const normalized = normalizeClip(payload, settingsRef.current);
    if (normalized) {
      detailCache.set(normalized.id, normalized.updatedAt, normalized);
      setClips((current) => (current[0]?.id === normalized.id ? [normalized] : current));
    }
    return normalized;
  };
  /** 文本显式入库（写回抑制会拦住复制回采，落条目必须显式 capture）；带上下文时补 OCR 可检索元数据。 */
  const captureTextClip = async (text: string, source: string, context: Record<string, unknown> = {}) => {
    const payload = await invoke<CaptureClipPayload>("capture_clip_record", { content: text, sourceLabel: source, observedAt: Date.now() });
    if (!isCaptureClipPayload(payload)) throw new Error("Invalid capture_clip_record payload");
    const captured = normalizeClip(payload.item, settingsRef.current);
    if (!captured) throw new Error("capture returned an empty item");
    if (!Object.keys(context).length) return captured;
    const metadata = { ...captured.metadata, ...(typeof context.sourceImageId === "string" ? { sourceImageId: context.sourceImageId } : {}), clipforgeContext: { source, ...context } };
    return applyPayload(await invoke<Partial<ClipItem>>("update_clip_record", { input: { id: captured.id, metadata } })) ?? captured;
  };
  /** 复制 / 粘贴任意文本：入库 → 写剪贴板或模拟粘贴；粘贴失败回落复制，复制失败回落浏览器剪贴板。 */
  const sendText = async (text: string, source: string, paste: boolean, context?: Record<string, unknown>) => {
    try {
      const captured = await captureTextClip(text, source, context);
      const write = paste ? pasteClipboard<ClipItem> : writeClipboard<ClipItem>;
      applyPayload(await write({ id: captured.id, pasteMode: "rich", source }));
    } catch (error) {
      reportFailure(paste ? "detail-window: paste text failed" : "detail-window: copy text failed")(error);
      if (paste) { await sendText(text, `${source}:fallback-copy`, false, context); return; }
      await navigator.clipboard.writeText(text).catch(reportFailure("detail-window: clipboard fallback failed"));
    }
    toast.success(tr(paste ? "main.toast.pastedCode" : "main.toast.copied"));
  };
  /** 复制条目（rich / plain）：写剪贴板失败回落浏览器剪贴板，toast 反馈。 */
  const copyClip = async (item: ClipItem, pasteMode: PasteMode = "rich") => {
    try {
      applyPayload(await writeClipboard<ClipItem>({ id: item.id, pasteMode, source: "detail-window" }));
    } catch (error) {
      reportFailure("detail-window: copy clip failed")(error);
      await navigator.clipboard.writeText(item.content).catch(reportFailure("detail-window: clipboard fallback failed"));
    }
    toast.success(tr("main.toast.copied"));
  };
  const openTarget = async (path: string) => { await openPath(path.replace(/^file:\/\//, "")).catch(reportFailure("detail-window: open path failed")); };
  const onOpen = async (item: ClipItem) => {
    const attachment = item.analysis.attachment;
    if (attachment?.targetType === "path") { await openTarget(attachment.target); return; }
    const targetUrl = attachment?.targetType === "url" ? attachment.target : item.analysis.url;
    if (targetUrl) await openUrl(targetUrl).catch(reportFailure("detail-window: open url failed"));
  };
  /** 正文 + 标签整篇保存：与主面板 updateClipContent 同入参（save_editor_draft → update_clip_record）。 */
  const onUpdateContent: ClipDetailWorkspaceProps["onUpdateContent"] = async (item, content, tags, context) => {
    const payload = await invoke<Partial<ClipItem>>("save_editor_draft", { input: { id: item.id, sessionId: context?.sessionId ?? `editor_${item.id}`, draftVersion: context?.draftVersion ?? 1, content, tags: normalizeTagList(tags ?? item.tags), metadata: { source: "detail-compact-editor", payloadKind: item.payloadKind, ...(context?.tagsProvenance ? { tags_provenance: context.tagsProvenance } : {}) } } });
    const updated = applyPayload(payload);
    if (!updated) throw new Error(tr("main.error.emptySavedClip"));
    notifyClipUpdated(item.id);
    return updated;
  };
  const onUpdateTags: ClipDetailWorkspaceProps["onUpdateTags"] = async (item, tags) => {
    const updated = await updateClipTagsOnly(item, tags, { setClips, clipsRef, settingsRef, normalizeClip, setNativeStatus: (status) => { toast.success(status); }, tr }) as ClipItem | undefined;
    if (updated) detailCache.set(updated.id, updated.updatedAt, updated);
    notifyClipUpdated(item.id);
    return updated;
  };
  /** 应用 AI 建议标签：tags + provenance 走 update_clip_record（不带 content，正文不重建）。 */
  const onApplyTags = (id: string, tags: string[]) => {
    const source = clipsRef.current[0];
    const added = tags.filter((tag) => !source?.tags.includes(tag));
    const metadata = { ...source?.metadata, tags_provenance: mergeAiProvenance(source ? parseTagProvenance(source) : {}, added, "pi") };
    invoke<Partial<ClipItem>>("update_clip_record", { input: { id, tags, metadata } }).then((payload) => { applyPayload(payload); notifyClipUpdated(id); }).catch(reportFailure("detail-window: apply tags failed"));
  };
  const selectContext = (id: string) => { if (id !== clipIdRef.current) requestGuardedLeave(() => setClipId(id)); };
  const handleSaveOptimizedFavorite = async (payload: PromptOptimizerFavoritePayload) => {
    const captured = await captureTextClip(payload.content, "prompt.optimizer");
    await invoke<Partial<ClipItem>>("update_clip_record", {
      input: {
        id: captured.id,
        favorite: payload.favorite === 1,
        metadata: { ...captured.metadata, ...payload.metadata },
      },
    });
    notifyClipUpdated(captured.id);
    toast.success(locale === "zh-CN" ? "已另存为新条目并永久收藏" : "Saved as favorite clip");
  };
  const handleReplaceWithOptimized = (optimizedContent: string, presetId: string) => {
    if (!clip) return;
    if (!window.confirm(locale === "zh-CN" ? `确认用「${presetId}」结果替换当前条目正文？` : `Replace clip content with ${presetId} output?`)) return;
    void onUpdateContent(clip, optimizedContent, clip.tags, { sessionId: `optimizer_${clip.id}`, draftVersion: 1 }).then(() => {
      setOptimizerOpen(false);
      toast.success(locale === "zh-CN" ? "已替换当前条目" : "Clip content replaced");
    }).catch(reportFailure("detail-window: replace optimized failed"));
  };
  const contextIndex = contextItems.findIndex((item) => item.id === clipId);
  const links = useMemo(() => (clip ? extractUrls(clip.content) : []), [clip]);
  const agentProviders = useMemo(() => toDetailAgentProviders(settings.agent?.providers ?? settings.agentProviders), [settings]);

  return (
    <div className="flex h-full w-full bg-background text-foreground" ref={rootRef}>
      <aside aria-label={contextLabel} className={`flex shrink-0 flex-col border-r border-black/[0.05] py-2 dark:border-white/[0.07] ${sidebarOpen ? "w-[220px]" : "w-11"}`}>
        <div className={`flex h-8 items-center ${sidebarOpen ? "justify-between px-2" : "justify-center"}`}>
          {sidebarOpen ? <span className="truncate text-[11px] font-medium text-muted-foreground">{contextLabel}</span> : null}
          <button aria-label={contextLabel} className={toolButtonClass} onClick={() => setSidebarOpen((open) => !open)} title={contextLabel} type="button">{sidebarOpen ? <PanelLeftClose size={14} /> : <PanelLeftOpen size={14} />}</button>
        </div>
        {clip ? (
          <div className={`px-1.5 pb-1.5 ${sidebarOpen ? "" : "flex justify-center px-0"}`}>
            <button
              aria-pressed={optimizerOpen}
              className={`inline-flex h-7 items-center justify-center gap-1.5 rounded-md border border-border/60 text-[11.5px] transition-colors ${optimizerOpen ? "bg-accent text-accent-foreground" : "text-muted-foreground hover:bg-black/[0.05] hover:text-foreground dark:hover:bg-white/[0.08]"} ${sidebarOpen ? "w-full px-2" : "w-7"}`}
              data-detail-optimizer-toggle
              onClick={() => setOptimizerOpen((open) => !open)}
              title="优化提示词 (⌘⇧O)"
              type="button"
            >
              <Sparkles size={13} />
              {sidebarOpen ? <span>{locale === "zh-CN" ? "优化提示词" : "Optimize Prompt"}</span> : null}
            </button>
          </div>
        ) : null}
        {sidebarOpen ? (
          <div className="min-h-0 flex-1 overflow-y-auto px-1.5">
            {contextItems.slice(0, CONTEXT_MAX_ITEMS).map((item) => {
              const active = item.id === clipId;
              return (
                <button
                  aria-current={active ? "true" : undefined}
                  className={`mb-0.5 flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-left text-[12px] transition-colors ${active ? "bg-accent text-accent-foreground" : "text-foreground hover:bg-black/[0.05] dark:hover:bg-white/[0.08]"}`}
                  data-detail-context-active={active ? "" : undefined}
                  key={item.id}
                  onClick={() => selectContext(item.id)}
                  title={item.title}
                  type="button"
                >
                  <span className="min-w-0 flex-1 truncate">{item.title}</span>
                  <span className="shrink-0 text-[10px] text-muted-foreground">{getPayloadKindLabel(item.payloadKind as ClipPayloadKind, tr)}</span>
                </button>
              );
            })}
          </div>
        ) : null}
      </aside>
      <main className="flex min-h-0 min-w-0 flex-1 flex-col">
        {bootstrapped ? (
          <ClipDetailWorkspace
            agentProviders={agentProviders}
            clip={clip}
            detailLoading={loadingId === clipId && Boolean(clip)}
            links={links}
            onBack={onBack}
            onApplyTags={onApplyTags}
            onCopy={copyClip}
            onCopyPlain={(item) => copyClip(item, "plain")}
            onCopyText={(text, source, context) => sendText(text, source, false, context)}
            onNext={contextIndex >= 0 && contextIndex < contextItems.length - 1 ? () => setClipId(contextItems[contextIndex + 1].id) : undefined}
            onOpen={onOpen}
            onOpenPath={openTarget}
            onOcrExtract={(item) => { void ocrExtractAndCopy(item, { captureStandardTextClip: captureTextClip, setNativeStatus: () => {}, tr }); }}
            onPasteText={(text, source, context) => sendText(text, source, true, context)}
            onPrevious={contextIndex > 0 ? () => setClipId(contextItems[contextIndex - 1].id) : undefined}
            // 标签搜索是主面板列表的能力：独立宽窗没有列表可过滤，点击标签不跳转。
            onSearchTag={() => {}}
            onUpdateContent={onUpdateContent}
            onUpdateTags={onUpdateTags}
            tr={tr}
          />
        ) : null}
      </main>
      {optimizerOpen && clip ? (
        <aside className="flex w-[360px] shrink-0 flex-col border-l border-black/[0.06] bg-background dark:border-white/[0.08]" data-detail-optimizer-drawer>
          <PromptOptimizerPanel
            clipId={clip.id}
            content={clip.content}
            onClose={() => setOptimizerOpen(false)}
            onCopy={(text) => { void sendText(text, "prompt.optimizer:copy", false); }}
            onReplaceDraft={handleReplaceWithOptimized}
            onSaveAsFavorite={handleSaveOptimizedFavorite}
            payloadKind={clip.payloadKind}
          />
        </aside>
      ) : null}
    </div>
  );
}
