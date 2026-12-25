/** 提示词优化纯逻辑（零 React，可直接在 Node 单测）：运行状态机、事件竞态过滤、脱敏兜底与三出口载荷构造。
 *  边界：对契约只有类型依赖、不做 IPC；被过滤的事件原样返回同一引用；运行状态不持有原文，避免未脱敏内容外泄。 */
import type { PromptInspectReport, PromptOptimizeEvent, PromptPreset } from "./prompt-optimizer-contract";

/** 运行阶段：starting = 已发出请求未收首事件；done / error / cancelled 为终态。 */
export type PromptOptimizePhase = "idle" | "starting" | "running" | "done" | "error" | "cancelled";

/** 单次优化运行状态：字段与流式事件 1:1 透传，不持有原文。 */
export type PromptOptimizeRunState = {
  phase: PromptOptimizePhase;
  /** 本状态所属请求 id。 */
  requestId: string | null;
  /** 发起本次运行时选中的预设：三出口溯源用，不受运行后切换预设影响。 */
  presetId: string | null;
  model: string | null;
  sentChars: number | null;
  totalChars: number | null;
  truncated: boolean;
  /** 流式累积输出；done 后被 optimizedContent 的权威全文替换。 */
  output: string;
  optimizedContent: string | null;
  durationMs: number | null;
  missingPlaceholders: string[];
  errorCode: string | null;
  /** 只存事件里的脱敏 safeMessage，UI 只渲染这一字段。 */
  errorMessage: string | null;
};

/** 「另存为新条目并永久收藏」载荷：favorite=1 + provenance 溯源，由宿主新建记录，原条目零改动。 */
export type PromptOptimizerFavoritePayload = {
  content: string;
  favorite: 1;
  metadata: { provenance: { source: "ai.prompt_optimizer"; presetId: string; parentClipId: string } };
};

const TERMINAL_PHASES: ReadonlySet<PromptOptimizePhase> = new Set(["done", "error", "cancelled"]);
const integerFormat = new Intl.NumberFormat("en-US");

/** 初始（空闲）状态。 */
export function buildInitialRunState(): PromptOptimizeRunState {
  return {
    phase: "idle",
    requestId: null,
    presetId: null,
    model: null,
    sentChars: null,
    totalChars: null,
    truncated: false,
    output: "",
    optimizedContent: null,
    durationMs: null,
    missingPlaceholders: [],
    errorCode: null,
    errorMessage: null,
  };
}

/** 发起运行：调用方须先把 requestId 设为活动请求，之后到达的事件才按它过滤。 */
export function beginRunState(requestId: string, presetId: string): PromptOptimizeRunState {
  return { ...buildInitialRunState(), phase: "starting", requestId, presetId };
}

/** 状态机 reducer。竞态防御：requestId 不等于 activeRequestId（切条目 / 重发后的旧请求）一律忽略并返回同一引用；
 *  进入终态后同请求的迟到事件同样忽略，取消与完成互不覆写。 */
export function applyOptimizeEvent(
  state: PromptOptimizeRunState,
  event: PromptOptimizeEvent,
  activeRequestId: string | null,
): PromptOptimizeRunState {
  if (activeRequestId === null || event.requestId !== activeRequestId || TERMINAL_PHASES.has(state.phase)) return state;
  switch (event.type) {
    case "started":
      return {
        ...state,
        phase: "running",
        model: event.model,
        sentChars: event.sentChars,
        totalChars: event.totalChars,
        truncated: event.truncated,
      };
    case "delta":
      return { ...state, phase: "running", output: state.output + event.text };
    case "done":
      return {
        ...state,
        phase: "done",
        optimizedContent: event.optimizedContent,
        output: event.optimizedContent,
        durationMs: event.durationMs,
        missingPlaceholders: event.missingPlaceholders,
      };
    case "error":
      // design.md 未定义 cancelled 事件时，内核可能以 error{code:"cancelled"} 上报，统一归到取消终态
      return event.code === "cancelled"
        ? { ...state, phase: "cancelled" }
        : { ...state, phase: "error", errorCode: event.code, errorMessage: event.safeMessage };
    case "cancelled":
      return { ...state, phase: "cancelled" };
  }
}

/** 是否需要敏感信息提醒：检出 ≥1 条疑似凭据。inspect 未完成 / 失败（null）不打扰。 */
export function shouldWarnSecrets(report: Pick<PromptInspectReport, "secrets"> | null | undefined): boolean {
  return Boolean(report && report.secrets.length > 0);
}

/** 元信息条的发送范围文案 `sentChars / totalChars`（固定 en-US 千分位，输出稳定可断言）。 */
export function formatSentRange(sent: { sentChars: number; totalChars: number }): string {
  return `${integerFormat.format(sent.sentChars)} / ${integerFormat.format(sent.totalChars)}`;
}

/** 产出是否可走三出口：仅 done 且全文非空（空产出复制 / 另存 / 替换都会造成数据损失）。 */
export function canApplyOutcome(state: PromptOptimizeRunState): boolean {
  return state.phase === "done" && Boolean(state.optimizedContent?.trim());
}

/** 「另存为新条目并永久收藏」载荷：favorite=1，provenance 记录来源预设与父条目，由宿主落库。 */
export function buildSaveAsFavoritePayload(
  originalClipId: string,
  optimizedContent: string,
  presetId: string,
): PromptOptimizerFavoritePayload {
  return {
    content: optimizedContent,
    favorite: 1,
    metadata: { provenance: { source: "ai.prompt_optimizer", presetId, parentClipId: originalClipId } },
  };
}

/** 单次变换的推荐排序表（design.md §3.2）：payloadKind → 置顶的变换 id。 */
const TRANSFORM_HINT = new Map<string, string>([
  ["code", "explain_error"],
  ["command", "explain_error"],
  ["json", "explain_structured"],
  ["table", "explain_structured"],
  ["chart", "explain_structured"],
]);

/** 单次变换按 payloadKind 智能排序：命中的推荐项置顶，其余保持后端顺序；无命中时原样返回入参，不修改数组。 */
export function orderTransforms(presets: PromptPreset[], payloadKind?: string): PromptPreset[] {
  const hint = payloadKind ? TRANSFORM_HINT.get(payloadKind) : undefined;
  const hit = hint ? presets.find((preset) => preset.id === hint) : undefined;
  return hit ? [hit, ...presets.filter((preset) => preset !== hit)] : presets;
}

/** 错误文案兜底脱敏：事件 safeMessage 由内核保证已脱敏，此函数只用于 IPC 拒绝等未经内核处理的原始文案。 */
export function sanitizeErrorText(text: string): string {
  return text
    .replace(/\bsk-[A-Za-z0-9_-]{8,}/g, "sk-••••")
    .replace(/\bBearer\s+[A-Za-z0-9._~+/=-]{8,}/g, "Bearer ••••")
    .replace(/\b((?:api[_-]?key|access[_-]?token|token|secret|password)\s*[=:]\s*)[^\s&"'`]{4,}/gi, "$1••••");
}
