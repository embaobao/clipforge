#!/usr/bin/env node
/**
 * 搜索清空后列表恢复门禁（search-clear-list 修复）。
 *
 * 回归场景：搜索命中后清空，服务端返回全量列表，全量首条与搜索结果首条恰好相同
 * （最新一条记录既在全量里也在搜索结果里）。旧守卫只比首条 id+hash，误判为数据未变，
 * 跳过 setClips，列表被永久截断成搜索结果。修复后按「请求归属 + 首条身份」共同判定。
 *
 * 纯静态断言 + 零依赖纯函数单测，不需要 GUI / 解锁 / 网络，不替代沙箱实机走查。
 */
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync, renameSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.cwd();
const outDir = join(tmpdir(), `clipforge-search-clear-${process.pid}`);
const read = (p) => readFileSync(join(root, p), "utf8");

try {
  execFileSync(
    join(root, "node_modules/.bin/tsc"),
    [
      "--target", "ES2022",
      "--module", "ESNext",
      "--moduleResolution", "bundler",
      "--lib", "ES2022,DOM",
      "--strict",
      "--skipLibCheck",
      "--outDir", outDir,
      "src/clipboard/search-snapshot-replace-guard.ts",
    ],
    { cwd: root, stdio: "inherit" },
  );
  renameSync(
    join(outDir, "search-snapshot-replace-guard.js"),
    join(outDir, "search-snapshot-replace-guard.mjs"),
  );
  const { shouldReplaceSnapshotList } = await import(
    pathToFileURL(join(outDir, "search-snapshot-replace-guard.mjs")).href
  );

  const head = { id: "latest", contentHash: "image:abc" };
  const decide = (input) => shouldReplaceSnapshotList({
    appliedRequestKey: "K1",
    incomingRequestKey: "K1",
    currentHead: head,
    incomingHead: head,
    ...input,
  });

  // ---------- 核心回归：清空搜索，首条恰好相同也必须替换 ----------
  assert.equal(
    decide({ appliedRequestKey: "SEARCH", incomingRequestKey: "ALL", currentHead: head, incomingHead: head }),
    true,
    "换请求后首条一致不得跳过，否则清空搜索后列表停在搜索结果",
  );
  assert.equal(
    decide({ appliedRequestKey: null, incomingRequestKey: "ALL", currentHead: head, incomingHead: head }),
    true,
    "尚未回填过列表时视为换请求，必须替换",
  );

  // ---------- 分页保活：同请求 + 首条一致才跳过 ----------
  assert.equal(decide({}), false, "同请求 + 首条一致应跳过替换，保住已分页加载的条数");
  assert.equal(
    decide({ currentHead: { id: "latest", contentHash: "image:new" } }),
    true,
    "同请求但内容指纹变化说明数据被改写，必须替换",
  );
  assert.equal(
    decide({ currentHead: { id: "older", contentHash: "image:abc" } }),
    true,
    "同请求但首条 id 变化必须替换",
  );

  // ---------- 空列表边界 ----------
  assert.equal(decide({ currentHead: null }), true, "当前列表为空时必须替换");
  assert.equal(decide({ incomingHead: null }), true, "服务端返回空列表时必须替换");
  assert.equal(decide({ currentHead: null, incomingHead: null }), true, "两侧皆空也替换，避免状态残留");

  // ---------- 接线：hook 用请求归属 ref + 纯函数守卫 ----------
  const hook = read("src/clipboard/use-search-snapshot-query.ts");
  assert.match(hook, /shouldReplaceSnapshotList/, "快照 hook 必须调用替换守卫");
  assert.match(hook, /appliedRequestKeyRef/, "快照 hook 必须维护请求归属 ref");
  assert.match(hook, /appliedRequestKeyRef\.current = searchRequestKey/, "快照命中与回填后都要更新归属");
  assert.ok((hook.match(/appliedRequestKeyRef\.current = searchRequestKey/g) ?? []).length >= 2,
    "缓存命中与服务端回填两处都必须更新归属，否则同 key 场景会误判换请求");
  assert.ok(!/head\.id !== items\[0\]\?\.id/.test(hook), "旧的首条单一守卫必须移除");

  // ---------- 门禁挂载与业务索引 ----------
  const pkg = read("package.json");
  assert.match(pkg, /node scripts\/verify-search-clear-list\.mjs/, "单测必须挂入 pnpm test:unit");
  const index = read("docs/BUSINESS_INDEX.md");
  assert.match(index, /search-snapshot-replace-guard\.ts/, "业务索引必须登记新模块");
  assert.match(index, /verify-search-clear-list\.mjs/, "业务索引必须登记新门禁");

  console.log("search-clear-list checks passed");
} finally {
  rmSync(outDir, { recursive: true, force: true });
}
