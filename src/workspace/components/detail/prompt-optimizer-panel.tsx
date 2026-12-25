/** 提示词优化面板（design.md §3）：选预设 → 流式优化 → 三出口（直接复制 / 另存收藏 / 替换草稿进 Diff）。
 *  可复用于 detail 宽窗、ClipDetailWorkspace 内嵌与 ⌘⇧O 弹层：本组件只交付内容区，容器与落库由宿主负责。
 *  边界：绝不静默覆盖原条目（只调契约内 4 个命令）；事件按 requestId 严格过滤；IPC 失败一律降级不白屏。 */
import { Channel, invoke } from "@tauri-apps/api/core";
import { BookmarkPlus, Check, Copy, GitCompareArrows, Sparkles, Square, TriangleAlert, X } from "lucide-react";
import { useCallback, useEffect, useRef, useState } from "react";
import { Switch } from "@/components/ui/switch";
import { DEFAULT_PROMPT_PRESETS, type PromptInspectReport, type PromptOptimizeEvent, type PromptOptimizeRequest, type PromptPreset } from "./prompt-optimizer-contract";
import {
  applyOptimizeEvent, beginRunState, buildInitialRunState, buildSaveAsFavoritePayload, canApplyOutcome, formatSentRange, orderTransforms,
  sanitizeErrorText, shouldWarnSecrets, type PromptOptimizerFavoritePayload, type PromptOptimizeRunState,
} from "./prompt-optimizer-logic";

/** 提示词优化面板 props：三出口回调由宿主实现，组件本身不落库、不写剪贴板。 */
export type PromptOptimizerPanelProps = {
  /** 当前条目 id；切换时自动重置状态并取消旧请求。 */
  clipId: string;
  /** 待优化原文。 */
  content: string;
  /** 条目载荷类型（text / code / json…），用于单次变换的推荐排序。 */
  payloadKind?: string;
  /** 「直接复制」出口：宿主写剪贴板（走既有写回抑制通道），原条目不变。 */
  onCopy: (text: string) => void;
  /** 「另存为新条目并永久收藏」出口：宿主新建记录，原条目零改动。 */
  onSaveAsFavorite: (payload: PromptOptimizerFavoritePayload) => void | Promise<void>;
  /** 「替换草稿」出口：宿主写入草稿并切 Diff 态，确认后才走既有更新通道。 */
  onReplaceDraft: (optimizedContent: string, presetId: string) => void;
  /** 提供时渲染关闭钮。Esc：运行中 = 停止生成，否则 = 关闭。 */
  onClose?: () => void;
};

type PresetSource = "loading" | "rust" | "fallback";

/** 与详情页动作区同一 28px 命中语言（主钮 bg-primary / 次钮 ghost）。 */
const primaryButton =
  "inline-flex h-7 items-center gap-1.5 rounded-md bg-primary px-2.5 text-[12px] font-medium text-primary-foreground transition-[color,background-color,border-color,transform] hover:bg-primary/90 active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 disabled:cursor-not-allowed disabled:opacity-40 motion-reduce:transition-none";
const ghostButton =
  "inline-flex h-7 items-center gap-1.5 rounded-md px-2 text-[12px] text-muted-foreground transition-[color,background-color,border-color,transform] hover:bg-black/[0.05] hover:text-foreground active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 disabled:cursor-not-allowed disabled:opacity-40 motion-reduce:transition-none dark:hover:bg-white/[0.08]";
const chipBase =
  "inline-flex h-6 items-center rounded-full border px-2 text-[11px] transition-[color,background-color,border-color] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring/50 disabled:cursor-not-allowed disabled:opacity-40 motion-reduce:transition-none";
const chipActive = " border-primary bg-primary/10 text-foreground";
const chipIdle = " border-border/60 text-muted-foreground hover:bg-black/[0.05] hover:text-foreground dark:hover:bg-white/[0.08]";
/** 黄色警示条：主题无 warning 语义 token，按需求用 Tailwind 调色板黄色（仅警示条使用）。 */
const warningBar = "flex items-start gap-2 rounded-md border border-yellow-500/40 bg-yellow-500/10 px-2 py-1.5 text-[11px]";
const warningText = "text-yellow-800 dark:text-yellow-300";
const errorBar = "rounded-md border border-destructive/30 bg-destructive/[0.04] p-2 text-[12px] text-destructive";

/** 提示词优化面板：内容区组件，容器（弹层 / 侧栏 / 宽窗）由宿主决定。 */
export function PromptOptimizerPanel({ clipId, content, payloadKind, onCopy, onSaveAsFavorite, onReplaceDraft, onClose }: PromptOptimizerPanelProps) {
  const [presets, setPresets] = useState<PromptPreset[]>(DEFAULT_PROMPT_PRESETS);
  const [presetSource, setPresetSource] = useState<PresetSource>("loading");
  const [report, setReport] = useState<PromptInspectReport | null>(null);
  const [presetId, setPresetId] = useState(DEFAULT_PROMPT_PRESETS[0].id);
  const [customInstruction, setCustomInstruction] = useState("");
  const [redact, setRedact] = useState(true);
  const [run, setRun] = useState<PromptOptimizeRunState>(() => buildInitialRunState());
  const [feedback, setFeedback] = useState<"copied" | "saved" | null>(null);
  const [saveError, setSaveError] = useState<string | null>(null);
  /** 当前活动请求及其所属条目：事件过滤与取消的唯一基准。 */
  const activeRequestRef = useRef<{ clipId: string; requestId: string } | null>(null);
  const outputRef = useRef<HTMLDivElement | null>(null);

  // 预设清单：Rust 为事实源；命令缺失 / 失败 / 空清单退回内置兜底并明确提示不可运行。
  useEffect(() => {
    let stale = false;
    (async () => {
      let list: PromptPreset[] = [];
      try {
        list = (await invoke<PromptPreset[]>("prompt_optimize_list_presets")) ?? [];
      } catch {
        list = []; // 降级到兜底清单，原因由提示条说明
      }
      if (stale) return;
      const next = list.length > 0 ? list : DEFAULT_PROMPT_PRESETS;
      setPresets(next);
      setPresetSource(list.length > 0 ? "rust" : "fallback");
      const fallback = (next.find((preset) => preset.kind === "optimize") ?? next[0]).id;
      setPresetId((current) => (next.some((preset) => preset.id === current) ? current : fallback));
    })();
    return () => {
      stale = true;
    };
  }, []);

  // 敏感信息本地检查：失败不打扰（按未检出处理），发送端仍默认开启脱敏。
  useEffect(() => {
    let stale = false;
    setReport(null);
    invoke<PromptInspectReport>("prompt_optimize_inspect", { content }).then(
      (result) => {
        if (!stale) setReport(result);
      },
      () => undefined,
    );
    return () => {
      stale = true;
    };
  }, [content]);

  // 切条目 / 卸载：只取消属于旧条目的请求（避免误杀新条目刚发起的运行）；清空基准后旧事件一律被过滤，再整体重置。
  useEffect(() => {
    setRun(buildInitialRunState());
    setFeedback(null);
    setSaveError(null);
    return () => {
      const active = activeRequestRef.current;
      if (!active || active.clipId !== clipId) return;
      activeRequestRef.current = null;
      void invoke("prompt_optimize_cancel", { requestId: active.requestId }).catch(() => undefined);
    };
  }, [clipId]);

  const stop = useCallback(async () => {
    const active = activeRequestRef.current;
    if (!active) return;
    // 内核确认取消后本地补发终态：即使内核不再回 cancelled 事件，UI 也不会停在「生成中」
    const accepted = await invoke<boolean>("prompt_optimize_cancel", { requestId: active.requestId }).catch(() => false);
    if (accepted) {
      setRun((prev) => applyOptimizeEvent(prev, { type: "cancelled", requestId: active.requestId }, activeRequestRef.current?.requestId ?? null));
    }
  }, []);

  // Esc：运行中 = 停止生成，否则 = 关闭（与采集弹窗同一 document 捕获约定）。
  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== "Escape") return;
      event.preventDefault();
      event.stopPropagation();
      if (run.phase === "starting" || run.phase === "running") void stop();
      else onClose?.();
    };
    document.addEventListener("keydown", onKeyDown, true);
    return () => document.removeEventListener("keydown", onKeyDown, true);
  }, [run.phase, onClose, stop]);

  useEffect(() => {
    if (run.phase === "running" && outputRef.current) outputRef.current.scrollTop = outputRef.current.scrollHeight;
  }, [run.output, run.phase]);

  const busy = run.phase === "starting" || run.phase === "running";
  const applicable = canApplyOutcome(run);
  const selectedPreset = presets.find((preset) => preset.id === presetId);
  const needsCustom = Boolean(selectedPreset?.supportsCustomInstruction);
  const warnSecrets = shouldWarnSecrets(report);
  const missing = Array.from(new Set(run.missingPlaceholders));
  const finalContent = run.optimizedContent ?? "";
  const outcomePresetId = run.presetId ?? presetId;
  const canStart =
    presetSource === "rust" && !busy && Boolean(content.trim()) && (!needsCustom || Boolean(customInstruction.trim()));

  const start = async () => {
    const requestId = crypto.randomUUID();
    activeRequestRef.current = { clipId, requestId };
    setFeedback(null);
    setSaveError(null);
    setRun(beginRunState(requestId, presetId));
    const onEvent = new Channel<PromptOptimizeEvent>();
    onEvent.onmessage = (event) => setRun((prev) => applyOptimizeEvent(prev, event, activeRequestRef.current?.requestId ?? null));
    const req: PromptOptimizeRequest = { requestId, clipId, content, presetId, redactBeforeSend: redact, ...(selectedPreset?.supportsCustomInstruction ? { customInstruction } : {}) };
    try {
      const returned = await invoke<string>("prompt_optimize_start", { req, onEvent });
      if (returned && returned !== requestId && activeRequestRef.current?.requestId === requestId) {
        // 内核未沿用预生成 id 而是自建：改用返回值，否则后续事件会被当作旧请求丢弃
        activeRequestRef.current = { clipId, requestId: returned };
        setRun((prev) => ({ ...prev, requestId: returned }));
      }
    } catch (error) {
      // 启动被拒也走同一过滤通道：切条目后的迟到拒绝不会污染新条目状态
      onEvent.onmessage({ type: "error", requestId, code: "start_failed", safeMessage: sanitizeErrorText(String(error)) });
    }
  };

  const handleCopy = () => {
    onCopy(finalContent);
    setFeedback("copied");
  };
  const handleSave = async () => {
    setFeedback(null);
    setSaveError(null);
    try {
      await onSaveAsFavorite(buildSaveAsFavoritePayload(clipId, finalContent, outcomePresetId));
      setFeedback("saved");
    } catch (error) {
      setSaveError(sanitizeErrorText(String(error)));
    }
  };

  return (
    <section aria-label="提示词优化" className="flex w-full min-w-0 flex-col gap-2 text-foreground" data-surface="prompt-optimizer-panel">
      <header className="flex items-center gap-1.5">
        <Sparkles className="text-muted-foreground" size={13} />
        <h3 className="flex-1 text-[12px] font-medium">提示词优化</h3>
        {onClose ? <button aria-label="关闭" className={`${ghostButton} h-6 w-6 justify-center px-0`} onClick={onClose} type="button"><X size={13} /></button> : null}
      </header>
      {presetSource === "fallback" ? (
        <p className={`${warningBar} ${warningText}`} role="status">
          <TriangleAlert className="mt-0.5 shrink-0" size={13} />
          <span>提示词优化内核不可用：以下为内置兜底清单，暂时无法运行。</span>
        </p>
      ) : null}
      <PresetGroup disabled={busy} label="提示词优化" onPick={setPresetId} presets={presets.filter((preset) => preset.kind === "optimize")} value={presetId} />
      <PresetGroup disabled={busy} label="单次变换" onPick={setPresetId} presets={orderTransforms(presets.filter((preset) => preset.kind === "transform"), payloadKind)} value={presetId} />
      {selectedPreset?.description ? <p className="text-[11px] text-muted-foreground">{selectedPreset.description}</p> : null}
      {needsCustom ? (
        <textarea
          aria-label="自定义优化指令"
          className="min-h-14 w-full resize-y rounded-md border border-input bg-transparent px-2 py-1.5 text-[12px] leading-relaxed outline-none transition-[color,box-shadow,border-color] focus-visible:border-ring focus-visible:ring-2 focus-visible:ring-ring/50 motion-reduce:transition-none dark:bg-input/30"
          onChange={(event) => setCustomInstruction(event.target.value)}
          placeholder="描述改写要求，可用 {{content}} 指代原文"
          rows={2}
          value={customInstruction}
        />
      ) : null}
      {warnSecrets && report ? (
        <div className={warningBar} data-warning="prompt-optimizer-secrets" role="status">
          <TriangleAlert className={`mt-0.5 shrink-0 ${warningText}`} size={13} />
          <div className="min-w-0 flex-1">
            <p className={warningText}>检测到 {report.secrets.length} 处疑似敏感信息：{report.secrets.map((secret) => secret.maskedPreview).join("、")}</p>
            <div className="mt-1 flex items-center gap-2">
              <Switch aria-label="发送前自动脱敏" checked={redact} onCheckedChange={setRedact} />
              <span>发送前自动脱敏</span>
              {!redact ? <span className="text-muted-foreground">已关闭：原文将原样发送给模型</span> : null}
            </div>
          </div>
        </div>
      ) : null}
      <div className="flex items-center gap-2">
        {busy ? (
          <button className={ghostButton} data-action="prompt-optimizer:cancel" onClick={() => void stop()} type="button"><Square size={11} />停止生成</button>
        ) : (
          <button className={primaryButton} data-action="prompt-optimizer:start" disabled={!canStart} onClick={() => void start()} type="button"><Sparkles size={12} />开始优化</button>
        )}
        {busy ? (
          <span aria-live="polite" className="inline-flex items-center gap-1.5 text-[11px] text-muted-foreground">
            <span className="h-1.5 w-1.5 animate-pulse rounded-full bg-primary motion-reduce:animate-none" />生成中…
          </span>
        ) : null}
      </div>
      {run.sentChars !== null ? (
        <div className="flex flex-wrap items-center gap-x-2 gap-y-0.5 text-[11px] text-muted-foreground" data-meta="prompt-optimizer-run">
          {run.model ? <span>模型 {run.model}</span> : null}
          <span>发送 {formatSentRange({ sentChars: run.sentChars, totalChars: run.totalChars ?? 0 })} 字符</span>
          {run.truncated ? <span className={warningText}>内容超限已截断，未发送的内容不参与改写</span> : null}
          {run.durationMs !== null ? <span>耗时 {(run.durationMs / 1000).toFixed(1)} s</span> : null}
        </div>
      ) : null}
      {missing.length > 0 ? (
        <div className={`${warningBar} border-yellow-500/60 bg-yellow-500/20 font-medium`} data-warning="prompt-optimizer-missing-placeholders" role="alert">
          <TriangleAlert className={`mt-0.5 shrink-0 ${warningText}`} size={13} />
          <p className="min-w-0 flex-1 leading-5">
            改写中丢失了 {missing.length} 个变量，应用前请核对：
            {missing.map((name) => <code className="ml-1 rounded bg-yellow-500/25 px-1 font-mono font-semibold text-foreground" key={name}>{name}</code>)}
          </p>
        </div>
      ) : null}
      {run.output ? <div className="max-h-56 overflow-y-auto whitespace-pre-wrap break-words rounded-md bg-muted/60 p-2 text-[12px] leading-relaxed" data-output="prompt-optimizer-result" ref={outputRef}>{run.output}</div> : null}
      {run.phase === "cancelled" ? <p className="text-[11px] text-muted-foreground" role="status">已停止生成。</p> : null}
      {run.phase === "error" ? <div className={errorBar} role="alert">优化失败{run.errorCode ? `（${run.errorCode}）` : ""}：{run.errorMessage}</div> : null}
      {saveError ? <div className={errorBar} role="alert">另存失败：{saveError}</div> : null}
      {applicable ? (
        <div className="flex flex-wrap items-center gap-1.5 border-t border-border/60 pt-2" data-exits="prompt-optimizer">
          <button className={primaryButton} data-action="prompt-optimizer:copy" onClick={handleCopy} type="button">
            {feedback === "copied" ? <Check size={12} /> : <Copy size={12} />}{feedback === "copied" ? "已复制" : "直接复制"}
          </button>
          <button className={ghostButton} data-action="prompt-optimizer:save-favorite" disabled={feedback === "saved"} onClick={() => void handleSave()} type="button">
            <BookmarkPlus size={12} />{feedback === "saved" ? "已另存并永久收藏" : "另存为新条目并永久收藏"}
          </button>
          <button className={ghostButton} data-action="prompt-optimizer:replace-draft" onClick={() => onReplaceDraft(finalContent, outcomePresetId)} type="button">
            <GitCompareArrows size={12} />替换草稿（进 Diff）
          </button>
        </div>
      ) : null}
    </section>
  );
}

type PresetGroupProps = { disabled: boolean; label: string; onPick: (id: string) => void; presets: PromptPreset[]; value: string };

/** 预设分组：单选 chip 组（role=radiogroup），空组零 DOM。 */
function PresetGroup({ disabled, label, onPick, presets, value }: PresetGroupProps) {
  if (presets.length === 0) return null;
  return (
    <div className="flex flex-col gap-1">
      <span className="text-[11px] text-muted-foreground">{label}</span>
      <div aria-label={label} className="flex flex-wrap gap-1" role="radiogroup">
        {presets.map((preset) => (
          <button aria-checked={preset.id === value} className={`${chipBase}${preset.id === value ? chipActive : chipIdle}`} data-preset-id={preset.id} disabled={disabled} key={preset.id} onClick={() => onPick(preset.id)} role="radio" title={preset.description} type="button">
            {preset.label}
          </button>
        ))}
      </div>
    </div>
  );
}
