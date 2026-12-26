# Proposal: stable-signing-and-agent-last-mile

## 一、立即修复：永久稳定签名与单 App 收敛（`bundle-app.sh`）

### 根因
- 钥匙串已存在老版本创建的本地自签证书 **`"ClipForge Dev"`**（SHA-1: `A8259FE3EE757343B23A382A5B7BD98A4CE390E6`）。
- 老版 [scripts/build-mac-release.sh](../../../scripts/build-mac-release.sh) 通过固定证书 + `--requirements "=designated => identifier \"...\""` 解决了每次重编 `CDHash` 变化导致 macOS TCC（辅助功能 / 提醒事项 / 屏幕录制）授权失效的问题。
- 新版 [apps/macos-native/scripts/bundle-app.sh](../../../apps/macos-native/scripts/bundle-app.sh) 仍使用 `codesign --force --deep --sign -`（ad-hoc），导致每次 rebuild 随机生成新 `CDHash`，授权后依然提示无权限。

### 方案
1. 升级 `apps/macos-native/scripts/bundle-app.sh`：
   - 强制使用 `"ClipForge Dev"`（可通过 `CLIPFORGE_SIGN_IDENTITY` 显式覆盖；找不到证书直接报错退出，**绝不静默降级为 ad-hoc**）。
   - 加入 `--options runtime --timestamp=none --identifier dev.clipforge.native --requirements '=designated => identifier "dev.clipforge.native"'`。
   - 提供 `--install` 选项（或 `install-app.sh`）：原子替换安装到 `/Applications/ClipForge.app`，本机仅保留这一份常驻 App 并保持最新。
2. 退役老版 Tauri `/Applications/ClipForge.app`（`app.clipforge.desktop`）：
   - 老 App 本体与 `~/Library/LaunchAgents/ClipForge.plist` 移入废纸篓（保留可回滚路径，不执行不可逆 `rm -rf`）。
   - 卸载老 LaunchAgent、清理老 `app.clipforge.desktop` TCC 授权记录（`tccutil reset All app.clipforge.desktop`）。
   - **保留** `~/Library/Application Support/ClipForge` 历史数据库只读冷备（避免丢失任何旧记录）。
3. 首次装入 `/Applications/ClipForge.app`（`dev.clipforge.native`）后仅需一次性授权辅助功能/提醒事项/屏幕录制；此后每次重编原地覆盖，**永不再弹窗重授**。

---

## 二、战略演进：「剪贴板 → Agent 最后一米」工具型 Agent 迭代蓝图

> 核心定位：**不是聊天工作台，而是用户到真正使用 Agent 之间的「最后一米懒人帮手」。**
> 统一输入口仍是剪贴板（`⌃V` 打开即看最近复制 + 快速摘要 + 原内容 + 来源应用）。

### 5 条核心链路（按高频价值递进）

| 阶段 | 场景链路 | 用户体验（最小步数） | 复用底座 |
|---|---|---|---|
| **M1 · 正在收尾** | 复制 → `⌥1` 总结 / `⌥2` 优化 Agent 提示词 → 置顶新条目 / 详情回显 | 2 键闭环，零回填确认弹窗 | `floating-prompt-action-bar`、`prompt-shortcut-protocol` |
| **M2 · 内容生提示词 & 智能路由** | 基于选中内容 **「生成一条新提示词模板」**（自动抽 `{{变量}}`）；按类型智能推荐（GitHub URL / 报错 / 代码 / 文档） | 1 键把高频上下文沉淀为可复用提示词 | `PromptTemplateSpec`、`TemplateVariables` |
| **M3 · 一键唤起外部 Agent 开会话** | 复制 GitHub 链接 / 报错 / 提示词 → 直接拉起 **Codex / Claude Code / Cursor / VS Code / Antigravity / iTerm2**，自动带上项目路径或优化后的提示词参数打开会话 | 消除「切窗口→贴链接→打命令→补上下文」重复动作 | `OpenTargets` 参数模板（扩展 `{prompt}` / `{repo}` / `{url}`）、`ExternalDispatcher` |
| **M4 · 项目进度与总结自动化** | 多选或按时间窗聚合最近剪贴板（报错、PR、提交、会议碎片）→ 一键生成 **「任务进度周报 / 项目决策摘要 / 变更清单」** | 无需手动翻历史写总结，自动脱敏 + 结构化输出 | `MultiSelect`、`PromptTemplateSpec`、`output_guard` |
| **M5 · 个人复制习惯与效率洞察** | 完全本地离线统计（不上传）：高频复制来源、重复粘贴片段、常报错命令/模块、可沉淀为快捷模板的候选词 → 给出 **「建议新建的快捷提示词 / 规则」** | 越用越懂你，把重复劳动自动转成 1 键指令 | Rust SQLite FTS5、`AppRules`、`PromptTemplateStore` |

### 架构原则
- **所有分析默认本地优先 / 脱敏先行**（敏感 Token 绝不送出，绝不写入错误文本到剪贴板）。
- **单源可插拔**：外部 Agent 启动器、提示词模板协议、未来开源 Todo Provider 全部走统一声明式注册表，不在 `MainPanel` 堆砌按钮。
- **单一常驻 App**：`/Applications/ClipForge.app`（`dev.clipforge.native`，固定 `"ClipForge Dev"` 签名）作为唯一安装与自启目标。
