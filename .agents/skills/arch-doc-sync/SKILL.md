---
name: arch-doc-sync
description: 当修改 crates/clipforge-core 的 C ABI、MCP 工具、app_config Schema 或 plugin_hub 能力注册表时使用，确保 docs/CONTRACT_SPEC.md 与代码保持严格一致。
---

# 架构契约文档同步门禁（arch-doc-sync）

## 触发条件

凡改动以下任一位置，任务收尾前**必须**执行本流程：
- `apps/macos-native/Sources/CClipForgeCore/include/clipforge_core.h`
- `crates/clipforge-core/src/ffi*.rs`
- `crates/clipforge-core/src/mcp_registry.rs` / `mcp_clip_tools.rs`
- `crates/clipforge-core/src/app_config.rs`
- `crates/clipforge-core/src/plugin_hub.rs`

## 执行步骤

1. **提取真实符号与工具清单**（禁止凭记忆手写）：
   ```bash
   nm -gU crates/clipforge-core/target/release/libclipforge_core.a | grep " _clipforge_core_" | sort
   printf '{"jsonrpc":"2.0","id":1,"method":"tools/list"}\n' | crates/clipforge-core/target/release/clipforge-mcp --config /tmp/cf-doc-check.json
   ```
2. **同步更新 `docs/CONTRACT_SPEC.md`**：
   - C ABI 导出数量与分组清单
   - MCP 工具数量与名称列表（按字典序）
   - `app_config.json` 顶层字段与默认值
   - `plugin_hub` 能力域与所需系统权限
3. **验证无漂移**：
   - 确认 `cargo test` 与 `swift test` 中对应的工具数量断言与 `docs/CONTRACT_SPEC.md` 完全一致。
   - 若为破坏性接口变更，在 `docs/ADRs/` 追加一条简短 ADR（背景 / 决定 / 回滚路径）。
