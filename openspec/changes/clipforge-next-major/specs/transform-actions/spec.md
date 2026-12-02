# Capability: transform-actions

对选中/当前条目做确定性文本变换，单键轮换、失败原样返回。不含 AI 变换。

## ADDED Requirements

### Requirement: 变换纯函数
系统 SHALL 将每种变换实现为无依赖纯函数，签名 `(text: string) => string | null`；失败返回 null，不得抛异常。

#### Scenario: 空串与 Unicode
- GIVEN 输入为空串或含 Unicode 的文本
- WHEN 执行任一变换
- THEN 返回合法字符串或 null，不抛异常

### Requirement: 轮换与回退
系统 SHALL 以 X 键在「大小写 → Base64 → JSON Pretty/Minify → camel/snake」顺序轮换，⇧X 逆序。

#### Scenario: 正向轮换
- GIVEN 当前变换为「无」，文本为 `hello_world`
- WHEN 用户按 X 一次
- THEN 文本变为 `HELLO_WORLD`

#### Scenario: 逆向回退
- GIVEN 当前变换为「Base64」
- WHEN 用户按 ⇧X 一次
- THEN 回到「大小写」变换结果

### Requirement: 失败降级
系统 SHALL 在变换失败时原样粘贴输入并记录 warning，不得阻塞后续操作。

#### Scenario: 非法 JSON
- GIVEN 当前项为 `not json`
- WHEN 轮换到 JSON Pretty
- THEN 原样粘贴 `not json`，日志出现 warning

### Requirement: 成组批量粘贴
系统 SHALL 支持把多条标记折叠为一组，按标记顺序批量粘贴；复用现有 selectedIds 与 aggregate 格式引擎。

#### Scenario: 三条按序粘贴
- GIVEN 用户依次标记 A/B/C 三条并折叠成组
- WHEN 执行粘贴
- THEN 输出顺序为 A、B、C，分隔符遵循当前 aggregate 格式设置
