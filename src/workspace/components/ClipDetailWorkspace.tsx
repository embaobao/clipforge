import type { ClipItem } from "../../App";
import { useCallback } from "react";
import { formatCommandError } from "../../i18n";
import type { ClipDetailWorkspaceProps } from "./detail/clip-detail-workspace-props";
import { DetailActionBar } from "./detail/detail-action-bar";
import { CaptureOverlay } from "./detail/capture-overlay";
import { DetailContentBody } from "./detail/detail-content-body";
import { DetailContextBar } from "./detail/detail-context-bar";
import { DetailLayoutShell } from "./detail/detail-layout-shell";
import { DetailLinkList } from "./detail/detail-link-list";
import { DetailTopBar } from "./detail/detail-top-bar";
import { buildLeaveGuardSnapshot, hasUnsavedDetailWork, resolveLeaveGuard } from "./detail/detail-leave-guard";
import type { DetailMode } from "./detail/detail-state";
import { sameTags } from "./detail/tag-only-save";
import { buildManualProvenance, parseTagProvenance } from "./detail/tag-provenance";
import { useBrowseTagEdit } from "./detail/use-browse-tag-edit";
import { useDetailKeyboard } from "./detail/use-detail-keyboard";
import { useDetailWorkspaceState } from "./detail/use-detail-workspace-state";
import { WorkspaceCrumb } from "./WorkspaceCrumb";
import { normalizeDetailTags } from "./workspace-detail-shared";

/** 详情页外壳（提案 detail-page-information-architecture v8 定稿）：
 *  五区编排（crumb / 路径行 / meta 单行 / 内容三态 / 底部动作区）+ 三态状态机（浏览/编辑/diff）。
 *  S2 拆出内容主体/布局外壳/顶栏/上下文栏与状态模型；AI 入口收敛在 tags 行右侧插件区。 */
export function ClipDetailWorkspace(props: ClipDetailWorkspaceProps) {
  const { clip, tr, onBack } = props;
  if (!clip) {
    return (
      <section className="h-full overflow-auto bg-transparent" data-surface="workspace">
        <WorkspaceCrumb title={tr("main.detail.title")} onBack={onBack} tr={tr} />
        <div className="flex h-full items-center justify-center p-8 text-center text-[13px] text-muted-foreground">{tr("main.detail.missing")}</div>
      </section>
    );
  }
  return <DetailWorkspaceBody {...props} clip={clip} />;
}

/** 非空条目的详情工作区主体（hooks 无条件调用，避免条件 return 破坏 hook 顺序）。 */
function DetailWorkspaceBody({
  clip,
  filePathStatuses,
  links,
  tr,
  onBack,
  onCopy,
  onCopyPlain,
  onCopyText,
  onOcrExtract,
  onOpen,
  onOpenPath,
  onPasteText,
  onPrevious,
  onNext,
  onSearchTag,
  onUpdateContent,
  onUpdateTags,
  onApplyTags,
  quickActions = [],
  agentProviders = [],
  detailLoading = false,
  detailError = null,
  onRetryDetail,
}: ClipDetailWorkspaceProps & { clip: ClipItem }) {
  const model = useDetailWorkspaceState({ clip, links, tr, quickActions });
  const {
    mode, setMode, draftContent, setDraftContent, draftTags, setDraftTags, editError, setEditError,
    isSaving, setIsSaving, imagePreviewOpen, imageActualSize, setImageActualSize, editorSessionId,
    draftVersion, setDraftVersion, captureOpen, setCaptureOpen, copyFeedback, setCopyFeedback,
    pathCopied, setPathCopied, draft, setDraft, pluginQueue, switchInfo, lastNavRef, modeLabel,
    sourceAddress, applicationContextSummary, imageOpenPath, imageUrl, sourcePath, renderer, canEdit,
    canCopyRich, suggestedTags, safeLinks, menuActions, hasDraftChanges, handlePromptOptimizerDraft,
    handleQueueChange, handleDraftChange, openImagePreview, closeImagePreview,
  } = model;
  const translateTagError = useCallback((error: unknown) => formatCommandError(tr, error), [tr]);
  const browseTagEdit = useBrowseTagEdit(onUpdateTags, translateTagError, clip?.id ?? "");
  // 统一离开保护快照（提案 §13）：正文/标签/Agent 草稿与浏览标签写回汇总到一处决策，返回、上下条、Escape 共用。
  const leaveSnapshot = buildLeaveGuardSnapshot({
    mode, isSaving, hasDraftChanges, hasAgentDraft: Boolean(draft),
    browseTagSaving: browseTagEdit.saving, pendingTagInput: browseTagEdit.input.text,
  });
  // 硬拒绝（保存/写回中）不弹窗；有草稿才弹确认，避免 view 态静默丢弃浏览标签编辑。
  const confirmDiscardDraft = () => resolveLeaveGuard(leaveSnapshot, () => window.confirm(tr("main.detail.confirmDiscard")));
  // view 态 Escape 的离开请求：与 crumb 返回按钮走同一套保护。
  const requestLeave = () => { if (confirmDiscardDraft()) onBack(); };
  const goPrevious = () => { if (!confirmDiscardDraft()) return; lastNavRef.current = "prev"; onPrevious?.(); };
  const goNext = () => { if (!confirmDiscardDraft()) return; lastNavRef.current = "next"; onNext?.(); };
  const switchMode = (next: DetailMode) => setMode(next);
  const enterEdit = () => {
    setDraftContent(clip.content);
    setDraftTags(normalizeDetailTags(clip.tags));
    setEditError("");
    switchMode("edit");
  };
  const handleExitEdit = () => {
    if (isSaving) return;
    if (mode === "diff") {
      if (!confirmDiscardDraft()) return;
      setDraft(null);
      setMode("view");
      return;
    }
    if (!confirmDiscardDraft()) return;
    setDraftContent(clip.content);
    setDraftTags(normalizeDetailTags(clip.tags));
    setEditError("");
    setMode("view");
  };
  const saveDraftContent = async (override?: { content: string; tags?: string[] }) => {
    const nextContent = override?.content ?? draftContent;
    const nextTags = normalizeDetailTags(override?.tags ?? draftTags);
    const contentChanged = nextContent !== clip.content;
    const tagsChanged = !sameTags(nextTags, clip.tags);
    if (!nextContent.trim()) {
      setEditError(tr("main.detail.emptyContent"));
      return;
    }
    if (!contentChanged && !tagsChanged) {
      setMode("view");
      setDraft(null);
      return;
    }
    setIsSaving(true);
    setEditError("");
    try {
      if (!contentChanged && tagsChanged) {
        // 仅标签变更（提案 §24）：走标签独立写回，不带 content，Rust 侧不重建正文与 representations。
        // provenance 增量合并由写回侧统一处理，保留 heuristic / ai / plugin 既有来源。
        await onUpdateTags(clip, nextTags);
      } else {
        // 正文变更 = 权威整组替换：tags_provenance 对最终 tags 重组，全部标 manual（§5.3）。
        const nextProvenance = buildManualProvenance(parseTagProvenance(clip), nextTags);
        await onUpdateContent(clip, nextContent, nextTags, {
          sessionId: editorSessionId || `editor_${clip.id}`,
          draftVersion,
          tagsProvenance: nextProvenance,
        });
      }
      setDraftContent(nextContent);
      setDraftTags(nextTags);
      setDraftVersion((current) => current + 1);
      setDraft(null);
      setMode("view");
    } catch (error) {
      setEditError(tr("main.detail.saveFailed", { error: formatCommandError(tr, error) }));
    } finally {
      setIsSaving(false);
    }
  };
  const handleCopyPath = (path: string) => {
    onCopyText(path, `detail:copy-source-path:${clip.id}`, {
      businessChain: "workspace-router -> detail-route -> path-row -> copy",
      clipId: clip.id,
      sourcePath: path,
    });
    setPathCopied(true);
    window.setTimeout(() => setPathCopied(false), 900);
  };
  const handleCopyPlain = () => {
    onCopyPlain(clip);
    setCopyFeedback(true);
    window.setTimeout(() => setCopyFeedback(false), 600);
  };
  const saveCurrent = () =>
    void (mode === "diff" && draft ? saveDraftContent({ content: draft.content }) : saveDraftContent());
  useDetailKeyboard({
    mode, canEdit, hasPath: Boolean(sourcePath), overlayOpen: captureOpen,
    onEnterEdit: enterEdit, onSave: saveCurrent, onExit: handleExitEdit,
    onCopyPath: () => handleCopyPath(sourcePath), onRequestLeave: requestLeave,
    hasUnsavedWork: hasUnsavedDetailWork(leaveSnapshot), onPrevious: goPrevious, onNext: goNext,
  });
  if (!renderer) return null;

  const sectionClass = "relative flex h-full flex-col overflow-hidden bg-transparent";
  const topBar = (
    <DetailTopBar
      canNext={Boolean(onNext)} canPrevious={Boolean(onPrevious)} clip={clip} navDisabled={isSaving}
      hasImageActions={clip.payloadKind === "image"} imageActualSize={imageActualSize} imageOpenPath={imageOpenPath}
      menuActions={menuActions} onBack={() => { if (confirmDiscardDraft()) onBack(); }} onCopyText={onCopyText}
      onNext={goNext} onOcrExtract={onOcrExtract} onOpen={onOpen} onOpenImagePreview={openImagePreview}
      onOpenPath={onOpenPath} onPrevious={goPrevious} onToggleImageActualSize={() => setImageActualSize((current) => !current)}
      subtitle={modeLabel} title={tr("main.detail.title")} tr={tr}
    />
  );
  const contextBar = (
    <DetailContextBar
      agentProviders={agentProviders} browseTagEdit={browseTagEdit} clip={clip} detailError={detailError}
      detailLoading={detailLoading} draftTags={draftTags} mode={mode} onApplyTags={onApplyTags}
      onCopyPath={handleCopyPath} onOpenCaptureDialog={() => setCaptureOpen(true)} onPromptOptimizerDraft={handlePromptOptimizerDraft}
      onQueueChange={handleQueueChange} onRetryDetail={onRetryDetail} onSearchTag={onSearchTag} onTagsChange={setDraftTags}
      pluginQueue={pluginQueue} sourcePath={sourcePath} suggestedTags={suggestedTags} tr={tr}
    />
  );
  const bottomBar = (
    <DetailActionBar
      canCopyRich={canCopyRich} canEdit={canEdit} copyFeedback={copyFeedback} hasPath={Boolean(sourcePath)}
      isSaving={isSaving} mode={mode} onCopy={handleCopyPlain} onCopyPath={() => handleCopyPath(sourcePath)}
      onCopyRich={() => onCopy(clip)} onEdit={enterEdit} onExit={handleExitEdit}
      onPaste={() => onPasteText(clip.plainText || clip.content, "detail-action:paste", {
        businessChain: "workspace-router -> detail-route -> action-bar -> paste", clipId: clip.id,
      })}
      onSave={saveCurrent} pathCopied={pathCopied} tr={tr}
    />
  );
  return (
    <section className={sectionClass} data-surface="workspace">
      <DetailLayoutShell
        bottomBar={bottomBar} clipId={clip.id} contextBar={contextBar} mode={mode} switchDir={switchInfo.dir}
        switchKind={switchInfo.kind} topBar={topBar}
        onDoubleClick={() => { if (mode === "view" && canEdit) enterEdit(); }}
      >
        <DetailContentBody
          clip={clip} draft={draft} draftContent={draftContent} editError={editError} filePathStatuses={filePathStatuses}
          imageActualSize={imageActualSize} imagePreviewOpen={imagePreviewOpen} imageUrl={imageUrl} isSaving={isSaving}
          links={links} mode={mode} onCancelEdit={handleExitEdit} onCloseImagePreview={closeImagePreview}
          onCopy={onCopy} onCopyText={onCopyText} onDraftChange={handleDraftChange} onOpen={onOpen}
          onOpenImagePreview={openImagePreview} onOpenPath={onOpenPath} onPasteText={onPasteText}
          onSave={() => void saveDraftContent()} rendererComponent={renderer.component} tr={tr}
        />
        {mode === "view" ? <DetailLinkList links={safeLinks} tr={tr} /> : null}
      </DetailLayoutShell>
      {captureOpen ? (
        <CaptureOverlay
          applicationContextSummary={applicationContextSummary} clip={clip} onClose={() => setCaptureOpen(false)}
          onCopyText={onCopyText} sourceAddress={sourceAddress} tr={tr}
        />
      ) : null}
    </section>
  );
}
