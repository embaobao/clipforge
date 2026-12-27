# Tasks: stable-signing-and-agent-last-mile

## 立即修复（永久签名 + 单 App 收敛）
- [x] 更新 `apps/macos-native/scripts/bundle-app.sh`：强制使用 `"ClipForge Dev"` 证书 + hardened runtime + 固定 designated requirement（`identifier "dev.clipforge.native"`），缺失证书直接报错不降级 ad-hoc
- [x] 支持一键原地安装到 `/Applications/ClipForge.app`（`--install` 原子更新 + `touch`/`lsregister -f` 刷新图标缓存），保持本机仅存一个常驻 App 且恒定最新
- [x] 退役老版 Tauri `/Applications/ClipForge.app`（`app.clipforge.desktop`）：卸载并移入废纸篓 `~/Library/LaunchAgents/ClipForge.plist`、移入废纸篓老 `/Applications/ClipForge.app`、`tccutil reset All app.clipforge.desktop`；保留 `~/Library/Application Support/ClipForge` 只读冷备
- [x] 验收签名：`codesign -dvvv` 确认 `Authority=ClipForge Dev` & `flags=0x10000(runtime)`、`codesign -d -r-` 确认固定 `designated => identifier "dev.clipforge.native"`（已装 `/Applications/ClipForge.app`，PID `42928`）

## 后续「剪贴板 → Agent 最后一米」演进（已全部落地验收）
- [x] M2：剪贴板内容一键「生成新快捷提示词」（`PromptDraftGenerator.swift` 启发式 0ms + 默认网关 AI JSON 生成回退校验，`AppModel+PromptProtocol.swift` 接线，单测全绿）
- [x] M3：外部 Agent 会话直达（`AgentLauncherRunner.swift` 零 shell 安全参数数组拉起 Codex / Claude Code / Antigravity / VS Code / Cursor / 浏览器，GitHub URL 自动生成仓库/PR 分析提示词；`OpenWithControls.swift` 与 `ClipRowView` 全条目右键接线，单测全绿）
- [x] M4：按多选 / 时间窗聚合最近剪贴板 → 一键生成任务进度 / 项目信息总结（`ClipInsightsView.swift` + `InsightsWindowController.swift`，自动跳过敏感项并计数，直达顶部第 4 颗扩展圆钮「洞察与进度」）
- [x] M5：纯本地离线习惯洞察（`ClipInsightsView.swift`：高频应用/类型分布/报错热点/重复片段一键沉淀为提示词与漏斗规则建议）
