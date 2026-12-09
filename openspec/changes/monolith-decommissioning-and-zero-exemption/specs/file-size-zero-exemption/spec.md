## ADDED Requirements

### Requirement: Zero-Exemption File Size Governance
The repository MUST NOT retain monolithic source files exceeding 500 lines, and `scripts/file-size-exemptions.json` MUST converge to an empty exemption list (`exempt: []`) once decommissioning completes.

#### Scenario: No source file exceeds 500 lines
- **WHEN** `pnpm test:unit` runs `scripts/verify-file-size.mjs` after decommissioning completes
- **THEN** every `.rs`, `.ts`, and `.tsx` source file under `src/` and `src-tauri/src/` is `<= 500` lines, `src-tauri/src/lib.rs` is `<= 400` lines, and `scripts/file-size-exemptions.json` contains zero exempt paths.

#### Scenario: Early warning before hitting the 500-line cliff
- **WHEN** any source file grows beyond `420` lines
- **THEN** `scripts/verify-file-size.mjs` emits a non-blocking warning prompting proactive domain splitting before the file reaches the `500`-line hard failure limit.

### Requirement: Behavior-Preserving Domain Decomposition
Decomposing `src-tauri/src/lib.rs`, `src/App.tsx`, `src/settings.tsx`, and near-limit modules MUST preserve all existing IPC command names, 41 MCP tool contracts, platform isolation, and automated test suites.

#### Scenario: Platform branches remain isolated under Rust modules
- **WHEN** accessibility, paste simulation, and window dismiss logic are extracted from `lib.rs`
- **THEN** macOS and Windows/non-macOS implementations live behind clean `#[cfg(target_os = ...)]` module boundaries and compile cleanly on both `macos-latest` and `windows-latest` CI runners.
