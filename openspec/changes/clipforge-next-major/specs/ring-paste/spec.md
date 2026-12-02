# Capability: ring-paste

键盘优先的环形粘贴队列。按住修饰键连点循环键在最近条目间移动，松开即粘贴当前项；循环态内输入直接过滤。默认关闭，显式启用。

## ADDED Requirements

### Requirement: 环形循环触发
系统 SHALL 在 `ringPasteEnabled=true` 时，把「按住 ⌘ + 连点 V」识别为环形循环，而非多次独立粘贴。
命中时 SHALL 在最近 N 条（N=20）间按连点次数推进索引，到末尾回绕首项。

#### Scenario: 连点三次选中第三条
- GIVEN 环形模式开启，最近历史至少 3 条
- WHEN 用户按住 ⌘ 连点 V 三次
- THEN 当前项依次为第 1/2/3 条，不发生粘贴
- AND 松开 V 后粘贴第 3 条

#### Scenario: 超出上限回绕
- GIVEN 环形模式开启，最近历史 20 条
- WHEN 用户连点 V 21 次
- THEN 当前项回到第 1 条

### Requirement: 松开判定
系统 SHALL 以 150ms 作为「新一轮」阈值：松开后 150ms 内再次按下视为同一轮累加，超过则开始新一轮。

#### Scenario: 短间隔连按
- GIVEN 用户松开 V 后 100ms 再次按下
- THEN 循环索引继续推进，不重置

### Requirement: 循环内过滤
系统 SHALL 在循环态内把键入字符写入与面板搜索共用的 query，实时过滤候选；过滤结果变化时当前项索引 SHALL 重置为 0。

#### Scenario: 循环中输入文字
- GIVEN 环形模式激活，当前在第 5 条
- WHEN 用户键入 `ghp`
- THEN 候选收敛为匹配 `ghp` 的条目，当前项落在首条匹配项

### Requirement: 置顶优先
系统 SHALL 在循环中优先跳到置顶项，置顶上限 5，与现有 `favorite` 字段共用存储。

#### Scenario: 置顶项跳过
- GIVEN 第 8 条被置顶，当前在第 7 条
- WHEN 用户连点 V 一次
- THEN 当前项跳到第 8 条（置顶项）

### Requirement: 降级不崩
系统 SHALL 在环形热键与现有 V 分支冲突时记录 warning 并回退到原有单击 V 行为，不得崩溃或吞掉输入。

#### Scenario: 热键注册冲突
- GIVEN 环形热键注册失败
- WHEN 用户按 V
- THEN 执行原有粘贴逻辑，日志出现 warning
