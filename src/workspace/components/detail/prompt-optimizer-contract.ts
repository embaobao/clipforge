/** 提示词优化契约（design.md §3 的 TS 镜像）：类型为 camelCase，与 Rust `prompt_optimizer` serde 字段 1:1 对齐；
 *  另含内置预设的本地只读兜底元数据。边界：Rust 为唯一事实源，改契约须两侧同步；本文件零运行时依赖。 */

/** 预设类别：optimize = 提示词优化（4+1），transform = 单次剪贴板原子变换。 */
export type PromptPresetKind = "optimize" | "transform";

/** 单个预设 / 变换动作的元数据（`prompt_optimize_list_presets` 返回项）。 */
export type PromptPreset = {
  id: string;
  label: string;
  description: string;
  kind: PromptPresetKind;
  systemPrompt: string;
  supportsCustomInstruction: boolean;
};

/** 疑似敏感凭据命中：只带脱敏预览与偏移，绝不含明文。 */
export type SecretMatch = { kind: string; maskedPreview: string; offset: number };

/** `prompt_optimize_inspect` 报告：本地零成本检查，不上传任何内容。 */
export type PromptInspectReport = { placeholders: string[]; secrets: SecretMatch[]; totalChars: number };

/** `prompt_optimize_start` 入参。requestId 由调用方预生成，才能在首个事件到达前建立竞态过滤基准。 */
export type PromptOptimizeRequest = {
  requestId?: string;
  clipId?: string;
  content: string;
  presetId: string;
  customInstruction?: string;
  providerId?: string;
  redactBeforeSend?: boolean;
};

/** 流式事件（Rust `#[serde(tag = "type")]` 标签联合镜像）。error 只带脱敏 safeMessage，绝不含 API Key / 凭据 / 堆栈；
 *  cancelled 仅带 requestId（design.md 未列其字段，作为取消终态补充）。 */
export type PromptOptimizeEvent =
  | { type: "started"; requestId: string; model: string; presetId: string; sentChars: number; totalChars: number; truncated: boolean }
  | { type: "delta"; requestId: string; text: string }
  | { type: "done"; requestId: string; optimizedContent: string; durationMs: number; missingPlaceholders: string[] }
  | { type: "error"; requestId: string; code: string; safeMessage: string }
  | { type: "cancelled"; requestId: string };

/** 内置预设兜底清单：`prompt_optimize_list_presets` 失败 / 无 Rust 命令时用于展示，不可运行。
 *  id 与 design.md §3.2 固定一致；顺序即展示顺序（优化 4+1 在前，变换 4 项在后）。 */
export const DEFAULT_PROMPT_PRESETS: PromptPreset[] = [
  {
    id: "structured",
    label: "结构化",
    description: "按角色 / 任务 / 约束 / 输出格式 / 示例五段重排，补全缺失槽位",
    kind: "optimize",
    systemPrompt:
      "你是提示词工程师。把用户提示词按「角色、任务、约束、输出格式、示例」五个槽位结构化重写，缺失槽位按语义补全；保留全部 {{content}} 等占位符变量与代码块原样，不新增事实。",
    supportsCustomInstruction: false,
  },
  {
    id: "concise",
    label: "精简",
    description: "删除冗余与重复表述，保留全部约束与变量，压到最短",
    kind: "optimize",
    systemPrompt:
      "你是提示词工程师。在不丢失任何约束、占位符变量与示例的前提下删除冗余和重复表述，输出尽可能短的同义提示词。",
    supportsCustomInstruction: false,
  },
  {
    id: "en_rewrite",
    label: "英文重写",
    description: "改写为清晰直接的英文提示词，变量与代码块保持原样",
    kind: "optimize",
    systemPrompt:
      "You are a prompt engineer. Rewrite the user's prompt in clear, direct English while keeping every placeholder variable, code block and constraint unchanged.",
    supportsCustomInstruction: false,
  },
  {
    id: "code_debug",
    label: "代码调试向",
    description: "面向排错场景重排：目标、复现步骤、期望行为、环境约束",
    kind: "optimize",
    systemPrompt:
      "你是资深工程师。把提示词改写为代码排错请求：说明目标、复现步骤、期望行为、实际行为与环境约束，缺失信息用占位符标出，不臆造事实。",
    supportsCustomInstruction: false,
  },
  {
    id: "custom",
    label: "自定义",
    description: "按你的指令改写，支持 {{content}} 变量",
    kind: "optimize",
    systemPrompt:
      "你是提示词工程师。严格按用户的自定义指令改写提示词；指令中的 {{content}} 代表原文，未提及的部分保持原样。",
    supportsCustomInstruction: true,
  },
  {
    id: "summarize_todos",
    label: "摘要 / 待办",
    description: "压缩成要点摘要与可执行待办清单",
    kind: "transform",
    systemPrompt: "把内容压缩为要点摘要和可执行的待办清单，不添加原文没有的信息。",
    supportsCustomInstruction: false,
  },
  {
    id: "explain_error",
    label: "报错解释",
    description: "定位报错根因并给出修复步骤",
    kind: "transform",
    systemPrompt: "解释这段报错：定位根因、说明影响范围并给出可执行的修复步骤；信息不足时明确列出还需要什么。",
    supportsCustomInstruction: false,
  },
  {
    id: "explain_structured",
    label: "结构说明",
    description: "解释 JSON / SQL / 命令的结构与用途",
    kind: "transform",
    systemPrompt: "用通俗语言解释这段 JSON / SQL / 命令的结构、各字段或子句的用途与执行结果，保持原文不改写。",
    supportsCustomInstruction: false,
  },
  {
    id: "translate_zh_en",
    label: "中英翻译",
    description: "中文译英文、英文译中文，保持格式与占位符",
    kind: "transform",
    systemPrompt:
      "检测语言方向：中文译成英文，英文译成中文；保持原有格式、代码块与 {{content}} 等占位符原样。",
    supportsCustomInstruction: false,
  },
];
