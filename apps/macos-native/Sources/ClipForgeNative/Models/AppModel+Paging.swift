import Foundation

/// 固定每页 20 条的翻页状态机与当前页快捷键映射；真实模式每次翻页都重新查询 Rust SQLite。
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
    func resetForMainShow() {
        clearSelection()
        let pageChanged = currentPage != 0
        if pageChanged {
            currentPage = 0
            if nativeClipsMode { reloadNativeClips() }
        }
        if nativeClipsMode && pageChanged {
            selectedClipID = nil
        } else if let first = filteredClips.first {
            selectClip(first.id, openCompanion: false)
        } else {
            selectedClipID = nil
        }
        NotificationCenter.default.post(name: .cfScrollToTop, object: nil)
    }

    /// 跳转到指定页（0-based），自动夹紧边界；翻页后锚定新页第 1 条并发滚动回顶信号。
    func goToPage(_ page: Int) {
        let clamped = min(max(page, 0), totalPages - 1)
        guard clamped != currentPage else { return }
        currentPage = clamped
        clearSelection()
        selectedClipID = nil
        if nativeClipsMode {
            reloadNativeClips()
        } else {
            ensureSelectionVisible()
        }
        NotificationCenter.default.post(name: .cfScrollToTop, object: nil)
    }

    /// ⌘1–⌘9 映射到当前页第 N 条（仅前 9 条，越界返回 nil）。
    func clipForShortcutNumber(_ key: String) -> ClipItem? {
        guard let index = KeyboardSemantics.clipIndex(forNumberKey: key, count: filteredClips.count) else {
            return nil
        }
        return filteredClips[index]
    }

    /// ⌃1–⌃9 / ⌥1–⌥9 分组直达映射：1=全部、2=收藏、3+ = 用户分组。
    func groupIDForShortcutNumber(_ number: Int) -> String? {
        guard (1...9).contains(number) else { return nil }
        let ids = ["all", "fav"] + groups.prefix(7).map(\.id)
        guard number <= ids.count else { return nil }
        return ids[number - 1]
    }

    /// 数字键字符串版本的分组直达映射。
    func groupIDForShortcutKey(_ key: String) -> String? {
        guard key.count == 1, let number = Int(key) else { return nil }
        return groupIDForShortcutNumber(number)
    }
}
