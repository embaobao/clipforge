import Foundation

/// 列表滚动懒加载状态机（纯值类型、零 I/O），对齐老版 `src/clipboard/use-clipboard-list.ts` 的追加 / 置顶合并语义。
/// 边界：只做 `items / total / nextOffset` 的状态迁移，查询、搜索过滤、写回抑制全部由调用方负责；
/// 代际号隔离搜索 / 切分组期间的过期回调，`nextOffset` 始终等于窗口已覆盖的库内行数，根除 offset 漂移。
struct ClipFeedState: Sendable {
    /// 当前列表窗口：首批 + 已追加的后续页，按 id 去重，不超过 `maxItems`。
    private(set) var items: [ClipItem] = []
    /// 库内满足当前查询的总条数（以最近一次分页响应为准）。
    private(set) var total: Int = 0
    /// 下一批拉取起点：窗口已覆盖的行数，随置顶合并 / 删除同步修正。
    private(set) var nextOffset: Int = 0
    /// 单飞锁：滚动到底连发触发只放行一次，分页响应或失败后解除。
    private(set) var isLoadingMore: Bool = false
    /// 搜索 / 切分组代际号：`beginReset` 递增，旧代际回调直接丢弃，防止乱序覆盖。
    private(set) var generation: UInt64 = 0
    /// 每批拉取条数。
    let pageSize: Int
    /// 窗口上限，防止无限滚动吃爆内存。
    let maxItems: Int
    /// 新代际首批尚未落地：旧列表仍在展示，此时按旧 offset 追加会错位，禁止加载更多。
    private var isFirstPagePending = false

    /// 库内还有未覆盖的行，且窗口未到上限。
    var hasMore: Bool { nextOffset < total && items.count < maxItems }

    /// 默认每页 20 条、窗口上限 400 条。
    init(pageSize: Int = 20, maxItems: Int = 400) {
        self.pageSize = pageSize
        self.maxItems = maxItems
    }

    /// 搜索 / 切分组 / 刷新首页时调用：递增代际号并返回，同时解除单飞锁；
    /// 保留 `items` 直到首批落地，避免白屏闪烁。
    @discardableResult
    mutating func beginReset() -> UInt64 {
        generation &+= 1
        isLoadingMore = false
        isFirstPagePending = true
        return generation
    }

    /// 首批落地：仅当 `generation` 与当前代际一致才生效——按 id 保序去重覆盖 `items`、重置 offset 与 total；返回是否生效。
    @discardableResult
    mutating func applyFirstPage(_ page: [ClipItem], total: Int, generation: UInt64) -> Bool {
        guard generation == self.generation else { return false }
        items = []
        _ = appendDeduped(page)
        nextOffset = page.count
        self.total = total
        isLoadingMore = false
        isFirstPagePending = false
        return true
    }

    /// 滚动到底触发：未在加载、首批已落地且仍有更多时加锁并返回拉取参数，否则返回 `nil`（连发只放行一次）。
    mutating func beginLoadMore() -> (offset: Int, limit: Int, generation: UInt64)? {
        guard !isLoadingMore, !isFirstPagePending, hasMore else { return nil }
        isLoadingMore = true
        return (offset: nextOffset, limit: pageSize, generation: generation)
    }

    /// 追加一批：仅同代际生效。按 id 去重追加到底部（不替换已有行、不跳回顶部），返回实际新增条数。
    /// offset 按 `page.count` 推进以保证非空页必有进展；空页则把 total 收敛到 nextOffset，防止到底后反复触发死循环。
    /// ponytail: 在途期间若有置顶插入且查询晚于插入执行，页首重复行会占一格、可能跳过 1 行边界；需精确时改为按实际新增数推进并对零新增收敛。
    @discardableResult
    mutating func appendPage(_ page: [ClipItem], total: Int, generation: UInt64) -> Int {
        guard generation == self.generation else { return 0 }
        let added = appendDeduped(page)
        nextOffset += page.count
        self.total = page.isEmpty ? nextOffset : total
        isLoadingMore = false
        return added
    }

    /// 追加失败：仅同代际时解除单飞锁，旧代际的失败回调不得误解锁新代际的在途请求。
    mutating func failLoadMore(generation: UInt64) {
        guard generation == self.generation else { return }
        isLoadingMore = false
    }

    /// 纯列表（无搜索 / 无过滤）下新采集条目置顶合并：按 id 去重挪到 index 0，不清空已滚动的历史。
    /// 不在窗口内的条目置顶后窗口多覆盖一行，`nextOffset` 同步 +1（夹在 `maxItems` 内）；
    /// `isNewInsert` 表示库内新增一行，`total` 同步 +1；已在窗口内的重复内容仅挪位，不虚增。
    mutating func mergeTop(_ item: ClipItem, isNewInsert: Bool) {
        let existed = items.firstIndex { $0.id == item.id } != nil
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        if items.count > maxItems {
            items.removeLast(items.count - maxItems)
        }
        guard !existed else { return }
        nextOffset = min(nextOffset + 1, maxItems)
        if isNewInsert {
            total += 1
        }
    }

    /// 删除单条：在窗口内则移除并把 `total` / `nextOffset` 同步 -1（不低于 0）；不在窗口内则不动。
    mutating func remove(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        nextOffset = max(nextOffset - 1, 0)
        total = max(total - 1, 0)
    }

    /// 原地更新单条（收藏 / 改标签 / 改分组），不打乱滚动顺序；不在窗口内则不动。
    mutating func replace(_ item: ClipItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
    }

    /// 把 `page` 按 id 去重（跳过窗口内已有的行与页内重复行）追加到 `items` 末尾并截断到 `maxItems`，返回实际新增条数。
    private mutating func appendDeduped(_ page: [ClipItem]) -> Int {
        var seen = Set(items.map(\.id))
        var fresh: [ClipItem] = []
        for item in page {
            if seen.insert(item.id).inserted {
                fresh.append(item)
            }
        }
        let room = max(0, maxItems - items.count)
        if fresh.count > room {
            fresh.removeLast(fresh.count - room)
        }
        items += fresh
        return fresh.count
    }
}
