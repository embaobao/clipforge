#!/usr/bin/env node
/**
 * 提示词优化 UI 组件与逻辑门禁（detail-workspace-and-prompt-core P2.5）。
 *
 * 验证目标：
 * 1. applyOptimizeEvent：started → delta → done 流转、终态锁定；
 * 2. 竞态防御：旧 requestId 的 delta / done / error / cancelled 一律忽略（返回同一引用），不覆写新请求；
 * 3. cancelled 终态、error 只保留脱敏 safeMessage、sanitizeErrorText 兜底脱敏；
 * 4. missingPlaceholders 透传、buildSaveAsFavoritePayload 的 favorite 与 provenance；
 * 5. 静态接线：面板含三个出口按钮文案与 data-action、零明文 API key、只调契约内 4 个命令。
 */
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import ts from "typescript";

const root = process.cwd();
const outDir = mkdtempSync(join(tmpdir(), "clipforge-prompt-optimizer-"));
const DIR = "src/workspace/components/detail";
const CONTRACT = `${DIR}/prompt-optimizer-contract.ts`;
const LOGIC = `${DIR}/prompt-optimizer-logic.ts`;
const PANEL = `${DIR}/prompt-optimizer-panel.tsx`;
const SELF = "scripts/verify-prompt-optimizer-ui.mjs";

/** 纯逻辑模块 transpile 为 ESM 后 import（logic 对 contract 只有类型依赖，运行时零 import）。 */
async function loadPureModule(relPath) {
  const compiled = ts.transpileModule(readFileSync(join(root, relPath), "utf8"), {
    compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
    fileName: relPath,
  }).outputText;
  const modulePath = join(outDir, relPath.replaceAll("/", "__").replace(/\.ts$/, ".mjs"));
  writeFileSync(modulePath, compiled);
  return import(pathToFileURL(modulePath).href);
}

const started = (requestId, extra = {}) => ({
  type: "started",
  requestId,
  model: "test-model",
  presetId: "concise",
  sentChars: 1200,
  totalChars: 2000,
  truncated: false,
  ...extra,
});
const delta = (requestId, text) => ({ type: "delta", requestId, text });
const done = (requestId, optimizedContent, missingPlaceholders = []) => ({
  type: "done",
  requestId,
  optimizedContent,
  durationMs: 1830,
  missingPlaceholders,
});
const failed = (requestId, code = "provider_error", safeMessage = "上游返回 401（凭据已脱敏）") => ({
  type: "error",
  requestId,
  code,
  safeMessage,
});
const cancelled = (requestId) => ({ type: "cancelled", requestId });

try {
  const { DEFAULT_PROMPT_PRESETS } = await loadPureModule(CONTRACT);
  const {
    applyOptimizeEvent,
    beginRunState,
    buildInitialRunState,
    buildSaveAsFavoritePayload,
    canApplyOutcome,
    formatSentRange,
    orderTransforms,
    sanitizeErrorText,
    shouldWarnSecrets,
  } = await loadPureModule(LOGIC);

  // ---------- 兜底预设：4+1 优化 + 4 变换 ----------
  assert.deepEqual(
    DEFAULT_PROMPT_PRESETS.map((preset) => preset.id),
    [
      "structured",
      "concise",
      "en_rewrite",
      "code_debug",
      "custom",
      "summarize_todos",
      "explain_error",
      "explain_structured",
      "translate_zh_en",
    ],
    "预设 id 与顺序必须与 design.md §3.2 一致",
  );
  assert.equal(DEFAULT_PROMPT_PRESETS.filter((preset) => preset.kind === "optimize").length, 5, "优化 4+1");
  assert.equal(DEFAULT_PROMPT_PRESETS.filter((preset) => preset.kind === "transform").length, 4, "变换 4 项");
  assert.deepEqual(
    DEFAULT_PROMPT_PRESETS.filter((preset) => preset.supportsCustomInstruction).map((preset) => preset.id),
    ["custom"],
    "仅 custom 支持自定义指令",
  );
  for (const preset of DEFAULT_PROMPT_PRESETS) {
    assert.ok(["optimize", "transform"].includes(preset.kind), `${preset.id}.kind 非法`);
    for (const field of ["id", "label", "description", "systemPrompt"]) {
      assert.ok(typeof preset[field] === "string" && preset[field].length > 0, `${preset.id}.${field} 必须非空`);
    }
  }

  // ---------- 变换排序：按 payloadKind 推荐 ----------
  const transforms = DEFAULT_PROMPT_PRESETS.filter((preset) => preset.kind === "transform");
  assert.deepEqual(
    orderTransforms(transforms, "code").map((preset) => preset.id),
    ["explain_error", "summarize_todos", "explain_structured", "translate_zh_en"],
    "code 条目推荐「报错解释」置顶",
  );
  assert.deepEqual(
    orderTransforms(transforms, "json").map((preset) => preset.id),
    ["explain_structured", "summarize_todos", "explain_error", "translate_zh_en"],
    "json 条目推荐「结构说明」置顶",
  );
  assert.equal(orderTransforms(transforms, "text"), transforms, "无推荐时原样返回后端顺序");
  assert.equal(transforms[0].id, "summarize_todos", "入参数组不得被修改");

  // ---------- 脱敏提醒 / 发送范围 ----------
  assert.equal(shouldWarnSecrets(null), false, "inspect 未完成不打扰");
  assert.equal(shouldWarnSecrets({ secrets: [] }), false);
  assert.equal(
    shouldWarnSecrets({ secrets: [{ kind: "api_key", maskedPreview: "sk-••••ab12", offset: 42 }], placeholders: [], totalChars: 100 }),
    true,
  );
  assert.equal(formatSentRange({ sentChars: 1200, totalChars: 2000 }), "1,200 / 2,000");
  assert.equal(formatSentRange({ sentChars: 0, totalChars: 0 }), "0 / 0");

  // ---------- 正常流转 started → delta → done ----------
  const idle = buildInitialRunState();
  assert.equal(idle.phase, "idle");
  assert.equal(idle.requestId, null);
  assert.equal(canApplyOutcome(idle), false, "空闲态无产出");
  let state = beginRunState("req-1", "structured");
  assert.equal(state.phase, "starting");
  assert.equal(state.presetId, "structured", "记录发起时的预设供三出口溯源");
  state = applyOptimizeEvent(state, started("req-1", { truncated: true }), "req-1");
  assert.equal(state.phase, "running");
  assert.equal(state.model, "test-model");
  assert.equal(state.truncated, true, "截断标记透传");
  assert.equal(formatSentRange(state), "1,200 / 2,000");
  state = applyOptimizeEvent(state, delta("req-1", "You are "), "req-1");
  state = applyOptimizeEvent(state, delta("req-1", "an expert."), "req-1");
  assert.equal(state.output, "You are an expert.", "delta 顺序累积");
  assert.equal(canApplyOutcome(state), false, "运行中不可应用");
  state = applyOptimizeEvent(state, done("req-1", "You are a senior expert. {{content}}", ["role"]), "req-1");
  assert.equal(state.phase, "done");
  assert.equal(state.optimizedContent, "You are a senior expert. {{content}}");
  assert.equal(state.output, "You are a senior expert. {{content}}", "done 的权威全文替换流式累积");
  assert.equal(state.durationMs, 1830);
  assert.deepEqual(state.missingPlaceholders, ["role"], "missingPlaceholders 透传");
  assert.equal(canApplyOutcome(state), true);
  assert.equal(applyOptimizeEvent(state, delta("req-1", "LATE"), "req-1"), state, "done 后同请求 delta 忽略");
  assert.equal(applyOptimizeEvent(state, failed("req-1"), "req-1"), state, "done 后同请求 error 忽略");
  assert.equal(applyOptimizeEvent(state, cancelled("req-1"), "req-1"), state, "done 不得被迟到的 cancelled 覆盖");
  assert.equal(
    canApplyOutcome(applyOptimizeEvent(beginRunState("empty", "concise"), done("empty", "  \n "), "empty")),
    false,
    "空白产出不给三出口",
  );

  // ---------- 竞态防御：旧请求事件不得覆写新请求 ----------
  const lateEvents = [delta("old", "OLD-LATE"), done("old", "OLD-FULL"), failed("old"), cancelled("old")];
  // 场景 A：切条目 —— 活动请求置空后整体重置
  const afterSwitch = buildInitialRunState();
  for (const event of lateEvents) {
    assert.equal(applyOptimizeEvent(afterSwitch, event, null), afterSwitch, `切条目后旧 ${event.type} 必须被忽略`);
  }
  assert.equal(afterSwitch.phase, "idle");
  assert.equal(afterSwitch.output, "");
  // 场景 B：同条目重发 —— 新请求运行中被旧请求事件轰炸
  let fresh = applyOptimizeEvent(beginRunState("new", "concise"), delta("new", "NEW"), "new");
  for (const event of lateEvents) {
    assert.equal(applyOptimizeEvent(fresh, event, "new"), fresh, `旧 ${event.type} 必须原样返回同一引用`);
  }
  assert.equal(fresh.phase, "running");
  assert.equal(fresh.requestId, "new");
  assert.equal(fresh.output, "NEW");
  assert.equal(fresh.optimizedContent, null);
  assert.equal(fresh.errorCode, null);
  assert.equal(applyOptimizeEvent(fresh, done("new", "NEW-DONE"), null), fresh, "活动请求为空时新请求事件同样忽略");
  // 场景 C：新请求已 done，旧请求的取消 / 错误不得改写终态
  const settled = applyOptimizeEvent(fresh, done("new", "NEW-DONE"), "new");
  for (const event of lateEvents) {
    assert.equal(applyOptimizeEvent(settled, event, "new"), settled, `新请求 done 后旧 ${event.type} 不得改写终态`);
  }
  assert.equal(settled.phase, "done");
  assert.equal(settled.optimizedContent, "NEW-DONE");

  // ---------- cancelled 终态 ----------
  let halt = applyOptimizeEvent(beginRunState("c1", "concise"), delta("c1", "partial"), "c1");
  halt = applyOptimizeEvent(halt, cancelled("c1"), "c1");
  assert.equal(halt.phase, "cancelled");
  assert.equal(halt.output, "partial", "保留已生成部分");
  assert.equal(halt.optimizedContent, null);
  assert.equal(canApplyOutcome(halt), false, "取消态不给三出口");
  assert.equal(applyOptimizeEvent(halt, done("c1", "LATE"), "c1"), halt, "取消后迟到的 done 忽略");
  assert.equal(
    applyOptimizeEvent(beginRunState("c2", "concise"), failed("c2", "cancelled", ""), "c2").phase,
    "cancelled",
    "error{code:cancelled} 归一到取消终态",
  );

  // ---------- error 脱敏展示 ----------
  const errored = applyOptimizeEvent(beginRunState("e1", "concise"), failed("e1"), "e1");
  assert.equal(errored.phase, "error");
  assert.equal(errored.errorCode, "provider_error");
  assert.equal(errored.errorMessage, "上游返回 401（凭据已脱敏）", "只透传事件里的脱敏 safeMessage");
  assert.equal(errored.optimizedContent, null);
  assert.equal(canApplyOutcome(errored), false, "失败态不给三出口");
  assert.equal(applyOptimizeEvent(errored, done("e1", "LATE"), "e1"), errored, "失败后迟到的 done 忽略");
  assert.ok(!JSON.stringify(errored).includes("sk-"), "状态不得携带事件之外的任何原文");
  // 假凭据在运行时拼出：源码里不出现能被密钥扫描直接命中的字面量
  const fakeKey = ["s", "k", "-"].join("") + "abcDEF0123456789";
  const fakeQuery = ["api", "key"].join("_") + "=TopSecret1234";
  const dirty = `request failed: ${fakeKey} rejected; Authorization: Bearer abcDEF0123456789xyz; /v1?${fakeQuery}`;
  assert.ok(/sk-[A-Za-z0-9_-]{8,}/.test(dirty), "前置：测试串必须真的含密钥，避免断言空转");
  const clean = sanitizeErrorText(dirty);
  assert.ok(!/sk-[A-Za-z0-9_-]{8,}/.test(clean), "sk- 密钥必须被打码");
  assert.ok(!/Bearer\s+[A-Za-z0-9._~+/=-]{8,}/.test(clean), "Bearer 令牌必须被打码");
  assert.match(clean, /api_key=••••/, "query 里的 api_key 值必须被替换为打码符");
  assert.match(clean, /request failed/, "打码不得吞掉可读的错误说明");
  assert.equal(sanitizeErrorText("provider not configured"), "provider not configured", "普通文案原样保留");

  // ---------- 另存收藏载荷 ----------
  const payload = buildSaveAsFavoritePayload("clip-42", "OPTIMIZED", "structured");
  assert.equal(payload.favorite, 1, "favorite 必须为 1");
  assert.equal(payload.content, "OPTIMIZED");
  assert.equal(payload.metadata.provenance.source, "ai.prompt_optimizer");
  assert.equal(payload.metadata.provenance.presetId, "structured");
  assert.equal(payload.metadata.provenance.parentClipId, "clip-42", "parentClipId 必须精确指向原条目");
  assert.deepEqual(Object.keys(payload).sort(), ["content", "favorite", "metadata"], "载荷不夹带其他字段");

  // ---------- 静态接线 ----------
  const panel = readFileSync(join(root, PANEL), "utf8");
  for (const [action, text] of [
    ["copy", "直接复制"],
    ["save-favorite", "另存为新条目并永久收藏"],
    ["replace-draft", "替换草稿（进 Diff）"],
  ]) {
    assert.ok(panel.includes(`data-action="prompt-optimizer:${action}"`), `缺少出口 data-action: ${action}`);
    assert.ok(panel.includes(text), `缺少出口文案: ${text}`);
  }
  assert.match(panel, /const applicable = canApplyOutcome\(run\)/, "三出口必须由 canApplyOutcome 把关");
  assert.match(panel, /\{applicable \? \(/, "三出口区块必须受 applicable 条件渲染");
  const commands = [...panel.matchAll(/\binvoke(?:<[^>]*>)?\(\s*"([a-z_]+)"/g)].map((match) => match[1]).sort();
  assert.deepEqual(
    [...new Set(commands)],
    ["prompt_optimize_cancel", "prompt_optimize_inspect", "prompt_optimize_list_presets", "prompt_optimize_start"],
    "面板只能调用契约内 4 个命令，不得直接写回 / 更新原条目",
  );
  assert.equal(commands.length, 5, "inspect / list_presets / start 各 1 次，cancel 2 次（停止按钮 + 切条目清理）");
  assert.match(panel, /invoke<boolean>\("prompt_optimize_cancel", \{ requestId: active\.requestId \}\)/, "停止生成必须按 requestId 取消");
  assert.match(panel, /new Channel<PromptOptimizeEvent>\(\)/, "流式事件必须走 Channel");
  assert.match(panel, /invoke<string>\("prompt_optimize_start", \{ req, onEvent \}\)/);
  assert.match(
    panel,
    /applyOptimizeEvent\(prev, event, activeRequestRef\.current\?\.requestId \?\? null\)/,
    "事件必须按活动 requestId 过滤后才能进状态",
  );
  assert.match(panel, /if \(!active \|\| active\.clipId !== clipId\) return;/, "切条目只取消旧条目的请求");
  assert.match(panel, /event\.key !== "Escape"/, "Esc 关闭 / 取消");
  assert.match(panel, /motion-reduce:/, "动效必须遵守 reduced-motion");
  assert.equal(
    (panel.match(/String\(error\)/g) ?? []).length,
    (panel.match(/sanitizeErrorText\(String\(error\)\)/g) ?? []).length,
    "所有 String(error) 必须经 sanitizeErrorText 脱敏后才能展示",
  );
  // 零明文 API key
  for (const pattern of [
    /sk-[A-Za-z0-9_-]{12,}/,
    /Bearer\s+[A-Za-z0-9._-]{16,}/,
    /(api[_-]?key|secret|password|access[_-]?token)\s*[:=]\s*["'`][^"'`\s]{6,}/i,
  ]) {
    assert.ok(!pattern.test(panel), `面板不得含明文凭据: ${pattern}`);
  }
  // 单文件行数门禁（P2.5 要求 ≤ 300 行）
  for (const file of [CONTRACT, LOGIC, PANEL, SELF]) {
    const lines = readFileSync(join(root, file), "utf8").trimEnd().split("\n").length;
    assert.ok(lines <= 300, `${file} 必须 ≤ 300 行（当前 ${lines}）`);
  }

  console.log(
    "[unit] prompt-optimizer-ui checks passed (event flow, requestId race filter, cancel/error redaction, provenance, three exits, no plaintext key)",
  );
} finally {
  rmSync(outDir, { recursive: true, force: true });
}
