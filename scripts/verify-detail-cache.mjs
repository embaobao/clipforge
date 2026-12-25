#!/usr/bin/env node
/**
 * 详情 LRU 缓存与局部水合门禁（detail-workspace-and-prompt-core S1）。
 *
 * 验证目标：
 * 1. createDetailCache：容量淘汰、命中刷新 LRU 顺序、同键更新、invalidate 按 clipId 清理所有版本；
 * 2. detailCache.has 键格式 `${clipId}:${updatedAt ?? ""}` 与默认容量 32；
 * 3. 静态接线：clip-detail-route 走 useDetailClip 且不再用 setClips 回写水合结果；
 *    use-detail-clip 局部水合 + requestIdleCallback/setTimeout 预取，不触碰主列表 setClips。
 */
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import ts from "typescript";

const root = process.cwd();
const outDir = mkdtempSync(join(tmpdir(), "clipforge-detail-cache-"));

try {
  const source = readFileSync(join(root, "src/workspace/components/detail/detail-cache.ts"), "utf8");
  const compiled = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
    fileName: "detail-cache.ts",
  }).outputText;
  const modulePath = join(outDir, "detail-cache.mjs");
  writeFileSync(modulePath, compiled);
  const mod = await import(pathToFileURL(modulePath).href);
  const { createDetailCache, detailCacheKey, detailCache } = mod;

  // ---------- 键格式 ----------
  assert.equal(detailCacheKey("c1", 1700), "c1:1700");
  assert.equal(detailCacheKey("c1", null), "c1:");
  assert.equal(detailCacheKey("c1", undefined), "c1:");

  // ---------- 容量与 LRU 淘汰 ----------
  const lru = createDetailCache(3);
  lru.set("a", 1, { content: "A" });
  lru.set("b", 1, { content: "B" });
  lru.set("c", 1, { content: "C" });
  assert.equal(lru.size, 3, "容量内保留 3 条");
  assert.deepEqual(lru.get("a", 1), { content: "A" });
  // 命中 a 后顺序变为 b, c, a；写入 d 淘汰最久未用的 b
  lru.set("d", 1, { content: "D" });
  assert.equal(lru.size, 3, "超出容量后淘汰到 3 条");
  assert.equal(lru.get("b", 1), null, "最久未用项 b 被淘汰");
  assert.deepEqual(lru.get("a", 1), { content: "A" }, "命中项 a 被保留");
  assert.deepEqual(lru.get("c", 1), { content: "C" });
  assert.deepEqual(lru.get("d", 1), { content: "D" });

  // ---------- 同键更新与命中刷新 ----------
  const lru2 = createDetailCache(2);
  lru2.set("a", 1, "old");
  lru2.set("b", 1, "B");
  assert.equal(lru2.get("a", 1), "old");
  lru2.set("a", 1, "new");
  assert.equal(lru2.size, 2, "同键覆盖不增加容量");
  assert.equal(lru2.get("a", 1), "new", "同键写入覆盖旧值");
  lru2.set("c", 1, "C");
  assert.equal(lru2.get("b", 1), null, "a 刚被刷新，应淘汰 b");

  // ---------- invalidate 按 clipId 清理所有版本 ----------
  const lru3 = createDetailCache(8);
  lru3.set("a", 1, "v1");
  lru3.set("a", 2, "v2");
  lru3.set("ab", 1, "other");
  lru3.invalidate("a");
  assert.equal(lru3.get("a", 1), null, "旧版本也被清理");
  assert.equal(lru3.get("a", 2), null, "最新版本也被清理");
  assert.equal(lru3.get("ab", 1), "other", "前缀相近的其他 clipId 不受影响");
  lru3.clear();
  assert.equal(lru3.size, 0, "clear 清空全部");

  // ---------- 默认单例容量 32 ----------
  detailCache.clear();
  for (let i = 0; i < 40; i += 1) detailCache.set(`clip-${i}`, i, { content: String(i) });
  assert.equal(detailCache.size, 32, "默认单例容量为 32");
  assert.equal(detailCache.get("clip-0", 0), null, "最早写入项被淘汰");
  assert.deepEqual(detailCache.get("clip-39", 39), { content: "39" }, "最新项命中");
  detailCache.clear();

  // ---------- 静态接线：水合不再回写主列表 ----------
  const route = readFileSync(join(root, "src/clipboard/components/clip-detail-route.tsx"), "utf8");
  const hook = readFileSync(join(root, "src/workspace/components/detail/use-detail-clip.ts"), "utf8");
  assert.match(route, /useDetailClip\(/, "详情路由必须使用 useDetailClip");
  assert.match(route, /invalidateDetailClip\(/, "保存/改标签后必须 invalidate 详情缓存");
  assert.ok(!route.includes("get_clip_detail"), "水合 IPC 必须收敛在 useDetailClip 内");
  assert.ok(!/setClips\(\(current\)\s*=>/.test(route), "clip-detail-route 不得再用 setClips 回写水合结果");
  assert.ok(!hook.includes("setClips"), "use-detail-clip 不得触碰主列表 setClips");
  assert.match(hook, /invoke<Partial<ClipItem>>\("get_clip_detail"/, "未命中时必须调用 get_clip_detail");
  assert.match(hook, /requestIdleCallback/, "空闲预取必须优先 requestIdleCallback");
  assert.match(hook, /setTimeout/, "空闲预取必须有 setTimeout 兜底");
  assert.match(hook, /detailCache\.set\(/, "水合结果必须写入独立 LRU 缓存");

  const pkg = readFileSync(join(root, "package.json"), "utf8");
  assert.match(pkg, /node scripts\/verify-detail-cache\.mjs/, "verify-detail-cache 必须挂入 pnpm test:unit");

  console.log("[unit] detail-cache checks passed (LRU eviction, refresh order, invalidate, no setClips hydration)");
} finally {
  rmSync(outDir, { recursive: true, force: true });
}
