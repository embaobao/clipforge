/** 详情工作区状态模型：集中三态草稿、图片预览、切条/切态动画方向、派生标签/链接与防抖定时器。
 *  从 ClipDetailWorkspace.tsx 抽出以压低主文件行数；对外仍只暴露状态与稳定回调，不碰写回命令。 */
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { ClipItem } from "../../../App";
import { PROMPT_OPTIMIZER_DRAFT_SRC } from "../PromptOptimizerBar";
import {
  appendWorkspacePanelLog,
  droppedLinkLogKeys,
  getApplicationContextSummary,
  getClipRenderDiagnostics,
  getDetailModeLabel,
  getDetailSourceAddress,
  getImageOpenPath,
  normalizeDetailTags,
  safeHttpUrls,
  type DetailQuickAction,
  type WorkspaceTr,
} from "../workspace-detail-shared";
import type { PluginQueueTask } from "./plugin-zone";
import {
  buildSuggestedTags,
  getDetailSourcePath,
  hasRichRepresentation,
  isEditableClip,
  type DetailDraft,
  type DetailMode,
} from "./detail-state";
import { resolveDetailRenderer, type DetailRendererEntry } from "./renderer-registry";

/** 模型入参：当前条目（可能为摘要/空）、原始链接、翻译函数与快捷动作。 */
export type UseDetailWorkspaceStateOptions = {
  clip: ClipItem | null;
  links: string[];
  tr: WorkspaceTr;
  quickActions: DetailQuickAction[];
};

/** 详情工作区状态模型返回值。 */
export type DetailWorkspaceStateModel = {
  mode: DetailMode;
  setMode: (mode: DetailMode) => void;
  draftContent: string;
  setDraftContent: (value: string) => void;
  draftTags: string[];
  setDraftTags: (tags: string[]) => void;
  editError: string;
  setEditError: (value: string) => void;
  isSaving: boolean;
  setIsSaving: (saving: boolean) => void;
  imagePreviewOpen: boolean;
  imageActualSize: boolean;
  setImageActualSize: React.Dispatch<React.SetStateAction<boolean>>;
  editorSessionId: string;
  draftVersion: number;
  setDraftVersion: React.Dispatch<React.SetStateAction<number>>;
  captureOpen: boolean;
  setCaptureOpen: (open: boolean) => void;
  copyFeedback: boolean;
  setCopyFeedback: (value: boolean) => void;
  pathCopied: boolean;
  setPathCopied: (value: boolean) => void;
  draft: DetailDraft | null;
  setDraft: (draft: DetailDraft | null) => void;
  pluginQueue: PluginQueueTask[];
  switchInfo: { kind: "clip" | "state"; dir: "" | "prev" | "next" };
  lastNavRef: React.MutableRefObject<"prev" | "next">;
  modeLabel: string;
  sourceAddress: string;
  applicationContextSummary: string | null;
  imageOpenPath: string;
  imageUrl: string | null;
  sourcePath: string;
  renderer: DetailRendererEntry | null;
  canEdit: boolean;
  canCopyRich: boolean;
  suggestedTags: string[];
  safeLinks: Array<{ href: string; label: string }>;
  menuActions: DetailQuickAction[];
  hasDraftChanges: boolean;
  handlePromptOptimizerDraft: (content: string) => void;
  handleQueueChange: (next: PluginQueueTask[]) => void;
  handleDraftChange: (value: string) => void;
  openImagePreview: () => void;
  closeImagePreview: () => void;
};

export function useDetailWorkspaceState({
  clip,
  links,
  tr,
  quickActions,
}: UseDetailWorkspaceStateOptions): DetailWorkspaceStateModel {
  const [mode, setModeState] = useState<DetailMode>("view");
  const [draftContent, setDraftContent] = useState("");
  const [draftTags, setDraftTags] = useState<string[]>([]);
  const [editError, setEditError] = useState("");
  const [isSaving, setIsSaving] = useState(false);
  const [imagePreviewOpen, setImagePreviewOpen] = useState(false);
  const [imageActualSize, setImageActualSize] = useState(false);
  const [editorSessionId, setEditorSessionId] = useState("");
  const [draftVersion, setDraftVersion] = useState(1);
  const [captureOpen, setCaptureOpen] = useState(false);
  const [copyFeedback, setCopyFeedback] = useState(false);
  const [pathCopied, setPathCopied] = useState(false);
  const [draft, setDraft] = useState<DetailDraft | null>(null);
  const [pluginQueue, setPluginQueue] = useState<PluginQueueTask[]>([]);
  // 切条方向/类型用状态派生，避免 render 期直接改 ref 触发并发渲染隐患。
  const [switchInfo, setSwitchInfo] = useState<{ kind: "clip" | "state"; dir: "" | "prev" | "next" }>({
    kind: "state",
    dir: "",
  });
  const lastNavRef = useRef<"prev" | "next">("next");
  const lastClipIdRef = useRef(clip?.id);

  useEffect(() => {
    if (!clip?.id) return;
    const changedClip = lastClipIdRef.current !== clip.id;
    lastClipIdRef.current = clip.id;
    const next = changedClip
      ? { kind: "clip" as const, dir: lastNavRef.current }
      : { kind: "state" as const, dir: "" as const };
    setSwitchInfo((current) => (current.kind === next.kind && current.dir === next.dir ? current : next));
  }, [clip?.id, mode]);

  // 仅切换条目时重置，后台刷新同一条目不能丢弃编辑草稿。
  useEffect(() => {
    setDraftContent(clip?.content ?? "");
    setDraftTags(normalizeDetailTags(clip?.tags ?? []));
    setEditorSessionId(clip ? `editor_${clip.id}_${Date.now().toString(36)}` : "");
    setDraftVersion(1);
    setModeState("view");
    setDraft(null);
    setEditError("");
    setIsSaving(false);
    setImagePreviewOpen(false);
    setImageActualSize(false);
    setCaptureOpen(false);
  }, [clip?.id]);

  const setMode = useCallback((next: DetailMode) => setModeState(next), []);
  const handlePromptOptimizerDraft = useCallback((content: string) => {
    setDraft({ content, srcId: PROMPT_OPTIMIZER_DRAFT_SRC, ts: Date.now() });
    setDraftContent(content);
    setModeState("diff");
  }, []);
  const handleQueueChange = useCallback((next: PluginQueueTask[]) => setPluginQueue(next), []);
  const handleDraftChange = useCallback((value: string) => {
    setDraftContent(value);
    setEditError((current) => (current ? "" : current));
  }, []);
  const openImagePreview = useCallback(() => setImagePreviewOpen(true), []);
  const closeImagePreview = useCallback(() => setImagePreviewOpen(false), []);

  const modeLabel = useMemo(() => (clip ? getDetailModeLabel(clip, tr) : ""), [clip, tr]);
  const sourceAddress = useMemo(() => (clip ? getDetailSourceAddress(clip) : ""), [clip]);
  const applicationContextSummary = useMemo(() => (clip ? getApplicationContextSummary(clip) : ""), [clip]);
  const imageOpenPath = useMemo(() => (clip ? getImageOpenPath(clip) : ""), [clip]);
  const imageUrl = useMemo(
    () =>
      clip?.analysis.attachment?.isImage && clip.analysis.attachment.targetType === "url"
        ? clip.analysis.attachment.target
        : null,
    [clip],
  );
  const sourcePath = useMemo(() => (clip && mode === "view" ? getDetailSourcePath(clip) : ""), [clip, mode]);
  const renderer = useMemo(() => (clip ? resolveDetailRenderer(clip) : null), [clip]);
  const canEdit = clip ? isEditableClip(clip) : false;
  const canCopyRich = clip ? hasRichRepresentation(clip) : false;
  const suggestedTags = useMemo(
    () => (clip ? buildSuggestedTags(clip, draftContent, draftTags) : []),
    [clip, draftContent, draftTags],
  );
  const safeLinks = useMemo(() => safeHttpUrls(links), [links]);
  const menuActions = useMemo(
    () => quickActions.filter((action) => action.id !== "open-target" && action.id !== "copy"),
    [quickActions],
  );
  const hasDraftChanges =
    draftContent !== (clip?.content ?? "") ||
    normalizeDetailTags(draftTags).join("\n").toLowerCase() !==
      normalizeDetailTags(clip?.tags ?? []).join("\n").toLowerCase();

  const droppedLinkCount = links.length - safeLinks.length;
  const droppedLinkLogKey = clip ? `${clip.id}:${links.length}:${safeLinks.length}` : "";
  useEffect(() => {
    if (!clip || droppedLinkCount <= 0 || droppedLinkLogKeys.has(droppedLinkLogKey)) return;
    droppedLinkLogKeys.add(droppedLinkLogKey);
    appendWorkspacePanelLog(
      "warn",
      "clip-detail-links-dropped",
      getClipRenderDiagnostics(clip, {
        rawLinkCount: links.length,
        safeLinkCount: safeLinks.length,
        droppedLinkCount,
      }),
    );
  }, [clip, links.length, safeLinks.length, droppedLinkCount, droppedLinkLogKey]);

  return {
    mode,
    setMode,
    draftContent,
    setDraftContent,
    draftTags,
    setDraftTags,
    editError,
    setEditError,
    isSaving,
    setIsSaving,
    imagePreviewOpen,
    imageActualSize,
    setImageActualSize,
    editorSessionId,
    draftVersion,
    setDraftVersion,
    captureOpen,
    setCaptureOpen,
    copyFeedback,
    setCopyFeedback,
    pathCopied,
    setPathCopied,
    draft,
    setDraft,
    pluginQueue,
    switchInfo,
    lastNavRef,
    modeLabel,
    sourceAddress,
    applicationContextSummary,
    imageOpenPath,
    imageUrl,
    sourcePath,
    renderer,
    canEdit,
    canCopyRich,
    suggestedTags,
    safeLinks,
    menuActions,
    hasDraftChanges,
    handlePromptOptimizerDraft,
    handleQueueChange,
    handleDraftChange,
    openImagePreview,
    closeImagePreview,
  };
}
