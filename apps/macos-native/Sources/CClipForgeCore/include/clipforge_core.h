#ifndef CLIPFORGE_CORE_H
#define CLIPFORGE_CORE_H

#ifdef __cplusplus
extern "C" {
#endif

/// ClipForge 纯 Rust 核心的稳定 JSON C ABI。
/// 约定：接收 UTF-8 JSON 的 const char*，返回由 clipforge_core_string_free 释放的堆字符串；
/// 空指针、非法 UTF-8、非法 JSON 与内部 panic 一律返回 {"ok":false,"error":"..."}。

char *clipforge_core_version(void);
char *clipforge_core_compute_anchor(const char *json);
char *clipforge_core_inspect_prompt(const char *json);
char *clipforge_core_diff(const char *json);
char *clipforge_core_list_presets(void);
char *clipforge_core_parse_todos(const char *json);
char *clipforge_core_build_dispatch(const char *json);
char *clipforge_core_detect_agents(void);
char *clipforge_core_load_prompt_config(const char *json);
char *clipforge_core_save_prompt_preset(const char *json);
char *clipforge_core_delete_prompt_preset(const char *json);
char *clipforge_core_run_acp_prompt(const char *json);
char *clipforge_core_run_pi_prompt(const char *json);
/// 流式运行回调：`event_json` 为单个事件 JSON（phase / delta / done），只在调用期间有效。
typedef void (*clipforge_stream_callback)(void *ctx, const char *event_json);
char *clipforge_core_run_acp_stream(const char *json, clipforge_stream_callback callback, void *ctx);
char *clipforge_core_run_pi_stream(const char *json, clipforge_stream_callback callback, void *ctx);
char *clipforge_core_cancel_run(const char *run_id);
/// Agent Onboard 统一配置单源：读取 / 原子补丁更新 `app-config.json`，返回 `{ok, config, presets}`。
char *clipforge_core_load_app_config(const char *json);
char *clipforge_core_patch_app_config(const char *json);
/// 本地 Skills：只读扫描（深度 ≤2）与安装为模板（返回 config / presets / installed）。
char *clipforge_core_scan_skills(const char *json);
char *clipforge_core_install_skills(const char *json);
/// 输出反吐校验：返回 `{ok, validation}`，绝不回显完整密钥。
char *clipforge_core_validate_output(const char *json);
/// 标准 MCP 注册表与 JSON-RPC 2.0 分发（与 stdio `clipforge-mcp` 同源）。
char *clipforge_core_mcp_list_tools(void);
char *clipforge_core_mcp_handle(const char *json);
/// 剪贴板存储与老版只读迁移（`~/Library/Application Support/ClipForge/clipforge.sqlite` 只读读取，绝不写老库）。
/// `clips_init`：`{"dbPath"?,"legacyPath"?}` -> `{ok, imported, total, favorites, alreadyImported}`。
char *clipforge_core_clips_init(const char *json);
/// `clips_list`：`{"dbPath"?,"query"?,"tag"?,"favoriteOnly"?,"groupId"?,"priorityFavorite"?,
/// "priorityIds"?,"priorityGroupId"?,"priorityGroupTag"?,"limit"?,"offset"?}` -> `{ok, total, clips:[NativeClip]}`。
char *clipforge_core_clips_list(const char *json);
/// `clips_upsert`：`{"dbPath"?,"content","appName"?,"kind"?,"url"?,"tags"?,"isSensitive"?}` -> `{ok, clip, inserted}`。
char *clipforge_core_clips_upsert(const char *json);
/// `clips_set_favorite`：`{"dbPath"?,"id","favorite"}` -> `{ok}`。
char *clipforge_core_clips_set_favorite(const char *json);
/// `clips_set_tags`：`{"dbPath"?,"id","tags"}` -> `{ok}`。
char *clipforge_core_clips_set_tags(const char *json);
/// `clips_update_content`：`{"dbPath"?,"id","content"}` -> `{ok}`。
char *clipforge_core_clips_update_content(const char *json);
/// `clips_delete`：`{"dbPath"?,"id"}` -> `{ok, deleted, reason?}`。
char *clipforge_core_clips_delete(const char *json);
/// `clips_set_group`：`{"dbPath"?,"id","groupId"?}` -> `{ok}`。
char *clipforge_core_clips_set_group(const char *json);
/// 回收站列表：`{"dbPath"?,"limit"?,"offset"?}` -> `{ok, total, clips:[NativeClip]}`。
char *clipforge_core_clips_trash_list(const char *json);
/// 从回收站恢复：`{"dbPath"?,"id"}` -> `{ok, restored}`。
char *clipforge_core_clips_restore(const char *json);
/// 清空回收站（收藏豁免）：`{"dbPath"?}` -> `{ok, purged}`。
char *clipforge_core_clips_empty_trash(const char *json);
/// 清理超额与过期条目：`{"dbPath"?,"maxItems"?,"retentionDays"?}` -> `{ok, softDeleted, hardDeleted}`。
char *clipforge_core_clips_cleanup(const char *json);
/// 导出未删除条目 JSON：`{"dbPath"?,"outputPath"?}` -> `{ok, json, path, count}`。
char *clipforge_core_clips_export_json(const char *json);
/// 导入条目 JSON（按内容哈希去重）：`{"dbPath"?,"json"}` -> `{ok, imported, skipped}`。
char *clipforge_core_clips_import_json(const char *json);
/// 生成每日 SQLite 备份并轮转：`{"dbPath"?,"backupDir"?,"keepCount"?}` -> `{ok, path, kept, pruned}`。
char *clipforge_core_clips_backup(const char *json);
/// 内置本地 OpenAI 兼容网关清单 -> `{ok, gateways:[LocalGatewaySpec]}`。
char *clipforge_core_local_gateways(void);
/// 校验 URL 是否仅指向本机回环：`"http://127.0.0.1:11434/v1"` 或 `{"url":"..."}` -> `{ok, loopback, url}`。
char *clipforge_core_is_loopback_url(const char *json);
/// 翻译准备（策略 / 遮罩 / 包裹 / 缓存查询） -> `{ok, skip, ...}`。
char *clipforge_core_translate_prepare(const char *json);
/// 翻译收尾（译文守卫 / 占位符恢复 / 写缓存） -> `{ok, text, valid, ...}`。
char *clipforge_core_translate_finish(const char *json);
/// 追加一条脱敏审计日志：`{logDir?, entry:{...}}` -> `{ok, path}`。
char *clipforge_core_log_append(const char *json);
/// 读取最近审计日志与统计：`{logDir?, limit?, plugin?}` -> `{ok, entries, stats, count}`。
char *clipforge_core_log_recent(const char *json);
/// 能力插件体检：`{path?}` -> `{ok, total, enabledCount, needsPermission, configuredGateways,
/// localGateways, mcpToolTotal, plugins}`。
char *clipforge_core_plugins_doctor(const char *json);
/// 默认能力插件清单（clipboard / translate / llm / capture / ocr） -> `{ok, plugins}`。
char *clipforge_core_plugins_list(void);
/// Hosts 管理单入口：`{action:"status|list|upsert|toggle|delete|preview|apply|backups|rollback|validate", ...}` -> `{ok,...}`。
char *clipforge_core_hosts_dispatch(const char *json);
void clipforge_core_string_free(char *ptr);

#ifdef __cplusplus
}
#endif

#endif /* CLIPFORGE_CORE_H */
