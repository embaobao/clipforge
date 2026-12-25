/** 详情顶栏：WorkspaceCrumb + 上一条/下一条 + 溢出菜单（从 ClipDetailWorkspace 抽出）。 */
import { ChevronDown, ChevronUp } from "lucide-react";
import type { ClipItem } from "../../../App";
import type { DetailQuickAction, WorkspaceTr } from "../workspace-detail-shared";
import { WorkspaceCrumb } from "../WorkspaceCrumb";
import { DetailOverflowMenu } from "../DetailOverflowMenu";

/** 详情顶栏入参：标题/副标题、上下条与溢出菜单动作。 */
export type DetailTopBarProps = {
  clip: ClipItem;
  title: string;
  subtitle: string;
  tr: WorkspaceTr;
  onBack: () => void;
  canPrevious: boolean;
  canNext: boolean;
  navDisabled: boolean;
  onPrevious: () => void;
  onNext: () => void;
  hasImageActions: boolean;
  imageActualSize: boolean;
  imageOpenPath: string;
  menuActions: DetailQuickAction[];
  onCopyText: (text: string, source: string, context?: Record<string, unknown>) => void;
  onOcrExtract: (clip: ClipItem) => void;
  onOpen: (clip: ClipItem) => void;
  onOpenPath?: (path: string) => void;
  onOpenImagePreview: () => void;
  onToggleImageActualSize: () => void;
};

const toolButtonClass =
  "relative inline-flex h-7 w-7 items-center justify-center rounded-md text-muted-foreground transition-[color,background-color,border-color,transform] hover:bg-black/[0.05] hover:text-foreground active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 disabled:cursor-not-allowed disabled:opacity-40 dark:hover:bg-white/[0.08]";

export function DetailTopBar({
  clip,
  title,
  subtitle,
  tr,
  onBack,
  canPrevious,
  canNext,
  navDisabled,
  onPrevious,
  onNext,
  hasImageActions,
  imageActualSize,
  imageOpenPath,
  menuActions,
  onCopyText,
  onOcrExtract,
  onOpen,
  onOpenPath,
  onOpenImagePreview,
  onToggleImageActualSize,
}: DetailTopBarProps) {
  return (
    <WorkspaceCrumb onBack={onBack} subtitle={subtitle} title={title} tr={tr}>
      <button
        aria-label={tr("main.detail.previous")}
        className={toolButtonClass}
        disabled={!canPrevious || navDisabled}
        onClick={onPrevious}
        title={tr("main.detail.previousShortcut")}
        type="button"
      >
        <ChevronUp size={15} />
      </button>
      <button
        aria-label={tr("main.detail.next")}
        className={toolButtonClass}
        disabled={!canNext || navDisabled}
        onClick={onNext}
        title={tr("main.detail.nextShortcut")}
        type="button"
      >
        <ChevronDown size={15} />
      </button>
      <DetailOverflowMenu
        clip={clip}
        hasImageActions={hasImageActions}
        imageActualSize={imageActualSize}
        imageOpenPath={imageOpenPath}
        menuActions={menuActions}
        tr={tr}
        onCopyText={onCopyText}
        onOcrExtract={onOcrExtract}
        onOpen={onOpen}
        onOpenPath={onOpenPath}
        onOpenImagePreview={onOpenImagePreview}
        onToggleImageActualSize={onToggleImageActualSize}
      />
    </WorkspaceCrumb>
  );
}
