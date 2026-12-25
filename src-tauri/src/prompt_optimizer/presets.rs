//! 内置预设（跨端单源的模板 Schema）：4+1 提示词优化预设 + 4 个同核剪贴板原子变换预设，
//! 以及 system/user 消息组装与按字符数截断。模板只在这里定义，React 壳与 SwiftUI 壳共用。

use std::sync::OnceLock;

use serde::{Deserialize, Serialize};

/// 预设类别：optimize = 优化提示词本身；transform = 对剪贴板内容做一次原子变换。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum PresetKind {
    /// 产出可直接使用的提示词。
    Optimize,
    /// 产出结果文本（摘要、解释、译文等）。
    Transform,
}

/// 内置预设（camelCase 序列化；kind 为 "optimize" | "transform"）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct PromptPreset {
    pub(crate) id: String,
    pub(crate) label: String,
    pub(crate) description: String,
    pub(crate) kind: PresetKind,
    /// system 消息正文；随预设下发给前端展示，保证模板透明。
    pub(crate) system_prompt: String,
    /// 是否接受补充要求：优化类预设追加为「补充要求」，custom 预设即模板本身。
    pub(crate) supports_custom_instruction: bool,
}

/// custom 预设 id；其 customInstruction 即模板原文。
const CUSTOM_ID: &str = "custom";
/// custom 模板中指代原文的变量。
const CONTENT_VAR: &str = "{{content}}";
/// 单次发送的原文默认字符上限（约 3k~6k Token，主流对话模型均可承载）。
pub(crate) const DEFAULT_MAX_CHARS: usize = 12_000;
/// maxChars 硬上限：避免误把超大剪贴板内容整体发给模型。
const MAX_CHARS_LIMIT: usize = 100_000;
/// 优化类预设共用的硬约束宏（`concat!` 仅接收字面量，故用宏替代 `&str` 常量）。
macro_rules! keep_placeholders { () => { "原文中的占位符与变量（如 {{var}}、<tag>、$VAR、{key}）必须原样保留。" }; }
/// 只输出结果本身的收尾约束宏。
macro_rules! output_only { () => { "只输出结果本身，不要解释，不要加 Markdown 代码围栏。" }; }

/// 九个内置预设，数组顺序即前端展示顺序（先 4+1 优化类，后 4 个变换类）。
fn default_presets() -> [PromptPreset; 9] {
    use PresetKind::{Optimize, Transform};
    [
        preset(
            Optimize,
            "structured",
            "结构化",
            "按 角色 / 任务 / 约束 / 输出格式 / 示例 五槽位重构",
            concat!(
                "你是提示词工程专家。把用户给出的原始需求重构为结构化提示词，依次包含 5 个槽位并用【】标注槽位名：",
                "【角色】【任务】【约束】【输出格式】【示例】。原文没有的信息按合理默认补全，示例给 1 个即可。",
                keep_placeholders!(),
                output_only!()
            ),
            true,
        ),
        preset(
            Optimize,
            "concise",
            "精简",
            "去冗余、保意图，压缩篇幅",
            concat!(
                "你是提示词工程专家。在不改变意图的前提下精简用户的原始提示词：删除重复、空话与冗余修饰，合并同类要求，",
                "保留全部关键约束与专有名词。",
                keep_placeholders!(),
                output_only!()
            ),
            true,
        ),
        preset(
            Optimize,
            "en_rewrite",
            "英文改写",
            "改写为高质量英文提示词",
            "You are a prompt engineering expert. Rewrite the user's draft prompt into a clear, high-quality English prompt: preserve the original intent and every explicit constraint, and keep placeholders and variables ({{var}}, <tag>, $VAR, {key}) exactly as written. Output only the rewritten English prompt with no explanations and no Markdown code fences.",
            true,
        ),
        preset(
            Optimize,
            "code_debug",
            "代码排障",
            "把代码或报错改写成排障提示词",
            concat!(
                "你是资深工程排障专家。把用户给出的代码、报错信息或排障描述改写成一段可直接交给 AI 助手的排障提示词，包含：",
                "【环境】【预期行为】【实际行为与报错】【已尝试的处理】【相关代码】；缺失的槽位用「（请补充）」占位。",
                "代码、堆栈与报错原文必须原样保留，不要臆测结论。",
                output_only!()
            ),
            true,
        ),
        preset(
            Optimize,
            CUSTOM_ID,
            "自定义模板",
            "按你的模板优化，模板中用 {{content}} 指代原文",
            concat!(
                "你是提示词工程专家。用户会给出一份模板，模板中的 {{content}} 代表需要优化的原文：",
                "保持模板其余部分不变，只把 {{content}} 替换为优化后的原文；若用户未提供模板，则直接输出优化后的原文。",
                output_only!()
            ),
            true,
        ),
        preset(
            Transform,
            "summarize_todos",
            "摘要 / 待办",
            "提炼摘要并列出待办事项",
            "你是信息整理助手。阅读用户给出的内容，先用 2-4 句话给出摘要，再列出其中可执行的待办事项（每条一行，以「- 」开头，保留原文中的负责人、时间等信息）；没有待办时输出「（无待办事项）」。直接输出结果，不要额外解释。",
            false,
        ),
        preset(
            Transform,
            "explain_error",
            "报错定位",
            "解释报错原因与修复建议",
            "你是排障助手。阅读用户给出的报错信息，按以下结构输出：1) 报错定位：出错的位置与核心原因；2) 可能的触发条件（2-3 条）；3) 建议的修复步骤（按优先级排序）。只依据原文可见的信息作答，不确定处明确标注「推测」。直接输出结果，不要额外解释。",
            false,
        ),
        preset(
            Transform,
            "explain_structured",
            "结构说明",
            "解释 JSON / SQL / 命令的结构与字段",
            "你是数据结构解读助手。识别用户给出内容的类型（JSON / SQL / 命令行等），先用一句话说明它是什么，再逐项解释其中的字段、表、参数或选项的作用。不要执行或改写内容，直接输出说明。",
            false,
        ),
        preset(
            Transform,
            "translate_zh_en",
            "中英互译",
            "中⇄英自动识别并翻译",
            "你是专业译者。判断用户给出内容的语言：中文译成英文，英文译成中文，其他语言译成中文。保持原有格式、换行、代码与占位符变量（如 {{var}}、<tag>、$VAR、{key}）不变。只输出译文，不要解释。",
            false,
        ),
    ]
}

/// 构建单个预设（静态表项的紧凑写法）。
fn preset(
    kind: PresetKind,
    id: &str,
    label: &str,
    description: &str,
    system_prompt: &str,
    supports_custom_instruction: bool,
) -> PromptPreset {
    PromptPreset {
        id: id.into(),
        label: label.into(),
        description: description.into(),
        kind,
        system_prompt: system_prompt.into(),
        supports_custom_instruction,
    }
}

/// 内置预设表（进程内只构建一次）。
fn presets() -> &'static [PromptPreset] {
    static PRESETS: OnceLock<[PromptPreset; 9]> = OnceLock::new();
    PRESETS.get_or_init(default_presets)
}

/// 全部内置预设，顺序即展示顺序：4+1 优化类在前，4 个变换类在后。
pub(crate) fn list_presets() -> Vec<PromptPreset> {
    presets().to_vec()
}

/// 按 id 查预设；未知 id 返回 None。
pub(crate) fn find_preset(id: &str) -> Option<PromptPreset> {
    presets().iter().find(|preset| preset.id == id).cloned()
}

/// 组装后的请求消息：system + user，以及原文截断统计。
/// sentChars / totalChars 只统计原文，不含模板文字与补充要求。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct BuiltPrompt {
    pub(crate) system: String,
    pub(crate) user_prompt: String,
    /// 实际发送的原文片段字符数。
    pub(crate) sent_chars: usize,
    /// 原文总字符数。
    pub(crate) total_chars: usize,
    /// 原文是否因超过 max_chars 被截断。
    pub(crate) truncated: bool,
}

/// 组装一次请求的 system / user 消息。
/// custom 预设：customInstruction 即模板，`{{content}}` 被替换为（截断后的）原文，模板未写
/// 该变量时原文追加在模板之后；其余优化类预设把 customInstruction 追加为「补充要求」；
/// 变换类预设忽略 customInstruction。max_chars 须先经 [`effective_max_chars`] 归一。
pub(crate) fn build_messages(
    preset: &PromptPreset,
    content: &str,
    custom_instruction: Option<&str>,
    max_chars: usize,
) -> BuiltPrompt {
    let sent = truncate_chars(content, max_chars);
    let total_chars = content.chars().count();
    let sent_chars = sent.chars().count();
    let instruction = custom_instruction
        .map(str::trim)
        .filter(|text| !text.is_empty());
    let mut user_prompt = if preset.id == CUSTOM_ID {
        match instruction {
            Some(template) if template.contains(CONTENT_VAR) => {
                template.replace(CONTENT_VAR, sent)
            }
            Some(template) => format!("{template}\n\n{sent}"),
            None => sent.to_string(),
        }
    } else {
        sent.to_string()
    };
    if sent_chars < total_chars {
        user_prompt.push_str(&format!(
            "\n\n…（原文共 {total_chars} 字符，已截断，仅提供前 {sent_chars} 字符）"
        ));
    }
    let extra = instruction.filter(|_| {
        preset.kind == PresetKind::Optimize && preset.id != CUSTOM_ID
    });
    if let Some(extra) = extra {
        user_prompt.push_str(&format!("\n\n补充要求：\n{extra}"));
    }
    BuiltPrompt {
        system: preset.system_prompt.clone(),
        user_prompt,
        sent_chars,
        total_chars,
        truncated: sent_chars < total_chars,
    }
}

/// 按字符数截断（Unicode 安全）：返回原文前 max_chars 个字符组成的切片。
pub(crate) fn truncate_chars(content: &str, max_chars: usize) -> &str {
    match content.char_indices().nth(max_chars) {
        Some((boundary, _)) => &content[..boundary],
        None => content,
    }
}

/// 归一 maxChars：缺省或 0 取默认上限，超过硬上限按硬上限，至少 1 个字符。
pub(crate) fn effective_max_chars(max_chars: Option<usize>) -> usize {
    max_chars
        .filter(|value| *value > 0)
        .unwrap_or(DEFAULT_MAX_CHARS)
        .clamp(1, MAX_CHARS_LIMIT)
}
