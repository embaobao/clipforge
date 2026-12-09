/**
 * 面板失焦收起、设置 Schema 对齐、死片段清理与按需窗口回归门禁。
 * 挂入 pnpm test:unit，防止：
 * 1) 前端 DEFAULT_SETTINGS 字段漏登记 Rust settings_json_schema（SETTINGS_SCHEMA_VALIDATION_FAILED）；
 * 2) hide 未清 PANEL_LAST_SHOWN_MS 导致幻影 blur 复活面板，或非主线程直调 AppKit hide；
 * 3) 全局外部点击/切应用监听未预装；
 * 4) 已删除的片段死入口或闲置预创建窗口回流。
 */
import fs from "node:fs";
import path from "node:path";

const root = process.cwd();
const read = (rel) => fs.readFileSync(path.join(root, rel), "utf8");

let failed = false;
function assert(condition, message) {
  if (!condition) {
    console.error(`[verify-panel-dismiss] FAIL: ${message}`);
    failed = true;
  }
}

// 1. TS DEFAULT_SETTINGS 全部顶层键必须存在于 Rust settings_json_schema()
const settingsModel = read("src/settings/settings-model.ts");
const settingsModRs = read("src-tauri/src/settings_service/mod.rs");
const defBlock = settingsModel.split("export const DEFAULT_SETTINGS")[1]?.split("};")[0] ?? "";
const tsKeys = [...defBlock.matchAll(/^\s{2}([a-zA-Z0-9_]+):/gm)].map((m) => m[1]);
assert(tsKeys.length >= 30, `无法解析 DEFAULT_SETTINGS 键（仅解析到 ${tsKeys.length} 个）`);
const missingInRust = tsKeys.filter((k) => !settingsModRs.includes(`"${k}"`));
assert(
  missingInRust.length === 0,
  `以下前端 DEFAULT_SETTINGS 键未在 Rust settings_json_schema 登记：${missingInRust.join(", ")}`,
);

// 2. 面板失焦收起与防复活契约
const positionRs = read("src-tauri/src/window/position.rs");
const libRs = read("src-tauri/src/lib.rs");

const hideFadeBody = positionRs.split("fn hide_panel_with_native_fade")[1]?.split("fn show_floating_window_by_label")[0] ?? "";
assert(
  hideFadeBody.includes("PANEL_LAST_SHOWN_MS.store(0") &&
    hideFadeBody.indexOf("PANEL_LAST_SHOWN_MS.store(0") < hideFadeBody.indexOf("panel.resign_key_window()"),
  "hide_panel_with_native_fade 必须在 resign_key_window 之前清零 PANEL_LAST_SHOWN_MS，防幻影 blur 复活",
);
assert(
  hideFadeBody.includes("run_on_main_thread"),
  "hide_panel_with_native_fade 必须把非主线程调用派发回主线程",
);

const hidePasteBody = positionRs.split("fn hide_panel_before_paste")[1]?.split("#[cfg(not(target_os = \"macos\"))]")[0] ?? "";
assert(
  hidePasteBody.includes("PANEL_LAST_SHOWN_MS.store(0") &&
    hidePasteBody.indexOf("PANEL_LAST_SHOWN_MS.store(0") < hidePasteBody.indexOf("panel.resign_key_window()"),
  "hide_panel_before_paste 必须在 resign_key_window 之前清零 PANEL_LAST_SHOWN_MS",
);

assert(
  positionRs.includes("addGlobalMonitorForEventsMatchingMask") &&
    positionRs.includes("NSWorkspaceDidActivateApplicationNotification"),
  "position.rs 必须注册全局外部点击与切应用收起监听",
);
assert(
  positionRs.includes("LAST_OUTSIDE_MOUSE_MS") && positionRs.includes("pressedMouseButtons"),
  "is_phantom_blur 必须排除外部鼠标点击与按下中的鼠标键",
);
assert(
  libRs.includes("window::ensure_outside_dismiss_monitors"),
  "lib.rs 必须在 configure_platform_quick_panel 启动阶段预装全局外部点击监听",
);
assert(
  libRs.includes("if is_panel_pinned() || !is_panel_shown_active()"),
  "lib.rs WindowEvent::Focused(false) 必须先校验 is_panel_shown_active() 防误复活",
);

// 3. 死片段入口不得回流
const topToolbar = read("src/clipboard/components/TopToolbar.tsx");
const quickMenu = read("src/clipboard/components/QuickCommandMenu.tsx");
const emptyState = read("src/clipboard/components/ClipboardEmptyState.tsx");
const zhCn = read("src/i18n/locales/zh-CN.json");
const enUs = read("src/i18n/locales/en-US.json");
assert(!topToolbar.includes("top-scope-snippets"), "TopToolbar 不得恢复禁用片段按钮");
assert(!quickMenu.includes("onCreateSnippet"), "QuickCommandMenu 不得恢复无效新建片段入口");
assert(!emptyState.includes("onCreateSnippet"), "ClipboardEmptyState 不得恢复无效新建片段入口");
assert(!zhCn.includes('"main.dock.snippets"') && !enUs.includes('"main.dock.snippets"'), "i18n 不得残留 main.dock.snippets");
assert(!zhCn.includes('"main.empty.createSnippet"') && !enUs.includes('"main.empty.createSnippet"'), "i18n 不得残留 main.empty.createSnippet");

// 4. 按需窗口与前端懒加载分包防回归
const tauriConf = JSON.parse(read("src-tauri/tauri.conf.json"));
const labels = (tauriConf.app?.windows ?? []).map((w) => w.label);
assert(
  labels.length === 1 && labels[0] === "main",
  `tauri.conf.json 只能预创建 main 窗口，当前：${labels.join(", ")}`,
);
const appTsx = read("src/App.tsx");
assert(
  /const ClipDetailRoute\s*=\s*lazy\(/.test(appTsx) &&
    /const AggregateRoute\s*=\s*lazy\(/.test(appTsx),
  "App.tsx 必须保持详情与聚合路由懒加载，防主包体积回弹",
);

// 5. 收藏永久保护、监听自愈与移除低质行内 hover 浮卡回归断言
assert(
  !libRs.includes("DROP TABLE IF EXISTS clips"),
  "lib.rs init_schema 严禁出现 DROP TABLE IF EXISTS clips，防止并发 SQLITE_BUSY 清空全部历史与收藏",
);
const watcherRs = read("src-tauri/src/clipboard/watcher.rs");
assert(
  watcherRs.includes("restarting_in_ms") && watcherRs.includes("should_skip_writeback_for"),
  "watcher.rs 必须保留自动重连守护循环与精确指纹写回抑制",
);
const previewTsx = read("src/clipboard/components/ClipboardContentPreview.tsx");
const trashRowTsx = read("src/clipboard/components/TrashRow.tsx");
assert(
  !previewTsx.includes("<AppTooltip") && !trashRowTsx.includes("<AppTooltip"),
  "ClipboardContentPreview / TrashRow 禁止恢复低质行内 AppTooltip hover 浮卡",
);

if (failed) {
  process.exit(1);
}
console.log(
  `[verify-panel-dismiss] passed (${tsKeys.length} settings keys synced, blur-dismiss/no-resurrection/snippet-cleanup/lazy-window gates ok)`,
);
