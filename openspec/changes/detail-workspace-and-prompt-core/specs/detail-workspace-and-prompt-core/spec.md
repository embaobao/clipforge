## ADDED Requirements

### Requirement: Isolated Detail Workspace Window and Zero Main-Bundle Regression
The detail workspace MUST open in an on-demand `detail` window (`820x620` default, `680x520` minimum, destroyed on close) and MUST isolate editor, Markdown, syntax highlighting, and diff third-party libraries into the `detail` Vite entry bundle without increasing the resident `main` panel bundle.

#### Scenario: On-demand detail window lifecycle
- **WHEN** the user triggers detail view from a clip via `⌘E`, `D`, or the row action
- **THEN** the system opens or focuses the `detail` window with a single outer scroll container (no nested `max-h-64` double scrolling), and closing the window destroys its webview so resident memory returns to baseline.

#### Scenario: Main panel bundle isolation
- **WHEN** `pnpm build:web` compiles all Vite entries
- **THEN** CodeMirror 6, `streamdown` (or `react-markdown`), `shiki/core`, and `@git-diff-view/react` are only emitted in chunks loaded by the `detail` entry and are NOT statically imported by `main`.

### Requirement: Detail LRU Cache and Non-Destructive Hydration
Hydrating full clip details MUST NOT overwrite or trigger full re-renders of the main panel clip list state, and switching clips MUST avoid forced container remounts.

#### Scenario: Detail cache hit avoids list mutation
- **WHEN** the user opens a clip whose full payload is cached in the bounded LRU `detailCache` (capacity 32) or fetched via `get_clip_detail`
- **THEN** the detail workspace displays the cached or freshly hydrated content locally without calling `setClips` on the main panel list array, and prefetches adjacent previous/next clips in the background.

#### Scenario: Smooth mode and clip transitions
- **WHEN** the user switches between `view`, `edit`, and `diff` modes or navigates to another clip
- **THEN** the workspace updates without a `key={clip.id:mode}` forced unmount of the entire scroll container, uses GPU-only `transform`/`opacity` motion respecting `prefers-reduced-motion`, and memoizes Markdown parsing, JSON formatting, tag suggestions, and diff computation.

### Requirement: Cross-Platform Prompt Optimizer Core and Safe Outcomes
Prompt optimization logic (presets, placeholder verification, sensitive-data warning, SSE streaming, cancellation, and structured diffing) MUST live in a UI-agnostic Rust module (`src-tauri/src/prompt_optimizer/`) emitting a stable event contract reusable by both Tauri WebView and a future native macOS SwiftUI client via UniFFI or IPC.

#### Scenario: Streaming optimization with cancellation
- **WHEN** the user starts prompt optimization with one of the built-in presets (`structured`, `concise`, `en_rewrite`, `code_debug`, or `custom`)
- **THEN** the Rust core emits `started`, incremental `delta`, and terminal `done` or sanitized `error` events over a channel, and calling `prompt_optimize_cancel(requestId)` aborts the in-flight request without overwriting content after switching clips.

#### Scenario: Local placeholder and secret inspection before applying
- **WHEN** the user inspects or optimizes a prompt containing variables (`{{var}}`, `<tag>`, `$ENV`, `{key}`) or suspected secrets (`sk-...`, `Bearer ...`)
- **THEN** local zero-token inspection warns about suspected secrets before sending and highlights any placeholders dropped from the optimized output in the diff header.

#### Scenario: Three explicit non-destructive output exits
- **WHEN** prompt optimization produces a result
- **THEN** the UI offers three explicit actions—direct copy, save as a new clip pinned as a permanent favorite (`favorite = 1` with `ai.prompt_optimizer` provenance and `parentClipId`), or replace draft after diff confirmation—and MUST never silently overwrite the original clip history.
