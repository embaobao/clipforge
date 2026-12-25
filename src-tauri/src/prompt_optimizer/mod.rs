//! 提示词优化共享内核（prompt_optimizer 域）：内置预设模板、占位符/凭据守卫、行级结构化 diff、
//! OpenAI 兼容 SSE 流式适配与可取消运行器。React 壳与未来 SwiftUI 壳只消费同一套命令、事件与
//! 数据结构；当前挂在 Tauri crate 内，后续平移为 `crates/clipforge-core`。
//! 命令、事件 JSON Schema 与错误码契约见 `docs/PROMPT_OPTIMIZER_CONTRACT.md`。

pub(crate) mod commands;
mod diff;
mod guard;
mod presets;
mod runner;
mod stream;

#[cfg(test)]
mod tests;
