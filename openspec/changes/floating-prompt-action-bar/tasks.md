# Tasks: floating-prompt-action-bar

> 前置依赖：等待当前 `task-986`（`native-v2-quick-flow`）验收结束后，立刻派发 **`omp --model auto/glm-5.4 --thinking max`** 实施本清单。

## 实施清单

- [x] 新增独立悬浮玻璃 `NSPanel` **`FloatingActionBarPanel`**（`Windows/FloatingActionBarController.swift` + `Windows/PanelManager+ActionBar.swift` + `Views/FloatingActionBarView.swift`）：**严格参考 macOS 27 聚焦搜索视觉**——左侧 `46pt` 胶囊搜索栏 + 右侧 `gap = 8pt` **默认常显 4 颗 `46×46pt` 圆形玻璃图标钮**（激活态苹果蓝 `#0071E3` + 白 SF Symbol），紧贴 `MainPanel` 正上方 `8pt`（顶部溢出自动翻至下方），无黑框、跟随移动与显隐、焦点与失焦共融、`reduceMotion` 兼容
- [x] 从 `MainPanelView.swift` 内部移除 `SmartActionStrip` 与冗余搜索框占位，将全部垂直空间归还给列表
- [x] 重构 `Services/SpotlightActionBarLogic.swift` & `Services/CommonTemplates.swift`：
  - 将 **`⌥1` 总结提炼**（关键结论/要点/风险/待办/缺失信息）与 **`⌥2` 优化 Agent 提示词**（结构化：目标/背景与约束/具体要求/验收标准，保留路径/命令/`{{变量}}`）设为最高频置顶入口
  - `⌥3` / `⌥4` 根据内容类型自动匹配智能建议（脱敏预览/诊断/打开 ⌘O/去跟踪参数/OCR/翻译/格式化/提炼待办）
  - **上下文感知拼装**：自动结合 `previousApp`（应用名）、内容类型与用户当前搜索/补充词，动态调整给 Agent 施工的提示词指令
- [x] **极速无回填闭环**：触发 `⌥1`/`⌥2` 或点圆形按钮 → 立即流式生成 → 校验通过后 **直接作为新条目置顶插入剪贴板列表（原条目保留在下一行，绝不丢失！）** 并同步写入系统剪贴板、可直接键入原应用；省略冗长回填确认步骤（仍支持 `⌘R` 重生成新版本）
- [x] 设置页「AI 助手与模板」置顶突出「总结提炼」与「优化 Agent 提示词」可视化微调入口（无脚本术语）
- [x] 补充单元测试：`SpotlightActionBarTests` 12/12 通过（上/下翻转定位、`⌥1`/`⌥2` 置顶与智能槽位、上下文感知 Agent 提示词拼装及占位符保护）
- [x] 验收门禁：`swift build && swift test`（144/144）&& `swift build -c release`、`bundle-app.sh --install`、`codesign --verify --deep --strict`、全文件 `≤ 500` 行、0 Swift warnings、重启 `/Applications/ClipForge.app`（PID `42928`）实测 `vmmap` `54.9 MB` 与老库零修改
- [x] 同步勾选本清单并推送 `origin/feat/macos-native-v2`

## 实机截图反馈修复（2026-12-27）
- [x] 修复悬浮条与主面板粘贴重叠：改传最终 `anchorFrame` + `isEntering` 0.18s 防打断锁 + `gap = 12` + `outset = 10` + 取消整窗 `masksToBounds` 裁切 + 胶囊与 4 颗圆钮各自独立柔和 Liquid Glass 阴影
- [x] 修复第 1 条按 `↑` 跳走失踪：首条稳停并滚回可见区（末页末条同理），`PagingAndShortcutTests` 新增回归测试（全量 `151/151`）
- [x] 移除主面板顶部 `Todo` 分组 Tab（仅隐藏不删历史数据），数字键分组同步改为 `filterIDs`
- [x] 苹果同心圆角与丝滑动画打磨：`rWindow` 升至 `22pt`、分隔 `+` 与 `?`/`⚙`、选中态 `easeSnappy` 过渡
