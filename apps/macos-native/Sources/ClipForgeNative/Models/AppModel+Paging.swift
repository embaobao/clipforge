import Foundation

/// 固定每页 20 条的翻页状态机与当前页快捷键映射；内存模式每次翻页重新切片，真实模式为无限窗口（PgDn / PgUp 退化为把选中移动一页）。
extension AppModel {
    /// 总页数（空库也至少显示 1 页，避免底栏出现 `1 / 0`）。
    var totalPages: Int {
        max(1, (totalClips + pageSize - 1) / pageSize)
    }

    /// 下一页；到达末页后保持不动。
    func nextPage() {
        goToPage(currentPage + 1)
    }

    /// 上一页；到达首页后保持不动。
    func prevPage() {
        goToPage(currentPage - 1)
    }

    /// 主面板每次唤起时重置到第 1 页第 1 条并清空多选（不影响悬浮参考窗）。
    /// 真实模式为无限窗口：已追加的多批原样保留，仅锚定第 1 条并回顶，不重载、不闪烁。
    func resetForMainShow() {
        clearSelection()
        currentPage = 0
        if let first = filteredClips.first {
            selectClip(first.id, openCompanion: false)
        } else {
            selectedClipID = nil
        }
        NotificationCenter.default.post(name: .cfScrollToTop, object: nil)
    }

    /// 跳转到指定页（0-based），自动夹紧边界；翻页后锚定新页第 1 条并发滚动回顶信号。
    /// 真实模式 `currentPage` 恒为 0：PgDn / PgUp 改为把选中下移 / 上移一页（越界先落到末行 / 首行，靠近末尾自动预拉），不整页替换。
    func goToPage(_ page: Int) {
        guard !nativeClipsMode else {
            pageByWindow(down: page > currentPage)
            return
        }
        let clamped = min(max(page, 0), totalPages - 1)
        guard clamped != currentPage else { return }
        currentPage = clamped
        clearSelection()
        selectedClipID = nil
        ensureSelectionVisible()
        NotificationCenter.default.post(name: .cfScrollToTop, object: nil)
    }

    /// 无限窗口下 PgDn / PgUp：选中移动 `pageSize` 行并夹在已加载窗口内；向下且靠近末尾时预拉下一批。
    private func pageByWindow(down: Bool) {
        let list = filteredClips
        guard !list.isEmpty else { return }
        let step = down ? pageSize : -pageSize
        let current = list.firstIndex { $0.id == selectedClipID } ?? 0
        if down, current + step + 3 >= list.count { loadMoreNativeClips() }
        let target = max(0, min(current + step, list.count - 1))
        if target != current { selectClip(list[target].id, openCompanion: false) }
    }

    /// ⌘1–⌘9 映射到当前页第 N 条（仅前 9 条，越界返回 nil）。
    func clipForShortcutNumber(_ key: String) -> ClipItem? {
        guard let index = KeyboardSemantics.clipIndex(forNumberKey: key, count: filteredClips.count) else {
            return nil
        }
        return filteredClips[index]
    }

    /// ⌃1–⌃9 / ⌥1–⌥9 分组直达映射：1=全部、2=收藏、3+ = 筛选条可见的用户分组（与顶部 Tab 一致，隐藏分组不可达）。
    func groupIDForShortcutNumber(_ number: Int) -> String? {
        let ids = filterIDs
        guard (1...9).contains(number), number <= ids.count else { return nil }
        return ids[number - 1]
    }

    /// 数字键字符串版本的分组直达映射。
    func groupIDForShortcutKey(_ key: String) -> String? {
        guard key.count == 1, let number = Int(key) else { return nil }
        return groupIDForShortcutNumber(number)
    }
}
