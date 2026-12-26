# Tasks: tag-group-funnel-rules

- [x] 新增 `Services/TagGroupFunnelRules.swift`（377 行）：内置通用标准多标签规则（37 条：安全/形态/文件扩展名/路径/图片/11 常用应用/4 高频域名）、4 层漏斗评估引擎（`stopOnMatch` + 并集追加 + `removedAutoTags` 防回写）、自然语言规范渲染器与 JSON 协议导出（`TagGroupFunnelRulesTests` 6/6，全量 `164/164`）
- [ ] 分组与标签持久化闭环：分组 CRUD（新建 / 重命名 / 排序 / 删除回未分组）真正持久化，标签 CRUD（重命名全库同步 / 合并 / 删除摘标 / 清理空标签）闭环
- [ ] 采集热路径接线：`ClipboardWatcher` / `AppModel+Clips` 入库时 0ms 自动运行漏斗规则追加多标签（不覆盖手动分组与手动删掉的自动标签）
- [ ] 新增设置页「分组、标签与漏斗规则」分区：分组管理 + 标签清理合并 + 漏斗规则分层排序/开关/实时试匹配命中数/一键回填历史 + **「预览 AI 协议自然语言规范 / JSON」** 切换视图（支持一键复制给 Agent 校验优化）
- [ ] 验收门禁：`swift build && swift test && swift build -c release`、单文件 `≤ 500` 行、0 Swift warnings、重启 `/Applications/ClipForge.app` 并推送 `origin/feat/macos-native-v2`
