# Changelog

All notable changes to ClipForge are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/); versions follow the bundle's `CFBundleShortVersionString`.

## 2.0.1 — SwitchHosts-grade Hosts, CLI & Perf (2026-12-29, branch `feat/macos-native-v2`)

### Added
- **Low-cost GitHub Releases auto-update** (`53e0293`): manifest-first check (`update-manifest.json`, avoiding GitHub REST API rate limits) with API fallback, streaming download, mandatory CryptoKit SHA-256 verification (fail-closed), `ditto` extraction, `CFBundleIdentifier` / version / `codesign` validation, and `~/.Trash` backup rollback swap. Includes `package-update-zip.sh`, `verify-auto-update-local.py` (6/6 PASS), and `.github/workflows/release-native.yml`.
- **SwitchHosts-grade Hosts plugin & MCP co-management** (`277c858`, `44f6b4f`):
  - Rust single-source `hosts.rs` + `hosts_groups.rs`: managed-block isolation (`# --- ClipForge Hosts START/END ---`), fail-closed validation, atomic write, 50 rolling backups + rollback, audit log (`human` / `mcp`).
  - `plugin_hub` **6 domains** (`hosts-plugin`), C ABI **48 symbols** (`clipforge_core_hosts_dispatch`), MCP **38 tools** (+7 `clipforge.hosts.*` with `group` summaries, filtering & group toggle).
  - One-time macOS authorization (`chown <uid>:wheel /etc/hosts && chmod 644`) with 1-click revoke (`root:wheel 644`) and passwordless `dscacheutil -flushcache`.
  - Standalone resizable `860×560` Hosts window (`HostsWindowController`), native 120Hz `NSTextView` syntax-tinted editor (`HostsCodeEditor`, selection `⌘/`, `⌘F`, `⌘S`), 300ms debounced live auto-apply, Agent mtime auto-sync, collapsible groups, and menu bar quick-switch submenu (`AppMain.swift`).
  - Extracted `Models/PrefsTab.swift` (bringing `DomainModels.swift` from 499 → 369 lines).
- **Pure-Rust CLI, `@clipforge/cli` package & Agent Skill** (`183d3fa`):
  - `~/.local/bin/clipforge` (**3.4 MB**, zero new deps, `--json` + exit codes): `hosts` (incl. `sync --file .clipforge/hosts.json --apply` & `init-project`), `tool <mcpName>` (all 38 tools), `clips`, `plugins doctor`, `config`, `version`.
  - Zero-dep `packages/clipforge-cli` (`clipforge` / `clipforge-hosts` bin aliases, 5.2 KB `.tgz`), canonical `.agents/skills/clipforge-hosts/SKILL.md`, and `scripts/install-cli.sh` (`--install-skill`, `--pack`, `--check`).
- **Single-command acceptance gate**: `apps/macos-native/scripts/verify-all-native.sh`.

### Performance
- **Panel zero-lag & top-right cleanup** (`f07198f`): hid 4 top-right extension circles behind `FloatingBarFlags.showsTopBarExtensions = false` (cutting live WindowServer backdrop blurs 5 → 2 and removing offscreen `.blur(radius: 8)` shadows), dropped `setFrame` animations (show `0.05s` GPU alpha / hide `0ms` instant), on-demand `invalidateShadow()`, tighter `DesignTokens` (`ease 0.12s` / `spring 0.14s`), `ClipboardWatcher` `0.12s → 0.30s` with timer `tolerance`, and O(1) row `OpenTargets` pre-filters.

### Verification snapshot
- `verify-all-native.sh`: **EXIT 0** · C ABI **48** · MCP E2E **86 / 86** (38 tools / 6 plugins) · `swift test` **218 / 218** · `cli_e2e` **4 / 4** · `verify-auto-update-local.py` **6 / 6** · 0 Swift warnings · `/Applications/ClipForge.app` **21 MB** (~**54.8 MB** fresh footprint).

## 2.0 — Native macOS (2026-12-27, branch `feat/macos-native-v2`)

Complete rewrite. The shipping app is now a pure Rust core wrapped by a native SwiftUI/AppKit shell. The Tauri v2 + React shell (`src/`, `src-tauri/`) is retired and kept only as read-only history.

### Architecture

- **Pure Rust core `crates/clipforge-core`** (`33c07bb`): zero `AppKit` / `SwiftUI` / `Tauri` / `tokio` / `reqwest` / `rquickjs` dependencies. Static `libclipforge_core.a` exposes **47 `extern "C"` symbols** (storage, config, presets, guard, translate, audit log, plugin doctor, MCP). Dependencies: `serde`, `serde_json`, `similar`, `rusqlite` (bundled).
- **Single-source MCP registry** (`mcp_registry.rs`): one sorted, deduped `tool_specs()` backs the stdio server, the FFI, and the in-app doctor. **31 tools**, no second copy. Count is asserted in lockstep by three test files.
- **Native shell `apps/macos-native`**: SwiftUI + AppKit `NSPanel`, statically linked to the core, `swiftLanguageMode(.v5)`, zero third-party runtime dependencies.
- **Retired**: Tauri WebView, React bundle, IPC, L2/L3 duplicate MCP registries, Tauri updater + `latest.json`.

### Bundle

- `dev.clipforge.native`, `CFBundleShortVersionString=2.0`, `LSMinimumSystemVersion=14.0`, `LSUIElement` (menu-bar agent, no Dock icon).
- `/Applications/ClipForge.app` is **19 MB**; resident physical footprint ~56 MB on fresh launch (vs. 166.5 MB for the optimized Tauri shell).
- `bundle-app.sh --install` (`074e06f`): requires the self-signed `"ClipForge Dev"` certificate, pins the designated requirement to `identifier "dev.clipforge.native"`, hardened runtime enabled. Stable CDHash means TCC grants survive every rebuild. Refuses to fall back to ad-hoc signing. Old `/Applications/ClipForge.app` and duplicate bundles are moved to `~/.Trash/` so only one instance holds the global hotkey.

### Clipboard

- Default `⌃V` global hotkey, switchable to `⌥Space` / double-tap right `⌥`, or a recorded custom combo with live conflict detection (`9fae16d`).
- Infinite-scroll `ClipFeedState` with stable anchor; five list-jank bottlenecks fixed (`75b2e34`).
- Spotlight search capsule + dynamic app-extension circles (show only enabled extensions; collapse smoothly while searching) + readable `⌥1–⌥4` Tag action bar & native SwiftUI `Menu`「更多 ▾」below search (`074e06f`, `93ea5dc`).
- Intuitive drill-down & row actions: `Space` moves focus into Companion and `Tab`/`⇧Tab` cycles preview/edit/optimize; row hover surfaces type-aware `safari` (`⌘O`), `folder` (`⌘O`), OCR, preview, and favorite buttons (`93ea5dc`).
- `全部` stays non-deletable, favorites collapse to a calm `★` filter icon, and user groups persist across restarts with right-click rename/delete and undo (`39813fa`, `93ea5dc`).
- Apple HIG two-column shortcut help card; `DispatchPreviewHeader` defaults collapsed to a single `查看输入 ▸` toggle so `DispatchResultCard` foregrounds clean protocol-tagged output (`93ea5dc`).
- `⌘O` open link / file with the system default app plus an "Open with" picker (`OpenTargets`, `a2aeff4`); `⌘⇧F` favorite.
- Full fidelity round-trip for text, HTML/RTF, images (PNG/TIFF with 240 px thumbnails), and file URLs (`cb4ff22`). `⇧↵` pastes plain text / path only.
- Single-click row selection with zero-delay (`RowTapTracker`, 0.28 s manual double-click) replacing stacked tap gestures that cost ~300 ms.
- Multi-select (`⌘Click` / `⇧↑↓` / `⇧Click` / `⌘A`), merge with 5 separators, batch favorite; favorites are protected from every delete / cleanup path.
- SQLite + FTS5 `clips.db`; soft delete to trash; retention cap; daily `VACUUM INTO` backups (7 kept); JSON import/export.

### Privacy

- `ConcealedType` / `TransientType` / `AutoGeneratedType` plus a credential-manager bundle-ID blacklist (`1Password`, `Bitwarden`, `KeePassXC`, Keychain Access) are never captured.
- 2 s fingerprint window blocks self-capture on write-back; `changeCount` dedupe.

### AI / Agent

- Local gateways auto-probed: Ollama `:11434`, LM Studio `:1234`, Magpie `:3425`; remote gateways configurable. API keys live only in Keychain `dev.clipforge.native.gateway-keys`; config stores a `keychainAccount` reference.
- 4+1 prompt presets (structured / concise / en_rewrite / custom + 4 transforms) defined once in Rust `presets.rs` and shared by every shell.
- `PromptProtocol` engine (`73fd155`), per-app rules (`per-app-rules`), content formatter with `{{var}}` capsule filling (`content-formatter-and-vars`), `TagGroupFunnelRules` engine (`75b2e34`).
- Native `TranslateGateway` absorbed from `tcn`: 4 configurable channels, bounded concurrency 6, single-flight, Edge + Google GTX 10-min stickiness; Rust-side cache and audit log.
- Manual update check via GitHub Releases API with semantic version compare; never auto-downloads.

### Security / TCC fixes for self-signed builds

- `73f11c8`: Accessibility auto-registration via prompt API and `~/Library/LaunchAgents` autostart fallback, because `SMAppService.mainApp` and `kAXTrustedCheckOptionPrompt` are unreliable for self-signed bundles.

### Data

- One-time read-only migration of the legacy DB (529 records, 50 favorites) with the file's bytes and mtime unchanged. Legacy `~/Library/Application Support/ClipForge/clipforge.sqlite` is opened `SQLITE_OPEN_READ_ONLY` + `PRAGMA query_only=ON` and is never written.
- v2 data lives in `~/Library/Application Support/ClipForgeNative/`.

### Tooling

- `apps/macos-native/scripts/verify-mcp-e2e.py`: isolated end-to-end MCP self-check — temp `HOME`, all four `CLIPFORGE_NATIVE_*` env vars redirected, 31-tool closed loop, sha256 proof that production DBs are untouched, temp dir moved to `~/.Trash/`. Result **75 / 75 PASS** after `clipf.search` required-`query` fix (`8578a6d`).
- `apps/macos-native/scripts/build-release-dmg.sh`: optional DMG build on top of the stable signing.

### Verification snapshot

- `cargo test` **61 / 61** · `swift test` **176 / 176** · `verify-mcp-e2e.py` **75 / 75** · 0 Swift warnings · `nm` confirms 47 C ABI symbols · `tools/list` confirms 31 tools.
- Verified live SSE streaming against local Magpie Sub gateway `sub2api-sensorsdata-13/glm-5.3-flash` (`http://127.0.0.1:3425/v1`): skipped 318 `reasoning_content` chunks, emitted 28 clean `content` chunks.
- `codesign --verify --deep --strict` passes on `/Applications/ClipForge.app`.

### Known issues

- `clipf.search` does not reject a missing `query` although its `inputSchema` marks it `required` (`mcp_clip_tools::clipf_search` uses `opt_str(...).unwrap_or_default()`). Tracked as the single failing check in `verify-mcp-e2e.py`.
- One file exceeds the 500-line cap: `Views/SettingsFunnelRulesSection.swift` (525 lines, untracked, owned by the concurrent `tag-group-funnel-rules` worker).
- `pnpm docs:map:check` fails on this branch because `docs/AGENT_MAP.md` has not been regenerated since `crates/` and `apps/` were added (`源码文件清单 漂移`). Run `pnpm docs:map` after the Swift workers finish.

### Not yet done (blocking a public 2.0 release)

- Apple Developer ID signing + notarization (currently stable self-signed `"ClipForge Dev"`).
- Sparkle 2 auto-update (currently manual GitHub Releases check only).
- Windows shell on top of the same core.

## 0.1.0 — 2026-07-03 (Tauri, retired)

- Initial Tauri v2 + React desktop application.
- Local clipboard capture, search, copy-back, favorites, soft delete, cleanup.
- SQLite persistence and cursor-based query flow.
- Quick panel, settings window, status-bar menu, macOS `Control + V` shortcut.
- Service contracts for sync, import/export, and MCP integration (`clipf.*`, 10 tools).
- Superseded by 2.0; kept for history only.
