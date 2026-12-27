# ClipForge Native v2 发布契约

> 适用范围：`feat/macos-native-v2` 分支上的原生 macOS 应用（`apps/macos-native` → `/Applications/ClipForge.app`，`dev.clipforge.native`，`CFBundleShortVersionString=2.0`）。
> 旧版 Tauri 壳的 `TAURI_UPDATER_PUBLIC_KEY` / `TAURI_SIGNING_PRIVATE_KEY` / `latest.json` 更新清单流程**已随壳退役**，不再适用。

## 当前状态（2026-12-27）

| 项 | 现状 |
| --- | --- |
| 版本号 | `2.0`（`CFBundleShortVersionString`）/ `1`（`CFBundleVersion`），见 `apps/macos-native/Resources/Info.plist` |
| Bundle ID | `dev.clipforge.native` |
| 最低系统 | macOS 14.0（`LSMinimumSystemVersion`） |
| 体积 | `/Applications/ClipForge.app` **19 MB**（arm64） |
| 签名 | 钥匙串自签证书 **`"ClipForge Dev"`**，hardened runtime（`flags=0x10000(runtime)`），designated requirement 钉死为 `identifier "dev.clipforge.native"` |
| 公证 | **未做**（自签无法公证） |
| 自动更新 | **阶段 1 低成本闭环已落地**（静态 `update-manifest.json` 优先 + API 兜底 → 流式下载 `.zip` → CryptoKit SHA-256 强制校验 → `ditto` 解压 → Bundle ID / 版本 / `codesign` 校验 → 废纸篓备份原子替换回滚重启）；Sparkle 2 EdDSA 作为阶段 2 对外公证升级路线 |
| 分发 | 本机 `bundle-app.sh --install`；对外分发需走下方正式清单 |

## 本机稳定自签流程（日常开发 / 自用）

```bash
cd crates/clipforge-core && cargo build --release
cd apps/macos-native
swift build -c release && swift test
bash scripts/bundle-app.sh --install      # 原子替换 /Applications/ClipForge.app
codesign --verify --deep --strict /Applications/ClipForge.app
codesign -dvvv /Applications/ClipForge.app 2>&1 | grep -E 'Authority|flags'
codesign -d -r- /Applications/ClipForge.app 2>&1 | grep designated
```

`bundle-app.sh` 的硬约束：

- 钥匙串里找不到 `"ClipForge Dev"` 时**直接报错退出**，绝不静默降级为 ad-hoc——ad-hoc 的随机 CDHash 会让 macOS TCC（辅助功能 / 提醒事项 / 屏幕录制）每次重编都要求重新授权。
- `--install` 把旧 `/Applications/ClipForge.app`、`dist/ClipForgeNative.app`、残留的 `/Applications/ClipForgeNative.app` 全部移入 `~/.Trash/`，保证本机只有一个 App，避免同 bundle id 双实例争抢全局热键与 TCC。
- 绝不写入 `crates/`、`src-tauri/`、`~/Library/Application Support/ClipForge`。
- 可选 DMG：`bash scripts/build-release-dmg.sh`（复用同一签名；仅校验语法，未在本轮执行）。

### 自签构建的已知限制（已在 App 内兜底）

- **Accessibility 授权**：自签 App 无法被 `AXIsProcessTrustedWithOptions` 的 `kAXTrustedCheckOptionPrompt` 自动弹窗，`73f11c8` 已改为显式拉起系统设置深链。
- **开机自启**：`SMAppService.mainApp` 对自签包注册可能静默失败，`73f11c8` 增加了 `~/Library/LaunchAgents` 兜底。

## 正式发版清单（Developer ID / Notarize / Sparkle）

发对外分发的 2.0 正式版前，逐项完成：

### 1. Apple Developer Program 签名

```bash
# 需要Developer ID Application 证书 + 对应 Team ID
export CLIPFORGE_SIGN_IDENTITY="Developer ID Application: <Your Name> (<TEAMID>)"
bash apps/macos-native/scripts/bundle-app.sh
```

`bundle-app.sh` 已通过 `CLIPFORGE_SIGN_IDENTITY` 覆盖签名身份，designated requirement 当前钉死为 `identifier "dev.clipforge.native"`——切换到 Developer ID 后建议改为同时包含 team：

```
designated => identifier "dev.clipforge.native" and anchor apple generic and certificate leaf[subject.OU] = "<TEAMID>"
```

### 2. 公证（Notarize）

```bash
xcrun notarytool submit ClipForge-2.0.dmg --keychain-profile "AC_PROFILE" --wait
xcrun stapler staple ClipForge-2.0.dmg
spctl --assess --type execute --verbose=4 /Applications/ClipForge.app   # 期望: accepted  source=Notarized Developer ID
```

前置：App 内不得含未签名的嵌套可执行文件；`com.apple.security.cs.*` entitlements 按需（当前无 sandbox）。

### 3. 自动更新（阶段 1 低成本闭环 + 阶段 2 Sparkle 2 升级缝）

- **阶段 1（已落地，零第三方依赖、$0 成本）**：
  - 优先读取 `https://github.com/embaobao/clipforge/releases/latest/download/update-manifest.json`（规避 GitHub REST API 匿名 60 req/hr 限流），失败回退 `https://api.github.com/repos/embaobao/clipforge/releases/latest`。
  - 支持 `UserDefaults("cf.update.endpoint")` 覆盖端点（便于指向本地 `http://127.0.0.1:<port>/update-manifest.json` 闭环测试）。
  - 打包更新资产：`bash apps/macos-native/scripts/package-update-zip.sh`（产出 `ClipForge-<ver>-arm64.zip`、`SHA256SUMS.txt`、`update-manifest.json`）。
  - 本地 $0 闭环验证：`python3 apps/macos-native/scripts/verify-auto-update-local.py`（实测 **6/6 PASS**，含篡改包拒收、缺失校验拒收、模拟原子替换与回滚、真机 `/Applications/ClipForge.app` 递归哈希未动）。
  - CI 草稿工作流：`.github/workflows/release-native.yml`（监听 `native-v*` / `v2.*`，不覆盖旧 Tauri `release.yml`；未配置签名 secret 时显式报错，绝不降级为 ad-hoc）。
- **阶段 2（对外分发升级为 Sparkle 2）**：
  1. 在 `Package.swift` 加 Sparkle 依赖并启用 EdDSA 签名密钥（`https://sparkle-project.org`）。
  2. 用 `generate_keys` 产出一对密钥，公钥写入 `Info.plist` 的 `SUPublicEDKey`，私钥只放 CI secret。
  3. 用 `generate_appcast` 对公证后 `.dmg`/`.zip` 签名并产出 `appcast.xml`，复用同一 `releases/latest/download/...` 资产地址。

### 4. GitHub Release 产物

| 文件 | 说明 |
| --- | --- |
| `ClipForge-2.0-arm64.zip` | 自动更新包（`ditto -c -k --sequesterRsrc --keepParent`，实测 ~7.1 MB） |
| `update-manifest.json` | 静态更新清单（含 `version`/`build`/`notes`/`releaseURL`/`assets[].sha256`） |
| `ClipForge-2.0.dmg` | Apple Silicon 安装包（当前仅 arm64；Intel 需 `swift build -c release --arch x86_64` 另出） |
| `ClipForge-2.0.dmg.sig` | Sparkle 更新签名（阶段 2 接入后） |
| `SHA256SUMS.txt` | `shasum -a 256` 校验和（覆盖 `.zip` 与 `.dmg`） |
| `ClipForge-2.0-notarized.zip` | 可选：公证后 `ditto -c -k --keepParent` 产物 |

Release tag 必须是 `vX.Y.Z` 形式且 `X.Y.Z` 严格大于已安装版本，`UpdateChecker.compareVersions` 才会提示更新（`2.0 == 2.0.0`，`v2.0.1 > 2.0.0`，`-beta` / `+build` 后缀被剥离）。

### 5. 发版前门禁

```bash
# 1. 全部门禁绿
cd crates/clipforge-core && cargo test                     # 61 tests
cd apps/macos-native && swift build && swift test && swift build -c release   # 176 tests, 0 warnings
python3 apps/macos-native/scripts/verify-mcp-e2e.py        # 31 tools；实测 75/75 PASS

# 2. 版本号：Info.plist 的 CFBundleShortVersionString / CFBundleVersion 递增
# 3. 签名 + 公证 + staple 结果贴进 Release notes
# 4. 用一台未装过 ClipForge 的机器做首启走查（Onboarding 三项权限、⌃V、⌥1–⌥4、⌘O、⌘⇧F）
```

### 6. 更新检查端到端验证

发布完成后：

1. 在旧版本 App 中打开 设置 → 关于 → 检查更新。
2. 应提示新版本并给出「前往下载」（打开 `html_url`）。
3. 网络不通 / 404 / 超时时分别显示「网络不可用」「未找到 Release（HTTP 404）」「检查超时」，不崩溃、不弹窗轰炸。

## 历史参考（已退役）

旧 Tauri 壳的发版契约（`v0.1.0-internal.1`、`TAURI_SIGNING_PRIVATE_KEY`、`release/latest.json`、`scripts/build-mac-release.sh`）仅作历史参考保留在 git 历史，不再维护。
