import Foundation

/// 外部派发与结果落盘：本机 CLI 流式、Apple 备忘录同步、复制结果与存入随记。
extension AppModel {
    /// 派发到指定外部 Agent：本机 CLI 走真实流式进程，Apple 备忘录走 NotesSync，其余走安全载荷。
    func dispatch(to agent: ExternalAgent, clip overrideClip: ClipItem? = nil) {
        guard let clip = overrideClip ?? currentClip else { return }
        if agent.runsLiveCLI {
            runLiveAgent(agent, clip: clip)
            return
        }
        if agent == .appleNotes {
            let archived = NotesSync.archiveNote(for: clip)
            activeKey = "ext-\(agent.rawValue)"
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                let outcome = self.notesSync.sync(note: archived)
                DispatchQueue.main.async {
                    switch outcome {
                    case .success:
                        self.applyDispatchResult(
                            DispatchResult(
                                head: "已派发 → Apple 备忘录",
                                body: "已传递 \(clip.content.count) 字符上下文（HTML 安全转义 · 幂等归档至「ClipForge」文件夹）。"
                            ),
                            agent: agent,
                            toast: "已连接并派发至 Apple 备忘录"
                        )
                    case .failure(let error):
                        _ = self.copyToPasteboardMarked(clip.content)
                        self.applyDispatchResult(
                            DispatchResult(
                                head: "已派发 → Apple 备忘录",
                                body: "归档失败：\(error.localizedDescription)。已改为剪贴板安全载荷（\(clip.content.count) 字符）。"
                            ),
                            agent: agent,
                            toast: "备忘录写入失败，已改为剪贴板载荷"
                        )
                    }
                }
            }
            return
        }
        let outcome = dispatcher.dispatch(clip, to: agent)
        clipboardWatcher?.markSelfWrite()
        applyDispatchResult(DispatchResult(head: outcome.head, body: outcome.body), agent: agent, toast: outcome.toast)
    }

    /// 应用快速直连派发结果。
    func applyDispatchResult(_ result: DispatchResult, agent: ExternalAgent, toast message: String) {
        spotlightRunningActionID = nil
        outputValidation = nil; autoCopyStatus = nil; editingResult = false
        dispatchResult = result
        activeKey = "ext-\(agent.rawValue)"
        bump()
        showToast(message)
    }

    /// 复制当前优化结果并提示；写回剪贴板时跳过自身重复采集。
    func pasteDispatchResult() {
        guard let result = dispatchResult else { return }
        _ = copyToPasteboardMarked(result.body)
        showToast("已复制结果 · 可在原处粘贴")
    }

    /// 把当前优化结果存入随记并收藏对应条目。
    func saveDispatchResultAsNote() {
        guard let clip = displayedCompanionClip ?? currentClip, let result = dispatchResult else { return }
        _ = core.addNote(title: "\(clip.app) · \(result.head)", body: result.body, category: .prompt)
        setClipFavorite(clipID: clip.id, favorite: true)
        syncPinnedSnapshotIfNeeded(clipID: clip.id, favorite: true)
        bump()
        showToast("已存入随记并收藏")
    }
}
