/** Streamdown 异步渲染体（动态 import 独立分包）：替换手写正则块切分，
 *  代码块经 components.pre 接管为 MarkdownCodeBlock，保留「粘贴代码 / 复制」快捷按钮。 */
import { isValidElement, useMemo, type ComponentProps, type ReactNode } from "react";
import { Streamdown, type Components } from "streamdown";
import { MarkdownCodeBlock } from "./preview-code";

/** Streamdown 渲染体入参：正文 + 复制/粘贴代码回调。 */
export type MarkdownStreamProps = {
  clipId: string;
  content: string;
  onCopyCode: (text: string, source: string, context?: Record<string, unknown>) => void;
  onPasteCode: (text: string, source: string, context?: Record<string, unknown>) => void;
};

/** 递归拼接 React 节点文本（用于从 pre > code 子元素提取代码正文）。 */
function flattenText(node: ReactNode): string {
  if (typeof node === "string" || typeof node === "number") return String(node);
  if (Array.isArray(node)) return node.map(flattenText).join("");
  if (isValidElement<{ children?: ReactNode }>(node)) return flattenText(node.props.children);
  return "";
}

/** 从 pre 的子节点（code 元素）读取代码正文与语言标记。 */
function readCodeChildren(children: ReactNode): { code: string; language: string } {
  const child = Array.isArray(children) ? children[0] : children;
  if (!isValidElement<{ className?: string; children?: ReactNode }>(child)) {
    return { code: flattenText(children), language: "" };
  }
  const className = typeof child.props.className === "string" ? child.props.className : "";
  const language = /language-([\w+#-]+)/.exec(className)?.[1] ?? "";
  return { code: flattenText(child.props.children).replace(/\n$/, ""), language };
}

/** 轻量字符串哈希：给每个代码块生成稳定 blockIndex，避免渲染期计数不确定。 */
function hashBlock(language: string, code: string): number {
  let hash = 0;
  const input = `${language}\n${code}`;
  for (let i = 0; i < input.length; i += 1) hash = (hash * 31 + input.charCodeAt(i)) >>> 0;
  return hash;
}

const proseClass =
  "space-y-1 text-[13px] leading-relaxed text-foreground " +
  "[&_h1]:mb-1.5 [&_h1]:mt-3 [&_h1]:text-[18px] [&_h1]:font-semibold " +
  "[&_h2]:mb-1 [&_h2]:mt-2.5 [&_h2]:text-[15px] [&_h2]:font-semibold " +
  "[&_h3]:mt-2 [&_h3]:text-[14px] [&_h3]:font-semibold " +
  "[&_h4]:text-[13px] [&_h4]:font-semibold " +
  "[&_p]:my-1.5 [&_ul]:my-1.5 [&_ul]:list-disc [&_ul]:pl-5 " +
  "[&_ol]:my-1.5 [&_ol]:list-decimal [&_ol]:pl-5 [&_li]:my-0.5 " +
  "[&_blockquote]:border-l-2 [&_blockquote]:border-border [&_blockquote]:pl-3 [&_blockquote]:text-muted-foreground " +
  "[&_table]:w-full [&_table]:border-collapse [&_th]:border [&_th]:border-border/60 [&_th]:px-2 [&_th]:py-1 [&_th]:text-left " +
  "[&_td]:border [&_td]:border-border/60 [&_td]:px-2 [&_td]:py-1 " +
  "[&_a]:text-primary [&_a]:underline [&_a]:underline-offset-2 " +
  "[&_hr]:my-3 [&_hr]:border-border/60 [&_strong]:font-semibold " +
  "[&_img]:max-w-full [&_img]:rounded-lg " +
  "[&_code]:rounded [&_code]:bg-black/[0.04] [&_code]:px-1.5 [&_code]:py-0.5 [&_code]:font-mono [&_code]:text-[12px] dark:[&_code]:bg-white/[0.06]";

/** 默认导出：Streamdown 渲染入口（由 MarkdownPreview 经 React.lazy 加载）。 */
export default function MarkdownStreamView({ clipId, content, onCopyCode, onPasteCode }: MarkdownStreamProps) {
  const components = useMemo<Components>(
    () => ({
      pre: ({ children }: ComponentProps<"pre">) => {
        const { code, language } = readCodeChildren(children);
        if (!code && !language) return <pre className="my-2 overflow-x-auto rounded-lg bg-black/[0.03] p-3 text-[12px] dark:bg-white/[0.05]">{children}</pre>;
        return (
          <MarkdownCodeBlock
            blockKey={`${language}:${code.length}:${hashBlock(language, code)}`}
            clipId={clipId}
            code={code}
            index={hashBlock(language, code)}
            language={language}
            onCopyCode={onCopyCode}
            onPasteCode={onPasteCode}
          />
        );
      },
      a: ({ href, children, node, ...rest }) => {
        void node;
        return (
          <a
            className="text-primary underline underline-offset-2"
            href={typeof href === "string" ? href : undefined}
            onClick={(event) => event.preventDefault()}
            title={typeof href === "string" ? href : undefined}
            {...rest}
          >
            {children}
          </a>
        );
      },
    }),
    [clipId, onCopyCode, onPasteCode],
  );

  return (
    <div className={proseClass} data-markdown-renderer="streamdown">
      <Streamdown
        className="space-y-0"
        codeBlockMaxHeight={0}
        controls={false}
        linkSafety={{ enabled: false }}
        mode="static"
        parseIncompleteMarkdown={false}
        tableMaxHeight={0}
        components={components}
      >
        {content}
      </Streamdown>
    </div>
  );
}
