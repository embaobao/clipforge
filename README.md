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
| Resident memory | 166.5 MB (after M0 optimization) | ~55 MB physical footprint (fresh launch) |
| Install size | DMG, tens of MB | **21 MB** `.app` |
| Startup surface | WebView + IPC + SQLite | One process, static `libclipforge_core.a` |
| AI / MCP surface | Two tool registries (L2 + L3) | **One** single-source MCP registry (**38 tools**) |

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
- **Single-source MCP & CLI**: the same `tool_specs()` registry backs the stdio server (`clipforge-mcp`), the pure-Rust CLI (`~/.local/bin/clipforge`, 3.4 MB), the FFI (`48` symbols), and the in-app doctor. **38 tools** across 6 plugins, no second copy.
- **Built-in SwitchHosts-grade Hosts manager**: standalone resizable `860×560` window + menu bar quick-switch submenu, native 120Hz `NSTextView` editor (syntax tint, selection `⌘/`, `⌘F`, `⌘S`), 300ms live auto-apply, collapsible groups shared between Humans & Agents (`clipforge.hosts.*` / `clipforge hosts sync`), one-time macOS authorization with 1-click revoke, and managed-block isolation with 50 auto-backups.
- **Low-cost GitHub Releases auto-update**: static `update-manifest.json` first (avoids GitHub REST API rate limits) with CryptoKit SHA-256 fail-closed verification, `ditto` extraction, `codesign` & bundle ID check, and `~/.Trash` backup rollback.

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
  scripts/verify-all-native.sh Single-command full gate (Rust + ABI + MCP + Swift + 500-line)
  scripts/verify-mcp-e2e.py   Isolated end-to-end MCP self-check (38 tools)
  scripts/verify-auto-update-local.py Loopback $0 auto-update check (6/6)
packages/clipforge-cli/       Zero-dep @clipforge/cli npm wrapper + clipforge-hosts Skill
scripts/install-cli.sh        Build/install ~/.local/bin/{clipforge,clipforge-mcp} & Skill
.agents/skills/clipforge-hosts/ Canonical Agent Skill (SKILL.md)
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

## CLI & Agent Skill (project-level dependency)

```bash
# Install clipforge (3.4 MB) + clipforge-mcp + Skill to ~/.local/bin and ~/.agents/skills
bash scripts/install-cli.sh --install-skill --pack --check

# Use directly from any project repo
clipforge hosts init-project --group my-project
clipforge hosts sync --file .clipforge/hosts.json --apply --json
clipforge tool clipforge.plugins.doctor --json
```

Other repos can install the zero-dep `@clipforge/cli` wrapper via `pnpm add -D /path/to/clipforge/packages/clipforge-cli` (or the packed `dist/clipforge-cli-0.1.0.tgz`). See [`packages/clipforge-cli/README.md`](packages/clipforge-cli/README.md) and [`.agents/skills/clipforge-hosts/SKILL.md`](.agents/skills/clipforge-hosts/SKILL.md).

## MCP for Agents

`clipforge-mcp` is a standalone stdio JSON-RPC 2.0 server built from the same
crate. It exposes the **38 single-source tools** listed in
[`docs/CONTRACT_SPEC.md`](docs/CONTRACT_SPEC.md) §3 — eight `clipf.*` clipboard
tools plus `clipforge.*` config, gateway, plugin, preset, group, **hosts (7)**,
skill, translate, log, and output-validation tools.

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
# Single-command full gate (Rust + C ABI 48 + MCP 38 tools / 86 checks + Swift 218 + 500-line + safety)
bash apps/macos-native/scripts/verify-all-native.sh

# Local $0 auto-update loopback check (6/6)
python3 apps/macos-native/scripts/verify-auto-update-local.py

# Signed bundle
bash apps/macos-native/scripts/bundle-app.sh --install
codesign --verify --deep --strict /Applications/ClipForge.app
```

Project rules: ≤ 500 lines per file, Chinese doc comments on every public
symbol, zero Swift warnings. See [`AGENTS.md`](AGENTS.md) and
[`apps/macos-native/AGENTS.md`](apps/macos-native/AGENTS.md).

## Documentation

- [`docs/CONTRACT_SPEC.md`](docs/CONTRACT_SPEC.md) — C ABI (48 symbols), 38 MCP tools, 6 plugin domains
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
