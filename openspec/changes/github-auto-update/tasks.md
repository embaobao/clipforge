# Tasks: GitHub Releases 低成本自动更新闭环（`github-auto-update`）

## 0. 调研与提案
- [x] 调研开源 macOS 自动更新路线（Sparkle 2 + `appcast.xml` + EdDSA vs Tauri updater vs GitHub Releases 直连资源 + SHA-256）
- [x] 实测仓库可见性（`PUBLIC`）与 `api.github.com` 匿名限流（HTTP 403），确定静态 `update-manifest.json` 优先 + API 兜底方案
- [x] 创建 `proposal.md` 与 `tasks.md`

## 1. 打包与本地 $0 验证脚本
- [x] 新增 `apps/macos-native/scripts/package-update-zip.sh`（134 行）：产出 `ClipForge-<ver>-arm64.zip`、`SHA256SUMS.txt`、`update-manifest.json`
- [x] 新增 `apps/macos-native/scripts/verify-auto-update-local.py`（382 行）：本地 `127.0.0.1` 模拟 GitHub Release 服务器，验证正常流程 + 篡改/缺失校验 fail-closed + 临时目录原子替换与回滚
- [x] 新增 `.github/workflows/release-native.yml`（195 行）：Native v2 自动打包发布工作流草稿（不覆盖旧 `release.yml`，无签名 secret 时显式报错不降级）

## 2. 客户端自动更新实现与 UI
- [x] 扩展 `apps/macos-native/Sources/ClipForgeNative/Services/UpdateChecker.swift`（374 行）：支持 `UpdateAsset` / `UpdateRelease`、静态清单优先 + GitHub Releases API 兜底、按架构选 `.zip` 资产、识别 `digest: sha256:...` 与 `SHA256SUMS.txt`
- [x] 新增 `apps/macos-native/Sources/ClipForgeNative/Services/AutoUpdater.swift`（499 行）：流式下载与进度、取消、`CryptoKit` SHA-256 fail-closed 校验、`ditto` 解压、bundle ID / 版本 / `codesign --verify --deep --strict` / 可选签发者校验、生成并启动带 `~/.Trash` 回滚的原子替换重启脚本
- [x] 升级 `apps/macos-native/Sources/ClipForgeNative/Views/SettingsUpdateRow.swift`（208 行）：展示检查 / 发现新版本（含大小与摘要）/ 下载进度条 / 校验中 / `下载并更新` / `安装并重启` / 失败重试 / 废纸篓回滚说明
- [x] 新增 `apps/macos-native/Tests/ClipForgeNativeTests/AutoUpdaterTests.swift`（290 行）：覆盖清单解析、API 回退、版本比较、资产选择、SHA-256 匹配/篡改/缺失 fail-closed、本地回环 HTTP 端到端下载拒收、安装脚本干跑原子替换与异常保留旧包

## 3. 协调者验收与交付
- [x] `cd apps/macos-native && swift build && swift test` 全绿（**201 passed, 0 failed**）、0 Swift 警告、全部改动文件 ≤ 500 行
- [x] `bash apps/macos-native/scripts/package-update-zip.sh` + `python3 apps/macos-native/scripts/verify-auto-update-local.py` $0 闭环通过（**6/6 PASS**）
- [x] `swift build -c release && bash scripts/bundle-app.sh --install` 并重启 `/Applications/ClipForge.app`（`19M`，PID `43732`，`"ClipForge Dev"`，`Physical footprint: 56.6M`，旧库 `4595712 bytes mtime=1798192898` 未动）
- [x] 同步更新 `docs/RELEASE.md` 与 `docs/PROPOSAL_ROADMAP.md`
- [x] 提交并推送到 `origin/feat/macos-native-v2`（不碰 `main`，不发公网 Release tag）
