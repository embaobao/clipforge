#!/usr/bin/env node
// ClipForge 轻量 CLI 启动器（零第三方依赖，Node >= 18）。
// 职责：定位本机原生 Rust 可执行文件 clipforge，并原样透传参数、stdio 与退出码；
// 同时支持以 clipforge-hosts 别名调用时自动前置 hosts 子命令。

import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const scriptPath = fileURLToPath(import.meta.url);
const pkgDir = path.resolve(path.dirname(scriptPath), "..");
const home = os.homedir();

/** 判断给定路径是否为可执行文件。 */
function isExecutable(file) {
  try {
    const st = fs.statSync(file);
    if (!st.isFile()) return false;
    fs.accessSync(file, fs.constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

/** 安全获取 realpath，失败时退回原路径，用于比较是否为启动器自身。 */
function realOrSelf(file) {
  try {
    return fs.realpathSync(file);
  } catch {
    return path.resolve(file);
  }
}

/** 按优先级解析原生 clipforge 二进制路径；找不到返回 null。 */
function resolveBinary() {
  // 1. 显式环境变量优先
  const envBin = process.env.CLIPFORGE_CLI_BIN;
  if (envBin && isExecutable(envBin)) return envBin;

  // 2. 包内预置平台二进制
  const bundled = path.join(pkgDir, "bin", `clipforge-${process.platform}-${process.arch}`);
  if (isExecutable(bundled)) return bundled;

  // 3. 用户级安装位置
  const localBin = path.join(home, ".local", "bin", "clipforge");
  if (isExecutable(localBin)) return localBin;

  // 4. 仓库内 cargo release 产物（packages/clipforge-cli 向上两级即仓库根）
  const repoRoot = path.resolve(pkgDir, "..", "..");
  const repoBin = path.join(repoRoot, "crates", "clipforge-core", "target", "release", "clipforge");
  if (isExecutable(repoBin)) return repoBin;

  // 5. PATH 中非自身路径的 clipforge
  const self = realOrSelf(scriptPath);
  const pathDirs = (process.env.PATH || "").split(path.delimiter).filter(Boolean);
  for (const dir of pathDirs) {
    const candidate = path.join(dir, "clipforge");
    if (!isExecutable(candidate)) continue;
    if (realOrSelf(candidate) === self) continue;
    return candidate;
  }
  return null;
}

/** 计算被信号终止时的标准退出码（128 + 信号编号）。 */
function signalExitCode(signal) {
  const signo = signal ? os.constants.signals[signal] : undefined;
  return typeof signo === "number" ? 128 + signo : 1;
}

const rawArgs = process.argv.slice(2);
const invokedAsHosts = path.basename(process.argv[1] || "") === "clipforge-hosts";

// clipforge-hosts 别名：首参不是 hosts/version/--help/-h 时自动前置 hosts
const passthrough = new Set(["hosts", "version", "--help", "-h"]);
const args =
  invokedAsHosts && !passthrough.has(rawArgs[0]) ? ["hosts", ...rawArgs] : rawArgs;

const bin = resolveBinary();
if (!bin) {
  console.error(
    [
      "未找到 ClipForge 原生可执行文件 clipforge。",
      "请任选其一：",
      "  1) 在仓库内运行：bash scripts/install-cli.sh",
      "  2) 设置环境变量 CLIPFORGE_CLI_BIN=/path/to/clipforge",
      "  3) 将 clipforge 加入 PATH（默认安装到 ~/.local/bin）",
    ].join("\n")
  );
  process.exit(127);
}

const result = spawnSync(bin, args, { stdio: "inherit" });
if (result.error) {
  console.error(`启动 clipforge 失败：${result.error.message}`);
  process.exit(1);
}
if (result.status === null) {
  process.exit(signalExitCode(result.signal));
}
process.exit(result.status);
