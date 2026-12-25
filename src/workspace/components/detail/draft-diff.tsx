/** diff 草稿态（设计 §2/§9）：草稿横幅（来源插件 id）+ 宽窗 Side-by-Side / 窄窗 Unified 自适应。
 *  草稿仅内存，不落库；diffLines 保留原导出（LCS 行级 diff），宽容器新增 @git-diff-view/react 双栏视图。 */
import { GitCompareArrows } from "lucide-react";
import { lazy, Suspense, useEffect, useMemo, useRef, useState } from "react";
import type { TranslationKey } from "../../../i18n";
import type { DetailDraft } from "./detail-state";

export type DraftDiffProps = {
  baseline: string;
  draft: DetailDraft;
  tr: (key: TranslationKey, params?: Record<string, string | number>) => string;
};

/** 行级 LCS 上限：超过按整块增删渲染，避免长文 O(n·m) 卡顿。 */
const MAX_LCS_LINES = 400;
/** 宽容器阈值：≥720px 用 Side-by-Side，否则用 Unified。 */
const WIDE_DIFF_MIN_WIDTH = 720;

const LazyDiffView = lazy(() => import("./draft-diff-view"));

type DiffRow = { kind: "same" | "add" | "del"; text: string };

/** 朴素行 diff：dp 表 + 回溯。仅用于 ≤MAX_LCS_LINES 的草稿对比与窄屏 Unified 表格。 */
export function diffLines(baseline: string, next: string): DiffRow[] {
  const a = baseline.split(/\r?\n/);
  const b = next.split(/\r?\n/);
  if (a.length > MAX_LCS_LINES || b.length > MAX_LCS_LINES) {
    return [
      ...a.map<DiffRow>((text) => ({ kind: "del", text })),
      ...b.map<DiffRow>((text) => ({ kind: "add", text })),
    ];
  }
  const rows = a.length + 1;
  const cols = b.length + 1;
  const dp: number[][] = Array.from({ length: rows }, () => new Array<number>(cols).fill(0));
  for (let i = rows - 2; i >= 0; i -= 1) {
    for (let j = cols - 2; j >= 0; j -= 1) {
      dp[i][j] = a[i] === b[j] ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1]);
    }
  }
  const out: DiffRow[] = [];
  let i = 0;
  let j = 0;
  while (i < a.length && j < b.length) {
    if (a[i] === b[j]) {
      out.push({ kind: "same", text: a[i] });
      i += 1;
      j += 1;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      out.push({ kind: "del", text: a[i] });
      i += 1;
    } else {
      out.push({ kind: "add", text: b[j] });
      j += 1;
    }
  }
  while (i < a.length) {
    out.push({ kind: "del", text: a[i] });
    i += 1;
  }
  while (j < b.length) {
    out.push({ kind: "add", text: b[j] });
    j += 1;
  }
  return out;
}

/** 窄屏 Unified 表格：保留 data-diff-row 契约。 */
function UnifiedDiffTable({ rows }: { rows: DiffRow[] }) {
  return (
    <table className="w-full border-collapse font-mono text-[11.5px] leading-relaxed">
      <tbody>
        {rows.map((row, index) => (
          <tr
            className={
              row.kind === "add"
                ? "bg-emerald-500/[0.08]"
                : row.kind === "del"
                  ? "bg-destructive/[0.08]"
                  : undefined
            }
            data-diff-row={row.kind}
            key={`${index}-${row.text}`}
          >
            <td aria-hidden="true" className="w-6 select-none px-1 text-center text-muted-foreground/70">
              {row.kind === "add" ? "+" : row.kind === "del" ? "-" : ""}
            </td>
            <td className="whitespace-pre-wrap break-words px-2">{row.text || " "}</td>
          </tr>
        ))}
      </tbody>
    </table>
  );
}

export function DraftDiff({ baseline, draft, tr }: DraftDiffProps) {
  const containerRef = useRef<HTMLDivElement>(null);
  const [wide, setWide] = useState(false);
  const rows = useMemo(() => diffLines(baseline, draft.content), [baseline, draft.content]);
  const added = useMemo(() => rows.filter((row) => row.kind === "add").length, [rows]);
  const removed = useMemo(() => rows.filter((row) => row.kind === "del").length, [rows]);

  useEffect(() => {
    const element = containerRef.current;
    if (!element) return;
    const measure = () => setWide(element.clientWidth >= WIDE_DIFF_MIN_WIDTH);
    measure();
    if (typeof ResizeObserver === "undefined") {
      window.addEventListener("resize", measure);
      return () => window.removeEventListener("resize", measure);
    }
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    return () => observer.disconnect();
  }, []);

  const unified = <UnifiedDiffTable rows={rows} />;

  return (
    <div className="flex min-h-0 flex-1 flex-col gap-2" data-surface="detail-diff" ref={containerRef}>
      <div
        className="draft-banner-in flex shrink-0 items-center gap-2 rounded-lg border border-primary/25 bg-primary/[0.04] px-3 py-1.5 text-[11px]"
        data-diff-banner
      >
        <GitCompareArrows size={13} />
        <span className="font-medium">{tr("main.detail.diff.draftBanner")}</span>
        <span className="mono text-muted-foreground" data-draft-src={draft.srcId}>{draft.srcId}</span>
        <span className="ml-auto text-muted-foreground">
          <span className="text-emerald-600 dark:text-emerald-400">+{added}</span>
          <span className="mx-1">·</span>
          <span className="text-destructive">-{removed}</span>
        </span>
      </div>
      <div className="rounded-lg border border-border/60" data-diff-body>
        {wide ? (
          <Suspense fallback={unified}>
            <LazyDiffView baseline={baseline} draftContent={draft.content} />
          </Suspense>
        ) : (
          unified
        )}
      </div>
      <p className="shrink-0 text-[11px] text-muted-foreground">{tr("main.detail.action.draftHint")}</p>
    </div>
  );
}
