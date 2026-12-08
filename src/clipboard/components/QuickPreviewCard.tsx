// 快速预览卡片：空格触发，悬浮于列表上方展示当前选中项完整内容。
// 图片条目渲染真实图像（文件名无意义），元信息改为尺寸/体积。
import { invoke } from "@tauri-apps/api/core";
import { useEffect, useState } from "react";
import { FileText, Image, Link2, Table2, Type } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Separator } from "@/components/ui/separator";
import type { ClipItem } from "../../App";
import { getClipImageSrc } from "../clipboard-domain";

export interface QuickPreviewCardProps {
  item: ClipItem;
  onPaste: (item: ClipItem, source?: string) => void;
  onCopyPlain: (item: ClipItem) => void;
  onFavorite: (item: ClipItem) => void;
  onClose: () => void;
}

function kindIcon(payloadKind: string) {
  switch (payloadKind) {
    case "image":
      return <Image className="h-3.5 w-3.5" strokeWidth={1.8} />;
    case "link":
      return <Link2 className="h-3.5 w-3.5" strokeWidth={1.8} />;
    case "table":
    case "chart":
      return <Table2 className="h-3.5 w-3.5" strokeWidth={1.8} />;
    case "file":
      return <FileText className="h-3.5 w-3.5" strokeWidth={1.8} />;
    default:
      return <Type className="h-3.5 w-3.5" strokeWidth={1.8} />;
  }
}

function formatTime(timestamp: number) {
  const date = new Date(timestamp);
  return date.toLocaleTimeString("zh-CN", { hour: "2-digit", minute: "2-digit" });
}

/** 快速预览卡片：符合 design.md 规格 2。 */
export function QuickPreviewCard({ item, onPaste, onCopyPlain, onFavorite, onClose }: QuickPreviewCardProps) {
  const [hydrated, setHydrated] = useState<ClipItem | null>(null);
  useEffect(() => {
    setHydrated(null);
    if (!item.isSummary) return;
    let cancelled = false;
    invoke<ClipItem>("get_clip_detail", { id: item.id })
      .then((detail) => {
        if (!cancelled && detail) setHydrated(detail);
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [item.id, item.isSummary]);
  const activeItem = hydrated && hydrated.id === item.id ? hydrated : item;
  const content = activeItem.plainText || activeItem.content || "";
  const imageSrc = getClipImageSrc(activeItem);
  const dims = activeItem.width && activeItem.height ? `${activeItem.width} × ${activeItem.height}` : null;
  const sizeKb = activeItem.size ? `${Math.round(activeItem.size / 1024)} KB` : null;
  const meta = [
    activeItem.sourceApp?.name || activeItem.source,
    formatTime(activeItem.createdAt),
    ...(imageSrc ? [dims, sizeKb].filter(Boolean) : [`${content.length.toLocaleString()} 字符`]),
  ].join(" · ");
  return (
    // max-h 70% + 内部滚动:长内容(长文本/markdown)此前无高度约束,卡片被撑满整个
    // 面板——内容自身不可滚、列表被挤到不可见,滚轮落在卡片上无所作为(「空格预览
    // 不能滚动」)。限高后内容区滚动,列表保留可见高度照常滚轮。
    <div className="quick-preview-in mx-2 mt-2 flex max-h-[70%] flex-col overflow-hidden rounded-[10px] bg-black/[0.035] p-3.5 dark:bg-white/[0.055]">
      <div className="thin-scroll flex min-h-0 items-start gap-3 overflow-y-auto">
        <div className="grid h-8 w-8 shrink-0 place-items-center rounded-[8px] bg-black/[0.05] dark:bg-white/[0.08]">
          <span className="text-muted-foreground">{kindIcon(item.payloadKind)}</span>
        </div>
        <div className="min-w-0 flex-1">
          {imageSrc ? (
            <div className="flex max-h-56 items-center justify-center overflow-hidden rounded-[8px] bg-black/[0.03] dark:bg-white/[0.05]">
              <img
                alt={item.analysis.title || "Clipboard image"}
                className="max-h-56 max-w-full object-contain"
                draggable={false}
                src={imageSrc}
              />
            </div>
          ) : (
            <p className="whitespace-pre-wrap break-words text-[13px] leading-relaxed text-foreground">{content}</p>
          )}
          <p className="mono mt-1.5 text-[11px] text-muted-foreground/80">
            {meta}
          </p>
        </div>
      </div>
      <Separator className="mt-3 bg-black/[0.05] dark:bg-white/[0.07]" />
      <div className="mt-2.5 flex items-center gap-1.5">
        <Button
          className="h-6 rounded-md px-2 text-[11.5px] transition-[background-color,transform] duration-instant ease-enter active:scale-[0.96]"
          size="sm"
          onClick={() => {
            onPaste(item, "preview");
            onClose();
          }}
        >
          粘贴 <span className="mono ml-1 opacity-60">⏎</span>
        </Button>
        <Button
          className="h-6 rounded-md px-2 text-[11.5px] text-muted-foreground transition-[color,background-color,border-color,transform] active:scale-95"
          size="sm"
          variant="ghost"
          onClick={() => {
            onCopyPlain(item);
            onClose();
          }}
        >
          纯文本 <span className="mono ml-1 opacity-60">⇧⏎</span>
        </Button>
        <Button
          className="h-6 rounded-md px-2 text-[11.5px] text-muted-foreground transition-[color,background-color,border-color,transform] active:scale-95"
          size="sm"
          variant="ghost"
          onClick={() => {
            onFavorite(item);
            onClose();
          }}
        >
          收藏 <span className="mono ml-1 opacity-60">⌘D</span>
        </Button>
      </div>
    </div>
  );
}

export default QuickPreviewCard;
