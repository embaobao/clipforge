/** 详情上下文栏：水合提示 + 来源路径行 + meta 单行 + 插件区（从 ClipDetailWorkspace 抽出）。 */
import type { ClipItem } from "../../../App";
import type { WorkspaceTr } from "../workspace-detail-shared";
import { DetailMetaRow } from "./detail-meta-row";
import { DetailPathRow } from "./detail-path-row";
import { DetailPluginZone } from "./detail-plugin-zone";
import type { PluginQueueTask } from "./plugin-zone";
import type { DetailMode } from "./detail-state";
import { parseTagProvenance } from "./tag-provenance";
import type { BrowseTagEditState } from "./use-browse-tag-edit";

/** 详情上下文栏入参：条目、标签编辑状态机与插件区回调。 */
export type DetailContextBarProps = {
  clip: ClipItem;
  mode: DetailMode;
  tr: WorkspaceTr;
  sourcePath: string;
  browseTagEdit: BrowseTagEditState;
  draftTags: string[];
  suggestedTags: string[];
  agentProviders: Array<Record<string, unknown>>;
  pluginQueue: PluginQueueTask[];
  onApplyTags?: (clipId: string, tags: string[]) => void;
  onPromptOptimizerDraft: (content: string) => void;
  onQueueChange: (next: PluginQueueTask[]) => void;
  onOpenCaptureDialog: () => void;
  onSearchTag: (tag: string) => void;
  onTagsChange: (tags: string[]) => void;
  onCopyPath: (path: string) => void;
  detailLoading: boolean;
  detailError: string | null;
  onRetryDetail?: () => void;
};

export function DetailContextBar({
  clip,
  mode,
  tr,
  sourcePath,
  browseTagEdit,
  draftTags,
  suggestedTags,
  agentProviders,
  pluginQueue,
  onApplyTags,
  onPromptOptimizerDraft,
  onQueueChange,
  onOpenCaptureDialog,
  onSearchTag,
  onTagsChange,
  onCopyPath,
  detailLoading,
  detailError,
  onRetryDetail,
}: DetailContextBarProps) {
  const runningCount = pluginQueue.filter((task) => task.status === "running").length;
  return (
    <>
      {detailError ? (
        <div className="flex shrink-0 items-center gap-2 border-b border-destructive/20 bg-destructive/[0.04] px-4 py-1.5 text-[11px] text-destructive" role="alert">
          <span className="min-w-0 flex-1 truncate">详情加载失败：{detailError}</span>
          {onRetryDetail ? (
            <button className="shrink-0 rounded px-1.5 py-0.5 underline underline-offset-2 active:scale-95" onClick={onRetryDetail} type="button">重试</button>
          ) : null}
        </div>
      ) : detailLoading ? (
        <div className="flex shrink-0 items-center gap-2 border-b border-black/[0.05] px-4 py-1 text-[11px] text-muted-foreground dark:border-white/[0.07]" role="status">
          正在加载完整内容…
        </div>
      ) : null}
      {sourcePath ? <DetailPathRow onCopyPath={onCopyPath} path={sourcePath} tr={tr} /> : null}
      <DetailMetaRow
        browseTagEdit={browseTagEdit}
        clip={clip}
        draftTags={draftTags}
        editing={mode === "edit"}
        onOpenCaptureDialog={onOpenCaptureDialog}
        onSearchTag={onSearchTag}
        onTagsChange={onTagsChange}
        pluginZone={
          <DetailPluginZone
            agentProviders={agentProviders}
            clip={clip}
            onApplyTags={onApplyTags}
            onDraft={onPromptOptimizerDraft}
            onQueueChange={onQueueChange}
            onSearchTag={onSearchTag}
            queue={pluginQueue}
            runningCount={runningCount}
            tr={tr}
          />
        }
        suggestedTags={suggestedTags}
        provenance={parseTagProvenance(clip)}
        tr={tr}
      />
    </>
  );
}
