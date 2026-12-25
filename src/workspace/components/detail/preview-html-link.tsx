/** 链接 / HTML 预览模块（从 DetailPreview 拆出）。
 *  已解除 max-h-64 / h-72 嵌套滚动限制：链接原文自然撑开，HTML iframe 按内容高度自适应。 */
import { Copy, ExternalLink, FileText } from "lucide-react";
import { useEffect, useMemo, useState, type SyntheticEvent } from "react";
import type { ClipItem } from "../../../App";
import { parseHttpUrl, type WorkspaceTr } from "../workspace-detail-shared";

/** 链接类 clip 预览：主链接卡片 + 原文（自然撑开，随详情页唯一滚动容器滚动）。 */
export function LinkPreview({ clip, links, onOpen, tr }: { clip: ClipItem; links: string[]; onOpen: (clip: ClipItem) => void; tr: WorkspaceTr }) {
  const primaryUrl = parseHttpUrl(clip.analysis.url)?.href ?? parseHttpUrl(links[0])?.href ?? parseHttpUrl(clip.analysis.attachment?.target)?.href;
  return (
    <div className="space-y-2">
      {primaryUrl ? (
        <div className="flex items-center gap-3 rounded-lg border border-border/60 bg-black/[0.02] p-3 dark:bg-white/[0.04]">
          <ExternalLink className="shrink-0 text-muted-foreground" size={16} />
          <div className="min-w-0 flex-1">
            <strong className="block truncate text-[13px]">{clip.analysis.title || primaryUrl}</strong>
            <span className="block truncate text-[11px] text-muted-foreground">{primaryUrl}</span>
          </div>
          <button
            className="h-7 shrink-0 rounded-md border border-border/60 px-2.5 text-[12px] transition-[color,background-color,border-color,transform] hover:bg-black/[0.05] active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 dark:hover:bg-white/[0.08]"
            onClick={() => onOpen(clip)}
            type="button"
          >
            {tr("main.detail.open")}
          </button>
          <button
            className="h-7 shrink-0 rounded-md border border-border/60 px-2.5 text-[12px] transition-[color,background-color,border-color,transform] hover:bg-black/[0.05] active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 dark:hover:bg-white/[0.08]"
            onClick={() => navigator.clipboard.writeText(primaryUrl)}
            type="button"
          >
            {tr("main.detail.copyLink")}
          </button>
        </div>
      ) : null}
      <pre className="whitespace-pre-wrap break-words rounded-lg bg-black/[0.03] p-3 text-[12px] leading-relaxed dark:bg-white/[0.05]">{clip.content}</pre>
    </div>
  );
}

/** 为 HTML 预览 iframe 包一层白底基础样式（沙箱内不继承外部 token）。 */
function buildHtmlPreviewDocument(content: string) {
  const style = `
    <style>
      :root { color-scheme: light; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
      body { margin: 0; padding: 12px; color: #171717; background: #fff; font-size: 13px; line-height: 1.5; overflow-wrap: anywhere; }
      img, video, canvas, svg { max-width: 100%; height: auto; }
      pre, code { white-space: pre-wrap; overflow-wrap: anywhere; }
      table { max-width: 100%; border-collapse: collapse; }
      td, th { border: 1px solid #e5e5e5; padding: 4px 6px; }
    </style>`;
  if (/<html[\s>]/i.test(content)) {
    return content.replace(/<head([^>]*)>/i, `<head$1><meta charset="utf-8">${style}`);
  }
  return `<!doctype html><html><head><meta charset="utf-8">${style}</head><body>${content}</body></html>`;
}

/** HTML 内容的 iframe 沙箱预览（>180KB 或空内容时降级为原文 pre）。
 *  不写死 h-72：加载后测量文档高度并自然撑开，避免外层滚动容器内出现第二个滚动条。 */
export function HtmlPreview({ clip, content, onCopy, tr }: { clip: ClipItem; content: string; onCopy: (clip: ClipItem) => void; tr: WorkspaceTr }) {
  const canPreview = content.trim().length > 0 && content.length <= 180_000;
  const [frameHeight, setFrameHeight] = useState(280);
  const srcDoc = useMemo(() => {
    try {
      return canPreview ? buildHtmlPreviewDocument(content) : "";
    } catch {
      return "";
    }
  }, [canPreview, content]);

  useEffect(() => {
    setFrameHeight(280);
  }, [srcDoc]);

  const handleFrameLoad = (event: SyntheticEvent<HTMLIFrameElement>) => {
    try {
      const doc = event.currentTarget.contentDocument;
      const height = doc?.documentElement?.scrollHeight ?? doc?.body?.scrollHeight;
      if (height && Number.isFinite(height)) setFrameHeight(Math.max(160, Math.min(height + 16, 20_000)));
    } catch {
      /* 无法测量时保留默认高度，由外层滚动容器滚动 */
    }
  };

  return (
    <div className="space-y-2">
      <div className="flex items-center justify-between gap-2 text-[11px] text-muted-foreground">
        <span className="flex items-center gap-1.5">
          <FileText size={12} />
          {tr("main.detail.htmlPreview")}
        </span>
        <button
          className="inline-flex h-7 items-center gap-1.5 rounded-md border border-border/60 px-2.5 text-[12px] transition-[color,background-color,border-color,transform] hover:bg-black/[0.05] active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 dark:hover:bg-white/[0.08]"
          onClick={() => onCopy(clip)}
          type="button"
        >
          <Copy size={11} />
          {tr("main.detail.copyOriginal")}
        </button>
      </div>
      {srcDoc ? (
        <iframe
          className="w-full rounded-lg border border-border/60 bg-white"
          onLoad={handleFrameLoad}
          sandbox="allow-same-origin"
          srcDoc={srcDoc}
          style={{ height: frameHeight }}
          title={clip.analysis.title || "HTML preview"}
        />
      ) : (
        <div className="space-y-2 rounded-lg border border-dashed border-border p-3">
          <strong className="text-[12px] text-muted-foreground">{tr("main.detail.htmlPreviewFallback")}</strong>
          <pre className="whitespace-pre-wrap break-words text-[12px] leading-relaxed">{content}</pre>
        </div>
      )}
    </div>
  );
}
