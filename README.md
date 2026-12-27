<p align="center">
  <img src="assets/brand/clipforge-banner.png" width="760" alt="ClipForge banner" />
</p>

<h1 align="center">ClipForge</h1>

<p align="center">
  A fast, local-first clipboard history and quick-paste tool for macOS.
  <br />
  Pure Rust core + native SwiftUI/AppKit shell. No Tauri, no WebView.
</p>

<p align="center">
  <img alt="Version" src="https://img.shields.io/badge/version-2.0-111111">
  <img alt="Platform" src="https://img.shields.io/badge/macOS-14%2B-111111">
  <img alt="Rust" src="https://img.shields.io/badge/core-Rust-DEA584">
  <img alt="Swift" src="https://img.shields.io/badge/shell-SwiftUI%2FAppKit-F05138">
  <img alt="Bundle" src="https://img.shields.io/badge/bundle-dev.clipforge.native-24C8DB">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-MIT-black"></a>
</p>

---

> **ClipForge v2 is a full rewrite.** The shipping app is a pure Rust core
> ([`crates/clipforge-core`](crates/clipforge-core)) wrapped by a native
> macOS SwiftUI/AppKit shell ([`apps/macos-native`](apps/macos-native)) and
> installed as `/Applications/ClipForge.app` (`dev.clipforge.native`).
> The previous Tauri v2 + React + TypeScript shell (`src/`, `src-tauri/`) is
> **retired** and kept in this repository only as a read-only historical
> reference. It is no longer built, shipped, or maintained.

## Why the rewrite

The Tauri shell carried a WebView, a React bundle, `tokio`, and `reqwest`.
The v2 core is a single static library with zero platform coupling, linked
directly into a native process. Measured on the same machine:

| | Tauri v1 shell | Native v2 |
| --- | --- | --- |
| Resident memory | 166.5 MB (after M0 optimization) | ~56 MB physical footprint (fresh launch) |
| Install size | DMG, tens of MB | **19 MB** `.app` |
| Startup surface | WebView + IPC + SQLite | One process, static `libclipforge_core.a` |
| AI / MCP surface | Two tool registries (L2 + L3) | **One** single-source MCP registry |

## Highlights

- **Fast quick panel**: `⌃V` global hotkey (custom-recordable), follows the
  mouse, compact high-density list with `1–9` badges, infinite scroll with a
  stable anchor.
- **Spotlight capsule + dynamic app-extension circles**: top search bar collapses right-side extension circles while searching; readable `⌥1–⌥4` Tag pills + native `Menu`「更多 ▾」sit right beneath search (`93ea5dc`).
- **Local-first storage**: SQLite + FTS5 in `clips.db`; soft delete to trash,
  favorites are protected from every cleanup path; daily `VACUUM INTO`
  backups (7 kept).
- **Rich clipboard fidelity**: text, HTML/RTF, images (PNG/TIFF), and file
  URLs round-trip correctly; `Vision` OCR is built in and offline.
- **Privacy by default**: `ConcealedType` and credential-manager bundle IDs are
  never captured; a 2 s fingerprint window blocks self-capture on write-back.
- **Local AI gateways**: Ollama / LM Studio / Magpie probed automatically;
  remote keys live only in the macOS Keychain (`dev.clipforge.native.gateway-keys`),
  config stores a `keychainAccount` reference — never a plaintext key.
- **Single-source MCP**: the same `tool_specs()` registry backs the stdio
  server, the FFI, and the in-app doctor. **31 tools**, no second copy.

## Quick start

```text
⌃V        Toggle the quick panel (default; switch to ⌥Space, double-tap ⌥, or record your own)
↵         Paste the selected item back
⌥1 / ⌥2   Action Tag bar: summarize / rewrite as Agent prompt
⌥3 / ⌥4   Floating bar: smart actions (follow the item's content type)
⌘O        Open link / file with the system default app (menu to pick another)
⌘⇧F       Favorite / unfavorite
⌘/        Full shortcut cheat sheet
```

First launch walks you through Accessibility (for paste-back), Reminders, and
Screen Recording via a drag-to-Finder onboarding window.

## Repository layout

```text
crates/clipforge-core/        Pure Rust core: storage, config, presets, guard,
                              translate pipeline, audit log, plugin hub,
                              MCP registry + stdio server, extern "C" ABI
apps/macos-native/
  Sources/ClipForgeNative/    SwiftUI/AppKit shell (Models / Services / Views / Windows)
  Sources/CClipForgeCore/     C header bridging the static library
  Resources/                  Info.plist, AppIcon.icns, menu-bar templates
  scripts/bundle-app.sh       Build + stable-sign (+ --install to /Applications)
  scripts/verify-mcp-e2e.py   Isolated end-to-end MCP self-check (31 tools)
src/, src-tauri/              RETIRED Tauri v2 shell — read-only history
docs/                         Contracts, MCP quick start, release, roadmap
```

## Build from source

Prerequisites: macOS 14+, Xcode command-line tools (Swift 6+), stable Rust.
The core must be built **before** the shell — `Package.swift` links
`crates/clipforge-core/target/release/libclipforge_core.a`.

```bash
cd crates/clipforge-core && cargo build --release
cd apps/macos-native && swift build -c release && swift test
```

### Bundle and install

```bash
bash apps/macos-native/scripts/bundle-app.sh            # → apps/macos-native/dist/ClipForgeNative.app
bash apps/macos-native/scripts/bundle-app.sh --install  # → /Applications/ClipForge.app (atomic replace)
```

`bundle-app.sh` **requires** the self-signed certificate `"ClipForge Dev"`
in your keychain and refuses to fall back to ad-hoc signing. The designated
requirement is pinned to `identifier "dev.clipforge.native"`, so the CDHash
stays stable across rebuilds and macOS TCC grants (Accessibility, Reminders,
Screen Recording) survive every update instead of being re-prompted. Override
the identity with `CLIPFORGE_SIGN_IDENTITY` if you rename the certificate.

## MCP for Agents

`clipforge-mcp` is a standalone stdio JSON-RPC 2.0 server built from the same
crate. It exposes the **31 single-source tools** listed in
[`docs/CONTRACT_SPEC.md`](docs/CONTRACT_SPEC.md) §3 — eight `clipf.*` clipboard
tools plus `clipforge.*` config, gateway, plugin, preset, group, skill,
translate, log, and output-validation tools.

```json
{
  "mcpServers": {
    "clipforge": {
      "command": "/absolute/path/to/crates/clipforge-core/target/release/clipforge-mcp"
    }
  }
}
```

Path isolation is env-driven and is what the e2e script relies on:
`CLIPFORGE_NATIVE_CONFIG`, `CLIPFORGE_NATIVE_DB`, `CLIPFORGE_NATIVE_LOG_DIR`,
`CLIPFORGE_NATIVE_TRANSLATE_DB`. Unset, they default under
`~/Library/Application Support/ClipForgeNative/`.

Full onboarding, response envelopes, and the Agent system prompt are in
[`docs/MCP_QUICK_START.md`](docs/MCP_QUICK_START.md).

## Data safety and isolation

| Path | Role |
| --- | --- |
| `~/Library/Application Support/ClipForge/clipforge.sqlite` | **Legacy DB, strictly read-only.** Opened with `SQLITE_OPEN_READ_ONLY` + `PRAGMA query_only=ON`; one-time import, never written. |
| `~/Library/Application Support/ClipForgeNative/` | v2 home: `clips.db`, `app-config.json`, `translate_cache.db`, `logs/events.jsonl`, `backups/`, `media/` |
| macOS Keychain `dev.clipforge.native.gateway-keys` | All API keys. Config only holds `keychainAccount` references. |

`bundle-app.sh` never writes to `crates/`, `src-tauri/`, or the legacy
directory. The e2e script runs `clipforge-mcp` with `HOME` pointed at a
temporary directory and verifies by sha256 that the production databases are
byte-identical before and after; the temp directory is moved to `~/.Trash/`,
not deleted.

## Verification gates

```bash
# Rust core (61 tests, 31-tool MCP count asserted in lockstep)
cd crates/clipforge-core && cargo test

# Native shell (0 warnings required)
cd apps/macos-native && swift build && swift test && swift build -c release

# End-to-end MCP: 31 tools, isolated HOME, production DBs proven untouched
python3 apps/macos-native/scripts/verify-mcp-e2e.py

# Signed bundle
bash apps/macos-native/scripts/bundle-app.sh
codesign --verify --deep --strict apps/macos-native/dist/ClipForgeNative.app
```

Project rules: ≤ 500 lines per file, Chinese doc comments on every public
symbol, zero Swift warnings. See [`AGENTS.md`](AGENTS.md) and
[`apps/macos-native/AGENTS.md`](apps/macos-native/AGENTS.md).

## Documentation

- [`docs/CONTRACT_SPEC.md`](docs/CONTRACT_SPEC.md) — C ABI (47 symbols), 31 MCP tools, plugin domains
- [`docs/MCP_QUICK_START.md`](docs/MCP_QUICK_START.md) — MCP stdio onboarding and tool reference
- [`docs/RELEASE.md`](docs/RELEASE.md) — signing, notarization, release checklist
- [`docs/PROPOSAL_ROADMAP.md`](docs/PROPOSAL_ROADMAP.md) — full proposal lineage and milestones
- [`docs/NATIVE_V2_DESIGN.md`](docs/NATIVE_V2_DESIGN.md) · [`docs/NATIVE_V2_EXECUTION_SPEC.md`](docs/NATIVE_V2_EXECUTION_SPEC.md)
- [`CHANGELOG.md`](CHANGELOG.md) · [`SECURITY.md`](SECURITY.md) · [`CONTRIBUTING.md`](CONTRIBUTING.md)

## Roadmap

- Apple Developer ID signing + notarization + Sparkle 2 auto-update
  (currently: stable self-signed `"ClipForge Dev"`, manual GitHub Releases
  update check)
- Windows shell on top of the same `clipforge-core` (zero platform coupling today)
- Agent "last mile": generate quick prompts from clipboard, external Agent
  session hand-off via `OpenTargets`

## License

ClipForge is released under the [MIT License](LICENSE).
