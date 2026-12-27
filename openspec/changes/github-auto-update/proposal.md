# Proposal: GitHub Releases 低成本自动更新闭环（`github-auto-update`）

## 背景与调研结论

用户诉求：先调研开源 macOS 应用的自动更新路线，以**低成本、零付费证书依赖**的方式验证基于 GitHub Release 资源的自动更新闭环。

### 开源 macOS 应用自动更新路线对比

| 路线 | 代表应用 | 清单 / 校验 | 成本与门槛 | 适配度 |
| --- | --- | --- | --- | --- |
| **Sparkle 2 + `appcast.xml` + EdDSA** | Maccy、Rectangle、Stats、Shottr、CleanShot X | RSS XML（`releases/latest/download/appcast.xml`）+ Ed25519 私钥签名（`sparkle:edSignature`） | 中高：需引入 Sparkle binary framework、嵌套 `Updater.app`/XPC 签名、EdDSA 密钥管理；对外无缝升级仍需 Developer ID + 公证 | **阶段 2 正式对外分发黄金标准** |
| **Tauri Updater / `tauri-plugin-sparkle-updater`** | EcoPaste（Tauri 版）等跨平台壳 | `latest.json` + Minisign `.sig` | 仅适用于 Tauri 壳；本仓库 Tauri 壳已退役 | 不适用 |
| **GitHub Releases 直连资源 + SHA-256 + `ditto` + 原子替换** | 众多轻量原生/自用开源工具 | 静态 `update-manifest.json`（或 GitHub API 兜底）+ `SHA256SUMS.txt` + `codesign --verify` | **$0 成本、零第三方依赖、保留当前 `"ClipForge Dev"` 签名与 TCC 授权**；支持本地 `127.0.0.1` 回环全链路验证 | **阶段 1 本次落地路线** |

### 实测关键发现

- 本仓库 `embaobao/clipforge` 为 `PUBLIC`，但实测匿名请求 `https://api.github.com/repos/embaobao/clipforge/releases` 触发了 **HTTP 403 匿名限流**（60 req/hr/IP）。
- **应对方案**：优先请求静态 Release 资产地址（不消耗 REST API 配额）：
  - `https://github.com/embaobao/clipforge/releases/latest/download/update-manifest.json`
  - 仅在 404/解析失败或用户显式配置 API 地址时，回退至 `https://api.github.com/repos/embaobao/clipforge/releases/latest`。
- 同时支持 `UserDefaults("cf.update.endpoint")` 覆盖检查端点，方便零成本指向本地 `http://127.0.0.1:<port>/update-manifest.json` 做端到端闭环验证。

## 方案设计（阶段 1：低成本闭环，零第三方依赖）

### 1. 产物契约（GitHub Releases 资产）

每次构建/发版产出：
- `ClipForge-<version>-arm64.zip`（由 `ditto -c -k --sequesterRsrc --keepParent` 生成，保留符号链接、可执行位与签名扩展属性）
- `SHA256SUMS.txt`（标准 `shasum -a 256` 格式，至少覆盖 `.zip`）
- `update-manifest.json`（静态清单，免 API 限流）：
  ```json
  {
    "version": "2.0.1",
    "build": "2",
    "publishedAt": "2026-12-27T14:00:00Z",
    "notes": "更新说明",
    "releaseURL": "https://github.com/embaobao/clipforge/releases/tag/v2.0.1",
    "assets": [
      {
        "name": "ClipForge-2.0.1-arm64.zip",
        "arch": "arm64",
        "kind": "zip",
        "url": "https://github.com/embaobao/clipforge/releases/download/v2.0.1/ClipForge-2.0.1-arm64.zip",
        "size": 7800000,
        "sha256": "<64-hex>"
      }
    ]
  }
  ```

### 2. 客户端 Fail-Closed 校验链（`AutoUpdater`）

下载与安装遵循**默认拒绝（fail-closed）**原则，任何一步失败立刻中止并清理临时文件，绝不触碰当前正在运行的 App：

1. **检查与选包**：优先读 `update-manifest.json`，回退 GitHub Releases API；仅当远端版本严格大于当前版本才返回 `.updateAvailable`。优先选择当前架构（`arm64`）的 `.zip` 资产（若仅有 `.dmg` 或无直连资产，则退回浏览器打开 Release 页）。
2. **流式下载**：使用 `URLSession` 下载到 `~/Library/Caches/ClipForgeNative/updates/<version>/`（`proxyURL` 生效，回环地址强制直连），实时上报已下载字节 / 总字节 / 进度比例，支持取消。
3. **SHA-256 强制校验**：使用 Apple `CryptoKit` 计算下载文件 SHA-256，与清单 `sha256`（或 Release 的 `SHA256SUMS.txt` 对应条目）比对。**缺失、格式非法或不匹配一律拒绝安装并删除下载包**。
4. **安全解压**：调用 `/usr/bin/ditto -x -k <zip> <stageDir>`，定位唯一 `.app` bundle。
5. **身份与签名校验**：
   - 校验 `Info.plist` 中 `CFBundleIdentifier == "dev.clipforge.native"`，且 `CFBundleShortVersionString` 与目标版本语义一致。
   - 调用 `codesign --verify --deep --strict <staged.app>`。
   - 可选 `requireMatchingAuthority`（当当前运行包有固定 `Authority` 时，本地验证模式可确认签发者一致，防止自签 TCC 授权丢失）。
6. **原子替换 + 废纸篓回滚 + 重启**：
   - 生成独立 shell 安装脚本并在当前 App 退出后接管（等待旧 PID 退出，最多 15s）。
   - 将旧 `/Applications/ClipForge.app` 移动至 `~/.Trash/ClipForge-prev-<timestamp>.app`（**可随时拖回回滚**）。
   - 将 staged `.app` 移入 `/Applications/ClipForge.app`；若移动失败则立即把旧包恢复回原位。
   - 执行 `touch` + `lsregister -f` 刷新 LaunchServices 缓存，最后 `open /Applications/ClipForge.app` 重启。
   - 自动更新操作默认**用户点击「下载并更新」/「安装并重启」触发**，不静默替换正在运行的程序。

### 3. 本地 $0 闭环验证工具

- `apps/macos-native/scripts/package-update-zip.sh`：将已签名的 `/Applications/ClipForge.app`（或 `dist/ClipForgeNative.app`）打包为 `ClipForge-<version>-arm64.zip`，生成 `SHA256SUMS.txt` 与 `update-manifest.json`（支持 `--version` / `--base-url` 覆写，专用于本地回环验证）。
- `apps/macos-native/scripts/verify-auto-update-local.py`：起本地 `http://127.0.0.1:<port>` 模拟 GitHub Release 服务器，覆盖：
  1. 正常 `update-manifest.json` + `.zip` 下载、SHA-256 校验、解包、`CFBundleIdentifier` 与 `codesign` 校验、临时目录原子替换与回滚备份；
  2. 篡改 `.zip` 触发 SHA-256 fail-closed 拒绝；
  3. 缺少 `sha256` / `SHA256SUMS.txt` 触发 fail-closed 拒绝。
- `.github/workflows/release-native.yml`：为原生 v2 准备 tag（`v2.*` / `workflow_dispatch`）自动打包 `.zip` + `.dmg` + `SHA256SUMS.txt` + `update-manifest.json` 的工作流草稿（不破坏旧 `.github/workflows/release.yml`）。

### 4. 阶段 2 升级缝（Sparkle 2）

对外公开发布并购买 Apple Developer ID 证书后：
1. 在 `Package.swift` 接入 Sparkle 2 并配置 `SUPublicEDKey` / `SUFeedURL`。
2. `release-native.yml` 增加 `.p12` 导入、`notarytool` 公证、`stapler staple` 与 `generate_appcast`。
3. 复用同一 GitHub Releases 资产命名与 `releases/latest/download/...` 永久链接，平滑切换。

## 非目标（本次不做）

- 不购买 Apple Developer ID、不做公证（Notarization）。
- 不引入 Sparkle 2 二进制框架与额外依赖。
- 不向 GitHub 推送新 Release tag（避免未确认前对外发版）。
- 不触碰 `crates/clipforge-core`、`src-tauri/`、`~/Library/Application Support/ClipForge/clipforge.sqlite`、`AppModel.swift`（已达 500 行上限）。
