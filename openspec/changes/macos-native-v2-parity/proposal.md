# Proposal: macos-native-v2-parity

## 背景与目标

基于 `feat/macos-native-v2` 分支（提交 `33c07bb`、`b81609b`），将 ClipForge 原生 macOS 客户端（SwiftUI + AppKit `NSPanel` + 纯 Rust `clipforge-core`）快速对齐老版 Tauri 全部主力能力，并融合 `aiThink2cn`（`tcn`）的翻译安全管线、缓存、轮转日志与单源插件注册机制，同时建立 `Doc-Driven` 契约与 Agent Skills 约束。

## 核心设计原则

1. **剪贴板核心优先**：默认仅开轻量主面板（跟随鼠标、`468×560`、Release 实测 footprint `45.3 MB` / RSS `31 MB`），`⌃V` 唤起、`1–9` 当前页速贴、真分页、克制分组、全局优先检索。
2. **数据零风险隔离**：老库 `~/Library/Application Support/ClipForge/clipforge.sqlite` 严格只读一次性迁移（529 条去重记录、50 条收藏 100% 保留），写入全部走 `ClipForgeNative/`。
3. **单源契约与零重依赖**：`clipforge-core` 不引入 `tokio` / `reqwest` / `rquickjs` / `AppKit`；网络、代理、Keychain、`Vision` OCR、`ScreenCaptureKit`、`SMAppService` 均由 Swift 宿主实现。
4. **安全与隐私底线**：敏感凭据仅存 Keychain；默认不采密码管理器与 `ConcealedType` 内容；回贴前输出校验防止污染剪贴板。

## 关联文档

- [docs/CONTRACT_SPEC.md](../../../docs/CONTRACT_SPEC.md)
- [apps/macos-native/AGENTS.md](../../../apps/macos-native/AGENTS.md)
- [.agents/skills/arch-doc-sync/SKILL.md](../../../.agents/skills/arch-doc-sync/SKILL.md)
- [.agents/skills/new-plugin/SKILL.md](../../../.agents/skills/new-plugin/SKILL.md)
