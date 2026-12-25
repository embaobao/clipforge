/** CodeMirror 6 编辑器内核（经 React.lazy 独立分包）：Markdown / JSON 语法、行号、历史与行内换行。
 *  仅加载 view / state / language / commands / lang-markdown / lang-json 最小集合。
 *  键盘分发（⌘S/Esc）由外壳与详情键盘层统一接管，本模块只上报文档变更与 EditorView 引用。 */
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { json } from "@codemirror/lang-json";
import { markdown } from "@codemirror/lang-markdown";
import { defaultHighlightStyle, syntaxHighlighting } from "@codemirror/language";
import { EditorState } from "@codemirror/state";
import { EditorView, highlightActiveLine, keymap, lineNumbers, placeholder as cmPlaceholder } from "@codemirror/view";
import { useEffect, useRef } from "react";

/** CodeMirror 编辑器入参：受控文本 + 变更/就绪回调。 */
export type CodeMirrorEditorProps = {
  value: string;
  language: "markdown" | "json";
  placeholder: string;
  onChange: (value: string) => void;
  onSave: () => void;
  onCancel: () => void;
  onReady: (view: EditorView | null) => void;
};

const editorTheme = EditorView.theme(
  {
    "&": {
      height: "100%",
      backgroundColor: "transparent",
      color: "hsl(var(--foreground))",
      fontSize: "12px",
    },
    ".cm-scroller": {
      fontFamily: "ui-monospace, SFMono-Regular, Menlo, monospace",
      lineHeight: "1.6",
      overflow: "auto",
    },
    ".cm-content": { padding: "12px", caretColor: "hsl(var(--foreground))" },
    ".cm-gutters": { backgroundColor: "transparent", border: "none", color: "hsl(var(--muted-foreground))" },
    "&.cm-focused": { outline: "none" },
    ".cm-activeLine": { backgroundColor: "rgba(0, 0, 0, 0.025)" },
    ".cm-activeLineGutter": { backgroundColor: "transparent" },
    ".cm-cursor": { borderLeftColor: "hsl(var(--foreground))" },
    "&.cm-focused .cm-selectionBackground, .cm-selectionBackground": { backgroundColor: "rgba(0, 0, 0, 0.08)" },
    ".cm-placeholder": { color: "hsl(var(--muted-foreground))" },
  },
  { dark: typeof document !== "undefined" && document.documentElement.classList.contains("dark") },
);

/** 默认导出：CodeMirror 6 Markdown/JSON 编辑视图（由 md-editor.tsx 经 React.lazy 加载）。 */
export default function CodeMirrorMarkdownEditor({
  value,
  language,
  placeholder,
  onChange,
  onSave,
  onCancel,
  onReady,
}: CodeMirrorEditorProps) {
  const hostRef = useRef<HTMLDivElement | null>(null);
  const viewRef = useRef<EditorView | null>(null);
  const valueRef = useRef(value);
  valueRef.current = value;
  const callbacksRef = useRef({ onChange, onSave, onCancel, onReady });
  callbacksRef.current = { onChange, onSave, onCancel, onReady };

  useEffect(() => {
    const host = hostRef.current;
    if (!host) return;
    const view = new EditorView({
      parent: host,
      state: EditorState.create({
        doc: valueRef.current,
        extensions: [
          lineNumbers(),
          history(),
          highlightActiveLine(),
          syntaxHighlighting(defaultHighlightStyle, { fallback: true }),
          language === "json" ? json() : markdown(),
          EditorView.lineWrapping,
          cmPlaceholder(placeholder),
          editorTheme,
          keymap.of([...defaultKeymap, ...historyKeymap, indentWithTab]),
          EditorView.updateListener.of((update) => {
            if (update.docChanged) callbacksRef.current.onChange(update.state.doc.toString());
          }),
        ],
      }),
    });
    viewRef.current = view;
    callbacksRef.current.onReady(view);
    return () => {
      callbacksRef.current.onReady(null);
      viewRef.current = null;
      view.destroy();
    };
  }, [language, placeholder]);

  // 外部值同步（工具条动作 / 撤销重做等外部改动）；与当前文档一致时跳过，避免重设选区。
  useEffect(() => {
    const view = viewRef.current;
    if (!view) return;
    const current = view.state.doc.toString();
    if (current !== value) {
      view.dispatch({ changes: { from: 0, to: current.length, insert: value } });
    }
  }, [value]);

  return <div className="min-h-0 flex-1 overflow-hidden [&_.cm-editor]:h-full" ref={hostRef} />;
}
