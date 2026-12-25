/** 图片 / 文件列表预览模块（从 DetailPreview 拆出）：紧凑缩略预览与路径行。 */
import { FileText, X } from "lucide-react";
import type { ClipItem } from "../../../App";
import { getFileNameFromPath } from "../../../clipboard/clipboard-domain";
import type { FilePathStatus } from "../../../services/clipboard";
import { clipImageSrc, fileRowsFromClip, type WorkspaceTr } from "../workspace-detail-shared";

/** 可用剪贴板格式行（图片/文件预览底部共用）。 */
export function AvailableFormatsRow({ clip, tr }: { clip: ClipItem; tr: WorkspaceTr }) {
  const formats = clip.availableFormats.length ? clip.availableFormats : [clip.primaryFormat];
  return (
    <div aria-label={tr("main.detail.availableFormats")} className="flex flex-wrap gap-1">
      {formats.map((format) => (
        <span className="rounded bg-black/[0.04] px-1.5 py-0.5 text-[10px] text-muted-foreground dark:bg-white/[0.07]" key={format}>{format}</span>
      ))}
    </div>
  );
}

/** 图片详情只负责紧凑预览；扩展操作由详情页顶部的溢出菜单统一承载。 */
export function ImageFilePreview({
  actualSize,
  clip,
  onClosePreview,
  onOpenPreview,
  previewOpen,
  tr,
}: {
  actualSize: boolean;
  clip: ClipItem;
  onClosePreview: () => void;
  onOpenPreview: () => void;
  previewOpen: boolean;
  tr: WorkspaceTr;
}) {
  const src = clipImageSrc(clip);
  const path = clip.imageFile || clip.analysis.attachment?.target || clip.thumbnailPath || "";
  const name = getFileNameFromPath(path) || clip.analysis.attachment?.name || clip.analysis.title || clip.content;
  return (
    <div className="space-y-2">
      <div className={`flex min-h-32 items-center justify-center overflow-hidden rounded-lg border border-border/60 bg-black/[0.02] p-2 dark:bg-white/[0.04] ${actualSize ? "items-start" : ""}`}>
        {src ? (
          <button className="max-h-64 cursor-zoom-in transition-[color,background-color,border-color,transform] active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50" onClick={onOpenPreview} title={tr("main.detail.imagePreview")} type="button">
            <img alt={clip.analysis.title || name || "Clipboard image"} className={actualSize ? "max-w-none" : "max-h-64 max-w-full rounded object-contain"} src={src} />
          </button>
        ) : (
          <span className="text-[12px] text-muted-foreground">{tr("main.payloadKind.image")}</span>
        )}
      </div>
      <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-[11px] text-muted-foreground">
        <span>{clip.width && clip.height ? `${clip.width} x ${clip.height}` : tr("main.payloadKind.image")}</span>
        {clip.size ? <span>{Math.round(clip.size / 1024)} KB</span> : null}
        {name ? <span className="max-w-[240px] truncate" title={name}>{name}</span> : null}
        {path ? <span className="max-w-full truncate" title={path}>{path}</span> : null}
      </div>
      <AvailableFormatsRow clip={clip} tr={tr} />
      {previewOpen && src ? (
        <div aria-label={tr("main.detail.imagePreview")} aria-modal="true" className="fixed inset-0 z-50 flex items-center justify-center bg-black/80 p-8" role="dialog">
          <button
            aria-label={tr("main.detail.close")}
            className="absolute right-4 top-4 rounded-md p-2 text-white/80 transition-[color,background-color,border-color,transform] hover:bg-white/10 active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50"
            onClick={onClosePreview}
            type="button"
          >
            <X size={14} />
          </button>
          <img alt={clip.analysis.title || name || "Clipboard image"} className="max-h-full max-w-full object-contain" src={src} />
        </div>
      ) : null}
    </div>
  );
}

/** 文件列表预览：路径行（可点击打开、缺失置灰）+ 汇总 + 可用格式。 */
export function FileListPreview({
  clip,
  filePathStatuses = {},
  tr,
  onOpenPath,
}: {
  clip: ClipItem;
  filePathStatuses?: Record<string, FilePathStatus>;
  tr: WorkspaceTr;
  onOpenPath?: (path: string) => void;
}) {
  const rows = fileRowsFromClip(clip);
  return (
    <div className="space-y-2">
      <div className="flex items-center gap-1.5 text-[12px] text-muted-foreground">
        <FileText size={13} />
        <span>{tr("main.detail.fileCount", { count: rows.length })}</span>
        {clip.fileTypes ? <em className="not-italic opacity-70">{clip.fileTypes}</em> : null}
      </div>
      <div className="flex flex-col gap-1">
        {rows.map((path) => {
          const missing = filePathStatuses[path]?.exists === false;
          return (
            <button
              className={`flex items-center gap-1.5 truncate rounded-md px-2 py-1 text-left text-[12px] transition-[color,background-color,border-color,transform] hover:bg-black/[0.04] active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 dark:hover:bg-white/[0.07] ${missing ? "text-destructive/70 hover:bg-transparent dark:hover:bg-transparent" : ""}`}
              disabled={missing || !onOpenPath}
              key={path}
              onClick={() => onOpenPath?.(path)}
              title={missing ? `${path} - ${tr("main.list.fileMissing")}` : path}
              type="button"
            >
              <FileText className="shrink-0" size={12} />
              <span className="truncate">{path}</span>
            </button>
          );
        })}
      </div>
      <AvailableFormatsRow clip={clip} tr={tr} />
    </div>
  );
}
