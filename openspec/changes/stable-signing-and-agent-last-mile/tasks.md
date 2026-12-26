# Tasks: stable-signing-and-agent-last-mile

## 立即修复（永久签名 + 单 App 收敛）
- [x] 更新 `apps/macos-native/scripts/bundle-app.sh`：强制使用 `"ClipForge Dev"` 证书 + hardened runtime + 固定 designated requirement（`identifier "dev.clipforge.native"`），缺失证书直接报错不降级 ad-hoc
- [x] 支持一键原地安装到 `/Applications/ClipForge.app`（`--install` 原子更新 + `touch`/`lsregister -f` 刷新图标缓存），保持本机仅存一个常驻 App 且恒定最新
- [x] 退役老版 Tauri `/Applications/ClipForge.app`（`app.clipforge.desktop`）：卸载并移入废纸篓 `~/Library/LaunchAgents/ClipForge.plist`、移入废纸篓老 `/Applications/ClipForge.app`、`tccutil reset All app.clipforge.desktop`；保留 `~/Library/Application Support/ClipForge` 只读冷备
- [x] 验收签名：`codesign -dvvv` 确认 `Authority=ClipForge Dev` & `flags=0x10000(runtime)`、`codesign -d -r-` 确认固定 `designated => identifier "dev.clipforge.native"`（已装 `/Applications/ClipForge.app`，PID `42928`）

## 后续「剪贴板 → Agent 最后一米」演进（按确认推进）
- [ ] M2：剪贴板内容一键「生成新快捷提示词」（AI 自动抽 `{{变量}}` + 推断 `delivery`）
- [ ] M3：外部 Agent 会话直达（`OpenTargets` 扩展 `{prompt}` / `{repo}` / `{url}`，预置 Codex / Claude Code / Antigravity / VS Code / Cursor / iTerm2 会话模板；复制 GitHub URL 一键拉起仓库分析/clone/总结）
- [ ] M4：按多选 / 时间窗聚合最近剪贴板 → 一键生成任务进度 / 项目信息总结
- [ ] M5：纯本地离线习惯洞察（高频重复片段 → 建议沉淀为快捷提示词 / 应用规则）
