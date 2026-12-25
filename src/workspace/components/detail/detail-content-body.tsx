/** 详情内容主体：浏览/编辑/Diff 三态与 renderer 注册表分发。
 *  从 ClipDetailWorkspace 拆出以满足单文件 ≤500 行规范；浏览态分支 useMemo 稳定，避免无关状态触发重渲染。 */
import { useMemo } from "react";
import type { ClipItem } from "../../../App";
import type { FilePathStatus } from "../../../services/clipboard";
import {
  FileListPreview,
  HtmlPreview,
  ImageFilePreview,
  JsonPreview,
  LinkPreview,
  MarkdownPreview,
  SmartFormatPanel,
  TruncatedPre,
} from "../DetailPreview";
import type { WorkspaceTr } from "../workspace-detail-shared";
import { DraftDiff } from "./draft-diff";
import type { DetailRendererComponent } from "./renderer-registry";
import type { DetailDraft, DetailMode } from "./detail-state";
import { MdEditor } from "./md-editor";

/** 详情内容主体 props：三态切换所需草稿、渲染器与动作回调。 */
export type DetailContentBodyProps = {
  mode: DetailMode;
  clip: ClipItem;
  draft: DetailDraft | null;
  rendererComponent: DetailRendererComponent;
  draftContent: string;
  editError: string;
  isSaving: boolean;
  imageActualSize: boolean;
  imagePreviewOpen: boolean;
  imageUrl: string | null;
  filePathStatuses?: Record<string, FilePathStatus>;
  links: string[];
  tr: WorkspaceTr;
  onDraftChange: (value: string) => void;
  onCancelEdit: () => void;
  onSave: () => void;
  onCopy: (clip: ClipItem) => void;
  onCopyText: (text: string, source: string, context?: Record<string, unknown>) => void;
  onPasteText: (text: string, source: string, context?: Record<string, unknown>) => void;
  onOpen: (clip: ClipItem) => void;
  onOpenPath?: (path: string) => void;
  onOpenImagePreview: () => void;
  onCloseImagePreview: () => void;
};

export function DetailContentBody({
  mode,
  clip,
  draft,
  rendererComponent,
  draftContent,
  editError,
  isSaving,
  imageActualSize,
  imagePreviewOpen,
  imageUrl,
  filePathStatuses,
  links,
  tr,
  onDraftChange,
  onCancelEdit,
  onSave,
  onCopy,
  onCopyText,
  onPasteText,
  onOpen,
  onOpenPath,
  onOpenImagePreview,
  onCloseImagePreview,
}: DetailContentBodyProps) {
  // 浏览态渲染分发：依赖收敛到 view 所需字段，避免编辑草稿/保存态变化导致重算。
  const viewBody = useMemo(() => {
    switch (rendererComponent) {
      case "readonly-image":
        return (
          <ImageFilePreview
            actualSize={imageActualSize}
            clip={clip}
            onClosePreview={onCloseImagePreview}
            onOpenPreview={onOpenImagePreview}
            previewOpen={imagePreviewOpen}
            tr={tr}
          />
        );
      case "file-list":
        return <FileListPreview clip={clip} filePathStatuses={filePathStatuses} tr={tr} onOpenPath={onOpenPath} />;
      case "image-url":
        return <img alt={clip.analysis.title} className="max-h-72 rounded-lg object-contain" src={imageUrl ?? ""} />;
      case "html":
        return <HtmlPreview clip={clip} content={clip.content} onCopy={onCopy} tr={tr} />;
      case "link":
        return <LinkPreview clip={clip} links={links} onOpen={onOpen} tr={tr} />;
      case "json-tree":
        return <JsonPreview clip={clip} content={clip.content} onCopyText={onCopyText} tr={tr} />;
      case "markdown":
        return (
          <div className="space-y-2">
            <MarkdownPreview clip={clip} content={clip.content} onCopyCode={onCopyText} onPasteCode={onPasteText} />
            <TruncatedPre clip={clip} />
          </div>
        );
      default:
        return (
          <>
            <SmartFormatPanel clip={clip} content={clip.content} onCopyText={onCopyText} tr={tr} />
            <TruncatedPre clip={clip} />
          </>
        );
    }
  }, [
    rendererComponent,
    clip,
    imageActualSize,
    imagePreviewOpen,
    imageUrl,
    filePathStatuses,
    links,
    onCopy,
    onCopyText,
    onOpen,
    onOpenPath,
    onOpenImagePreview,
    onCloseImagePreview,
    onPasteText,
    tr,
  ]);

  if (mode === "edit") {
    return (
      <MdEditor
        clip={clip}
        error={editError}
        isSaving={isSaving}
        onChange={onDraftChange}
        onCancel={onCancelEdit}
        onCopyCode={onCopyText}
        onPasteCode={onPasteText}
        onSave={onSave}
        tr={tr}
        value={draftContent}
      />
    );
  }
  if (mode === "diff" && draft) {
    return <DraftDiff baseline={clip.content} draft={draft} tr={tr} />;
  }
  return viewBody;
}
