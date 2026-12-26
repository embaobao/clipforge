# Proposal: tag-group-funnel-rules

## 背景与目标（2026-12-27 拍板）

解决当前分组/标签增删改未闭环、规则难维护的问题，建立一套 **「通用标准多标签分类 + 漏斗式自动规则 + AI 协议自然语言规范预览」** 体系：
1. **多标签机制**：一条剪贴板条目可同时拥有多个维度的标签——**内容形态**（文本 / 链接 / 代码 / JSON / Markdown / SQL / 命令 / 报错 / 图片 / 文件 / 路径 / 颜色 / 邮箱 / 敏感）、**文件子类型**（文档 / 图片 / 视频 / 音频 / 压缩包 / 代码）、**常用应用**（白名单常用应用，可单独开关）、**域名/场景语义**（GitHub / 文档 / API 等）。
2. **漏斗规则（Funnel Rules）**：按从上到下的清晰优先级逐层匹配（① 安全脱敏 → ② 形态与文件/路径/图片 → ③ 常用应用与高频域名 → ④ 用户自定义规则），每条规则支持 `stopOnMatch`（命中后继续叠加多标签 vs 短路停止）。
3. **预览 AI 协议自然语言规范**：整套漏斗规则可一键生成 **清晰可读的自然语言规范描述**（同时附结构化 JSON 协议视图），既方便人眼审查维护，也可直接交给外部 Agent 读取/生成/校验规则。
4. **增删改全闭环 & 不打扰主面板**：
   - 分组 CRUD（新建 / 重命名 / 排序 / 删除）真正落盘持久化；**删分组不删剪贴板条目**（回到「未分组」）。
   - 标签 CRUD（新建 / 重命名全库同步 / 合并同义标签 / 删除仅摘除标记 / 清理零引用标签）。
   - 顶部主面板 Tab 仍**只保留最多 4 个用户分组**，绝不被自动多标签撑爆；多标签主要服务于搜索组合（`#文件 #代码` / `#GitHub #链接`）、规则漏斗与详情页标签条。

## 内置通用标准标签体系（参考 Raycast / Paste / Alfred / EcoPaste）

| 维度 | 默认标签（均支持单条启停/重命名/合并） |
|---|---|
| 安全 | `#敏感`（API Key / Token / JWT / Password / Private Key） |
| 形态 | `#文本`、`#链接`、`#代码`、`#JSON`、`#Markdown`、`#SQL`、`#命令`、`#报错`、`#图片`、`#文件`、`#路径`、`#邮箱`、`#颜色` |
| 文件扩展名 | 文档（pdf/doc/docx/md/txt）、表格（xls/xlsx/csv）、演示（ppt/pptx）、压缩包（zip/tar/gz/7z）、音视频（mp4/mov/mp3/wav）、图片（png/jpg/webp/svg） |
| 常用应用（可开关） | `#Cursor`、`#VSCode`、`#iTerm2`、`#Terminal`、`#Safari`、`#Chrome`、`#Antigravity`、`#Finder`、`#微信`、`#Notion`、`#Figma` |
| 域名/场景 | `#GitHub`（github.com）、`#文档`（docs / developer.*）、`#设计`（figma.com）、`#协作`（linear.app / notion.so / slack.com） |

## 漏斗规则模型（`FunnelRule`）

- 字段：`id`、`name`、`layer`（1 安全 / 2 形态与媒体 / 3 应用与域名 / 4 自定义）、`enabled`、`stopOnMatch`、`priority`
- 条件（AND 组合，空条件忽略）：`contentKinds`、`fileExtensions`、`sourceApps`、`domains`、`keywords`、`regex`、`hasLocalPath`、`hasImage`、`isSensitive`
- 动作：`addTags: [String]`、`assignGroupID: String?`、`markSensitive: Bool`
- 自然语言渲染器：`FunnelRuleSpecRenderer.renderNaturalLanguage(rules:)` 输出结构化中文漏斗规范（含每层命中逻辑、动作与是否继续穿透）；`renderJSONProtocol(rules:)` 输出可交由 Agent / MCP 校验的标准 JSON Schema 载荷。

## 防覆盖铁律与 AI 扩展口

1. **内置规则完整闭环**：自动规则 **0ms 本地确定性执行**（零网络、零 Token），支持 **「标签进组」**（如 `#GitHub` / `#报错` / 常用应用规则命中后自动关联目标分组并追加多标签）；
2. 仅对用户**手动未移除**的自动标签做并集追加（不重复、不覆盖用户手动修改的分组）；
3. 修改或新建规则时提供 **实时试匹配命中计数**，用户显式点击「回填历史」才批量补标（带撤销）；
4. **预留 AI 智能打标 / 规则建议接口（默认关闭）**：通过独立协议槽位预留 `AITagSuggestionProvider`（输入脱敏摘要 + 现有词表，输出候选标签/分组建议，人工确认或显式开关开启后才生效，绝不后台偷耗 Token）。

## 关联文档

- [tasks.md](tasks.md)
- [../per-app-rules/proposal.md](../per-app-rules/proposal.md)
- [../prompt-shortcut-protocol/proposal.md](../prompt-shortcut-protocol/proposal.md)
