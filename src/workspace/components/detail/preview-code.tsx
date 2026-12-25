/** 代码块渲染（Shiki 按需高亮 + 等宽纯文本回落）：被 Markdown 代码块与 JSON 预览共用。 */
import { Clipboard, Copy } from "lucide-react";
import { Fragment, useMemo } from "react";
import { useShikiHighlight } from "./shiki-highlighter";

/** 代码块内容渲染：高亮就绪前输出等宽纯文本，就绪后按 token 着色，布局尺寸保持一致。 */
export function HighlightedCode({
  code,
  language,
  className,
}: {
  code: string;
  language?: string;
  className?: string;
}) {
  const highlighted = useShikiHighlight(code, language);
  const content = useMemo(() => {
    if (!highlighted) return code;
    return highlighted.lines.map((line, lineIndex) => (
      <Fragment key={lineIndex}>
        {lineIndex > 0 ? "\n" : null}
        {line.map((token, tokenIndex) => (
          <span
            key={tokenIndex}
            style={{
              color: token.color,
              fontStyle: token.fontStyle && token.fontStyle & 1 ? "italic" : undefined,
              fontWeight: token.fontStyle && token.fontStyle & 2 ? 600 : undefined,
              textDecoration: token.fontStyle && token.fontStyle & 4 ? "underline" : undefined,
            }}
          >
            {token.content}
          </span>
        ))}
      </Fragment>
    ));
  }, [highlighted, code]);

  return (
    <code className={`block whitespace-pre-wrap break-words ${className ?? ""}`} data-highlighted={highlighted ? "true" : "false"}>
      {content}
    </code>
  );
}

/** Markdown 代码块围栏：保留「粘贴代码 / 复制」快捷按钮与语言标签。 */
export function MarkdownCodeBlock({
  clipId,
  blockKey,
  index,
  language,
  code,
  onCopyCode,
  onPasteCode,
}: {
  clipId: string;
  blockKey: string;
  index: number;
  language: string;
  code: string;
  onCopyCode?: (text: string, source: string, context?: Record<string, unknown>) => void;
  onPasteCode?: (text: string, source: string, context?: Record<string, unknown>) => void;
}) {
  const source = `md-code:${clipId}:${index}`;
  const context = {
    businessChain: "quick-panel -> workspace-router -> detail-route -> markdown-preview -> code-block-quick-paste",
    clipId,
    blockIndex: index,
    blockKey,
    language,
    chars: code.length,
    lines: code ? code.split(/\r?\n/).length : 0,
  };
  return (
    <pre className="my-2 overflow-x-auto rounded-lg bg-black/[0.03] text-[12px] dark:bg-white/[0.05]" data-md-code-block>
      <span className="flex items-center justify-between gap-2 border-b border-border/60 px-3 py-1.5 text-[11px] text-muted-foreground">
        <span>{language || "code"}</span>
        <span className="flex items-center gap-1">
          {onPasteCode ? (
            <button
              className="inline-flex items-center gap-1 rounded px-1.5 py-0.5 transition-[color,background-color,border-color,transform] hover:bg-black/[0.05] active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 dark:hover:bg-white/[0.08]"
              onClick={() => onPasteCode(code, source, context)}
              type="button"
            >
              <Clipboard size={11} />
              粘贴代码
            </button>
          ) : null}
          {onCopyCode ? (
            <button
              className="inline-flex items-center gap-1 rounded px-1.5 py-0.5 transition-[color,background-color,border-color,transform] hover:bg-black/[0.05] active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 dark:hover:bg-white/[0.08]"
              onClick={() => onCopyCode(code, source, context)}
              type="button"
            >
              <Copy size={11} />
              复制
            </button>
          ) : null}
        </span>
      </span>
      <div className="p-3 text-foreground">
        <HighlightedCode code={code} language={language} className="!bg-transparent !p-0" />
      </div>
    </pre>
  );
}
