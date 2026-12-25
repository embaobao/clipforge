/** 按需 Shiki 高亮（严格只走 shiki/core + JS 正则引擎，不使用 shiki/bundle/full）。
 *  语言与亮暗主题均动态 import：json / typescript / javascript / python / rust / bash / sql / yaml。
 *  高亮结果异步就绪前返回 null，调用方回退等宽文本；就绪后同布局替换，无尺寸闪烁。 */
import type { HighlighterCore, ThemedToken } from "shiki/core";
import { useEffect, useState } from "react";

/** 支持高亮的高频语言键。 */
export type SupportedHighlightLanguage =
  | "json"
  | "typescript"
  | "javascript"
  | "python"
  | "rust"
  | "bash"
  | "sql"
  | "yaml";

/** 亮/暗双主题名称。 */
export type HighlightTheme = "github-light" | "github-dark";

/** 一次成功的高亮结果：按行分组的 token，供渲染为等宽 span。 */
export type ShikiHighlightResult = {
  code: string;
  language: SupportedHighlightLanguage;
  theme: HighlightTheme;
  lines: ThemedToken[][];
};

/** 超过此字符数跳过高亮，避免大文本同步 token 化阻塞主线程。 */
const MAX_HIGHLIGHT_CHARS = 120_000;

const LANGUAGE_ALIASES: Record<string, SupportedHighlightLanguage> = {
  json: "json",
  jsonc: "json",
  typescript: "typescript",
  ts: "typescript",
  tsx: "typescript",
  javascript: "javascript",
  js: "javascript",
  jsx: "javascript",
  python: "python",
  py: "python",
  rust: "rust",
  rs: "rust",
  bash: "bash",
  sh: "bash",
  shell: "bash",
  zsh: "bash",
  sql: "sql",
  yaml: "yaml",
  yml: "yaml",
};

const LANGUAGE_LOADERS = {
  json: () => import("@shikijs/langs/json"),
  typescript: () => import("@shikijs/langs/typescript"),
  javascript: () => import("@shikijs/langs/javascript"),
  python: () => import("@shikijs/langs/python"),
  rust: () => import("@shikijs/langs/rust"),
  bash: () => import("@shikijs/langs/bash"),
  sql: () => import("@shikijs/langs/sql"),
  yaml: () => import("@shikijs/langs/yaml"),
} as const;

const THEME_LOADERS = {
  "github-light": () => import("@shikijs/themes/github-light"),
  "github-dark": () => import("@shikijs/themes/github-dark"),
} as const;

async function createHighlighter() {
  const [{ createHighlighterCore }, { createJavaScriptRegexEngine }] = await Promise.all([
    import("shiki/core"),
    import("shiki/engine/javascript"),
  ]);
  return createHighlighterCore({
    themes: [],
    langs: [],
    engine: createJavaScriptRegexEngine(),
  });
}

/** 按需加载完成的 Shiki 核心高亮器实例。 */
type ShikiHighlighter = HighlighterCore;

let highlighterPromise: Promise<ShikiHighlighter> | null = null;
const loadedLanguages = new Set<SupportedHighlightLanguage>();
const loadedThemes = new Set<HighlightTheme>();

function loadHighlighter(): Promise<ShikiHighlighter> {
  if (!highlighterPromise) highlighterPromise = createHighlighter();
  return highlighterPromise;
}

async function ensureLanguage(highlighter: ShikiHighlighter, language: SupportedHighlightLanguage) {
  if (loadedLanguages.has(language)) return;
  const module = await LANGUAGE_LOADERS[language]();
  await highlighter.loadLanguage(module.default);
  loadedLanguages.add(language);
}

async function ensureTheme(highlighter: ShikiHighlighter, theme: HighlightTheme) {
  if (loadedThemes.has(theme)) return;
  const module = await THEME_LOADERS[theme]();
  await highlighter.loadTheme(module.default);
  loadedThemes.add(theme);
}

/** 归一化语言别名；不支持的语言返回 null（调用方回退纯文本）。 */
export function normalizeHighlightLanguage(language: string | undefined): SupportedHighlightLanguage | null {
  if (!language) return null;
  return LANGUAGE_ALIASES[language.trim().toLowerCase()] ?? null;
}

/** 监听根元素 dark class，返回当前是否暗色主题。 */
export function useIsDarkTheme(): boolean {
  const [dark, setDark] = useState(() =>
    typeof document !== "undefined" && document.documentElement.classList.contains("dark"),
  );
  useEffect(() => {
    if (typeof document === "undefined") return;
    const root = document.documentElement;
    const sync = () => setDark(root.classList.contains("dark"));
    sync();
    const observer = new MutationObserver(sync);
    observer.observe(root, { attributes: true, attributeFilter: ["class"] });
    return () => observer.disconnect();
  }, []);
  return dark;
}

/** 异步 token 化指定代码；任何失败或超长均静默返回 null。 */
async function highlightCode(
  code: string,
  language: SupportedHighlightLanguage,
  theme: HighlightTheme,
): Promise<ShikiHighlightResult | null> {
  if (!code || code.length > MAX_HIGHLIGHT_CHARS) return null;
  const highlighter = await loadHighlighter();
  await Promise.all([ensureLanguage(highlighter, language), ensureTheme(highlighter, theme)]);
  const result = highlighter.codeToTokens(code, { lang: language, theme });
  return { code, language, theme, lines: result.tokens };
}

/** 高亮 hook：返回与当前代码/语言/主题完全匹配的结果，否则 null（调用方渲染等宽纯文本回落）。 */
export function useShikiHighlight(code: string, language: string | undefined): ShikiHighlightResult | null {
  const theme: HighlightTheme = useIsDarkTheme() ? "github-dark" : "github-light";
  const normalized = normalizeHighlightLanguage(language);
  const [result, setResult] = useState<ShikiHighlightResult | null>(null);

  useEffect(() => {
    if (!normalized || !code || code.length > MAX_HIGHLIGHT_CHARS) {
      setResult(null);
      return;
    }
    let cancelled = false;
    highlightCode(code, normalized, theme)
      .then((next) => {
        if (cancelled) return;
        setResult(next);
      })
      .catch(() => {
        if (!cancelled) setResult(null);
      });
    return () => {
      cancelled = true;
    };
  }, [code, normalized, theme]);

  if (!result || result.code !== code || result.language !== normalized || result.theme !== theme) return null;
  return result;
}
