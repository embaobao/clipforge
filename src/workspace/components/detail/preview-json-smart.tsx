/** JSON / 智能格式 / 大文本安全预览模块（从 DetailPreview 拆出）。
 *  已解除 max-h 嵌套滚动限制：内容随详情页唯一滚动容器自然撑开。 */
import { Copy, FileJson } from "lucide-react";
import { useMemo, useState } from "react";
import type { ClipItem } from "../../../App";
import { analyzeSmartFormats } from "../../../smart-format";
import { formatJsonPreview, type WorkspaceTr } from "../workspace-detail-shared";
import { HighlightedCode } from "./preview-code";

/** 大文本安全预览：超过阈值只渲染前 N 字符，避免选中即同步渲染 1MB+ 内容导致界面卡死。
 *  超长时给出「展开全部」按钮，按需再渲染完整内容（用户主动触发，不阻塞列表/复制）。 */
export function TruncatedPre({ clip, className }: { clip: ClipItem; className?: string }) {
  const MAX_PREVIEW_CHARS = 200_000;
  const [expanded, setExpanded] = useState(false);
  const total = clip.content.length;
  const truncated = total > MAX_PREVIEW_CHARS && !expanded;
  const shown = truncated ? clip.content.slice(0, MAX_PREVIEW_CHARS) : clip.content;
  return (
    <div className="space-y-2">
      <pre className={`whitespace-pre-wrap break-words rounded-lg bg-black/[0.03] p-3 text-[12px] leading-relaxed dark:bg-white/[0.05] ${className ?? ""}`}>{shown}</pre>
      {truncated ? (
        <button
          className="w-full rounded-md border border-dashed border-border px-3 py-1.5 text-[11px] text-muted-foreground transition-[color,background-color,border-color,transform] hover:bg-black/[0.03] active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 dark:hover:bg-white/[0.05]"
          onClick={() => setExpanded(true)}
          type="button"
        >
          内容过大（{total.toLocaleString()} 字符），仅显示前 {MAX_PREVIEW_CHARS.toLocaleString()} 字符，点击展开全部
        </button>
      ) : null}
    </div>
  );
}

/** JSON 预览：格式化/错误态 + 按需 Shiki 高亮 + 复制格式化结果。 */
export function JsonPreview({
  clip,
  content,
  onCopyText,
  tr,
}: {
  clip: ClipItem;
  content: string;
  onCopyText: (text: string, source: string, context?: Record<string, unknown>) => void;
  tr: WorkspaceTr;
}) {
  const preview = useMemo(() => formatJsonPreview(content), [content]);
  return (
    <div className="space-y-2">
      <div className="flex items-center justify-between gap-2 text-[11px] text-muted-foreground">
        <span className="flex items-center gap-1.5">
          <FileJson size={12} />
          {preview.error ? tr("main.detail.jsonRaw") : tr("main.detail.jsonFormatted")}
          <em className="not-italic opacity-70">{preview.root}</em>
        </span>
        <button
          className="inline-flex h-7 items-center gap-1.5 rounded-md border border-border/60 px-2.5 text-[12px] transition-[color,background-color,border-color,transform] hover:bg-black/[0.05] active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 dark:hover:bg-white/[0.08]"
          onClick={() =>
            onCopyText(preview.formatted, `json-preview:${clip.id}`, {
              businessChain: "quick-panel -> workspace-router -> detail-route -> json-preview -> copy-formatted",
              clipId: clip.id,
              chars: preview.formatted.length,
              valid: !preview.error,
            })
          }
          type="button"
        >
          <Copy size={11} />
          {tr("main.detail.copyFormatted")}
        </button>
      </div>
      {preview.error ? <p className="text-[12px] text-destructive">{tr("main.detail.jsonParseFailed", { error: preview.error })}</p> : null}
      <div className="rounded-lg bg-black/[0.03] p-3 text-[12px] leading-relaxed dark:bg-white/[0.05]">
        <HighlightedCode code={preview.formatted} language={preview.error ? undefined : "json"} />
      </div>
    </div>
  );
}

/** 智能格式识别面板：对内容做多格式解析（JSON/表格等），提供逐格式复制。 */
export function SmartFormatPanel({
  clip,
  content,
  onCopyText,
  tr,
}: {
  clip: ClipItem;
  content: string;
  onCopyText: (text: string, source: string, context?: Record<string, unknown>) => void;
  tr: WorkspaceTr;
}) {
  const analyses = useMemo(() => analyzeSmartFormats(content), [content]);
  if (!analyses.length) return null;
  return (
    <div aria-label={tr("main.detail.smartFormatAria")} className="space-y-2 rounded-lg border border-border/60 p-3">
      <div className="flex items-center gap-1.5 text-[11px] font-medium text-muted-foreground">
        <FileJson size={12} />
        <span>{tr("main.detail.smartFormatTitle")}</span>
      </div>
      {analyses.map((analysis) => (
        <div className="space-y-1" key={analysis.kind}>
          <div className="flex items-center gap-2">
            <strong className="text-[12px]">{analysis.label}</strong>
            {analysis.error ? <em className="text-[11px] text-destructive">{analysis.error}</em> : null}
            {!analysis.error ? (
              <button
                className="inline-flex h-6 items-center gap-1 rounded px-1.5 text-[11px] transition-[color,background-color,border-color,transform] hover:bg-black/[0.05] active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 dark:hover:bg-white/[0.08]"
                onClick={() =>
                  onCopyText(analysis.output, `smart-format:${analysis.kind}:${clip.id}`, {
                    businessChain: "detail -> smart-format -> copy-result",
                    clipId: clip.id,
                    kind: analysis.kind,
                    chars: analysis.output.length,
                  })
                }
                type="button"
              >
                <Copy size={11} />
                {tr("main.detail.copyResult")}
              </button>
            ) : null}
          </div>
          {analysis.error ? null : <pre className="whitespace-pre-wrap break-words rounded-md bg-black/[0.03] p-2 text-[11px] leading-relaxed dark:bg-white/[0.05]">{analysis.output}</pre>}
        </div>
      ))}
    </div>
  );
}
