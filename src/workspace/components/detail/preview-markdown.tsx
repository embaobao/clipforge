/** Markdown 预览模块：异步 React.lazy 包裹 Streamdown 渲染体，加载期间回退等宽纯文本。 */
import { lazy, Suspense } from "react";
import type { ClipItem } from "../../../App";

const MarkdownStreamView = lazy(() => import("./preview-markdown-stream"));

/** Markdown 渲染视图：流式解析交给 Streamdown，代码块保留「粘贴/复制」快捷动作。 */
export function MarkdownPreview({
  clip,
  content,
  onCopyCode,
  onPasteCode,
}: {
  clip: ClipItem;
  content: string;
  onCopyCode: (text: string, source: string, context?: Record<string, unknown>) => void;
  onPasteCode: (text: string, source: string, context?: Record<string, unknown>) => void;
}) {
  return (
    <div className="space-y-2 text-[13px] leading-relaxed">
      <Suspense
        fallback={
          <pre className="whitespace-pre-wrap break-words rounded-lg bg-black/[0.03] p-3 text-[12px] leading-relaxed dark:bg-white/[0.05]">
            {content}
          </pre>
        }
      >
        <MarkdownStreamView
          clipId={clip.id}
          content={content}
          onCopyCode={onCopyCode}
          onPasteCode={onPasteCode}
        />
      </Suspense>
    </div>
  );
}
