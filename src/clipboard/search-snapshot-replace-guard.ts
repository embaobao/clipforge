// 搜索快照回填守卫（search-clear-list 修复）：判定服务端返回的 items 是否必须替换当前列表。
// 约束：无依赖纯函数，供 use-search-snapshot-query 与门禁脚本共用。

/** 首条身份：快照守卫只比对 id 与内容指纹，避免整表深比较开销。 */
export type ClipHead = {
  id: string;
  contentHash: string;
};

/**
 * 判断服务端结果是否必须整表替换当前列表。
 *
 * 返回 true 的条件：
 * 1. 当前列表归属的请求 key 与本次请求不一致——搜索词/视图/过滤条件已变化，
 *    此时当前列表是上一次请求的残留，即便首条碰巧一致也不能复用（否则清空搜索后
 *    列表被永久截断成搜索结果，因为全量首条往往就是搜索命中的那条最新记录）；
 * 2. 任一侧没有首条——空列表与非空列表之间必须替换；
 * 3. 同请求但首条身份变化——数据被写操作改动，需整表刷新。
 *
 * 返回 false 仅在「同请求 + 首条身份一致」时成立：这是分页保活场景，
 * 服务端 limit 查询只返回前 200 条，跳过替换可保住客户端已加载的更多条目。
 */
export function shouldReplaceSnapshotList(input: {
  /** 当前 clips 最近一次被回填时所归属的请求 key；null 表示尚未回填。 */
  appliedRequestKey: string | null;
  /** 本次 search_clip_records 响应对应的请求 key。 */
  incomingRequestKey: string;
  /** 当前列表首条；空列表传 null。 */
  currentHead: ClipHead | null;
  /** 服务端响应首条；空响应传 null。 */
  incomingHead: ClipHead | null;
}): boolean {
  const { appliedRequestKey, incomingRequestKey, currentHead, incomingHead } = input;
  if (appliedRequestKey !== incomingRequestKey) return true;
  if (!currentHead || !incomingHead) return true;
  return currentHead.id !== incomingHead.id || currentHead.contentHash !== incomingHead.contentHash;
}
