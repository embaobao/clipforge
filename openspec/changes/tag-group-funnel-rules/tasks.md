# Tasks: tag-group-funnel-rules

- [x] 新增 `Services/TagGroupFunnelRules.swift`（377 行）：内置通用标准多标签规则（37 条：安全/形态/文件扩展名/路径/图片/11 常用应用/4 高频域名）、4 层漏斗评估引擎（`stopOnMatch` + 并集追加 + `removedAutoTags` 防回写）、自然语言规范渲染器与 JSON 协议导出（`TagGroupFunnelRulesTests` 6/6，全量 `164/164`）
- [x] 分组与标签持久化闭环：`TagGroupPersistence.swift`（`cf.userGroups`、`removedAutoTags` 两级上限收敛、`AITagSuggestionProvider` 预留协议）+ `AppModel+FunnelRulesHost.swift`（删分组回未分组、合并/摘标/清理空标签）
- [x] 采集热路径接线：`AppModel+Clips.swift` 后台入库前 0ms 运行 `TagGroupFunnelEngine.evaluate` 追加多标签并支持新条目「标签进组」（不覆盖手动分组）
- [x] 挂载设置页「分组、标签与漏斗规则」：`SettingsCenterView` `.groups` 分区挂载 `SettingsFunnelRulesSection`（漏斗分层/命中数预览/一键回填历史 + **「预览 AI 协议自然语言规范 / JSON」** + 分组 CRUD + 标签清理合并）
- [x] 验收门禁：`swift build && swift test`（176/176）&& `swift build -c release`、单文件 `≤ 500` 行、0 Swift warnings、重启 `/Applications/ClipForge.app`（PID `58327`）并推送 `origin/feat/macos-native-v2`
