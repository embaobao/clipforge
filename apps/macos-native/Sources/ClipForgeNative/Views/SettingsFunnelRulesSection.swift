import SwiftUI
import AppKit

/// 设置页「分组、标签与漏斗规则」：自包含分区，数据与回调经构造参数注入（不依赖 `AppModel`），协调者数行即可挂进 `SettingsCenterView`。
/// 顶部 4 段轻量分段：漏斗规则 / AI 协议预览 / 分组管理 / 标签清理；规则自持 `@State` 并落盘 `TagGroupFunnelStore`（可注入 UserDefaults suite）。
/// 回调约定：`onGroupsChanged` 收到最新完整分组列表（删除分组时宿主需把引用该分组的条目 `groupID` 置 nil，回到未分组）；
/// 标签回调为「全库同步」语义，宿主可用 `TagGroupMetaStore` 的纯函数算出新标签后写回剪贴板库。
struct SettingsFunnelRulesSection: View {
    let clips: [ClipItem]
    let groups: [ClipGroup]
    /// 用户自建标签（零引用清理候选来源）；不传则只展示条目里实际出现的标签。
    var customTags: [String] = []
    /// 漏斗规则 / 分组的落盘目标。`TagGroupFunnelStore` 是无实例 enum，故注入其 UserDefaults suite；默认 `.standard`。
    var defaults: UserDefaults = .standard
    let onGroupsChanged: ([ClipGroup]) -> Void
    let onRenameTag: (_ old: String, _ new: String) -> Void
    let onMergeTag: (_ source: String, _ target: String) -> Void
    let onDeleteTag: (_ tag: String) -> Void
    /// 用给定规则回填历史，返回实际补标的条目数。
    let onBackfillHistory: ([FunnelRule]) -> Int

    /// 行内提示（4 秒后自动消失）。
    private struct Notice: Equatable { var text: String; var isError: Bool }
    /// 需二次确认的操作：导入会整体替换规则；删分组 / 删标签只摘标记、不删条目。
    private enum Pending: Equatable { case importRules([FunnelRule]), deleteGroup(String), deleteTag(String) }
    private struct TagRow: Identifiable { var tag: String; var count: Int; var id: String { tag } }
    private struct Draft { var name = ""; var match = ""; var tags = ""; var groupID = ""; var stop = false }
    private static let tabs = [SegmentItem(id: "rules", title: "漏斗规则"), SegmentItem(id: "preview", title: "AI 协议预览"), SegmentItem(id: "groups", title: "分组管理"), SegmentItem(id: "tags", title: "标签清理")]
    private static let previewSegments = [SegmentItem(id: "nl", title: "自然语言规范"), SegmentItem(id: "json", title: "JSON 协议")]

    @Environment(\.cfCopyToPasteboard) private var copyToPasteboard
    @State private var tab = "rules"
    @State private var rules: [FunnelRule]
    @State private var localGroups: [ClipGroup]
    @State private var hitCounts: [String: Int] = [:]
    @State private var notice: Notice?
    @State private var pending: Pending?
    @State private var previewMode = "nl"
    @State private var addingRule = false
    @State private var draft = Draft()
    @State private var newGroupName = ""
    @State private var renamingGroupID: String?
    @State private var renamingTag: String?

    init(clips: [ClipItem], groups: [ClipGroup], customTags: [String] = [], defaults: UserDefaults = .standard,
         onGroupsChanged: @escaping ([ClipGroup]) -> Void, onRenameTag: @escaping (String, String) -> Void,
         onMergeTag: @escaping (String, String) -> Void, onDeleteTag: @escaping (String) -> Void,
         onBackfillHistory: @escaping ([FunnelRule]) -> Int) {
        self.clips = clips; self.groups = groups; self.customTags = customTags; self.defaults = defaults
        self.onGroupsChanged = onGroupsChanged; self.onRenameTag = onRenameTag; self.onMergeTag = onMergeTag
        self.onDeleteTag = onDeleteTag; self.onBackfillHistory = onBackfillHistory
        _rules = State(initialValue: TagGroupFunnelStore.load(from: defaults))
        // 宿主尚未接入分组时的兜底：空列表回退到落盘 / 默认分组，保证本分区自洽可用。
        _localGroups = State(initialValue: groups.isEmpty ? TagGroupMetaStore.loadGroups(from: defaults) : groups)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            segmentTrack(Self.tabs, selection: $tab)
            if let notice {
                banner(notice.text, icon: notice.isError ? "exclamationmark.triangle.fill" : "info.circle.fill", tint: notice.isError ? CFColor.red : CFColor.blueInk, background: notice.isError ? CFColor.redSoft : CFColor.blueSoft, actions: { EmptyView() })
            }
            if let pending { confirmBanner(pending) }
            switch tab {
            case "preview": previewPane
            case "groups": groupsPane
            case "tags": tagsPane
            default: rulesPane
            }
        }
        .task(id: rules) { await refreshHits() }
        .task(id: notice) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            notice = nil
        }
        .onChange(of: clips) { Task { await refreshHits() } }
        .onChange(of: groups) { _, next in localGroups = next }
    }

    // MARK: - ① 漏斗规则

    private var rulesPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("按「层级 → 优先级」逐条匹配；命中数为对当前历史的试匹配，改规则不会改动已有条目，需「回填历史」才补标。")
                    .font(.cfSans(11)).foregroundStyle(CFColor.ink3).lineLimit(2)
                Spacer(minLength: 0)
                CFButton("恢复默认", height: 26) {
                    commit(TagGroupFunnelEngine.builtInRules); TagGroupFunnelStore.resetToDefaults(in: defaults)
                    show("已恢复 \(TagGroupFunnelEngine.builtInRules.count) 条内置规则，自定义规则已移除")
                }
                CFButton("一键回填历史", kind: .blue, height: 26) {
                    let count = onBackfillHistory(rules)  // 宿主按当前规则批量补标，返回实际补标的条目数
                    show(count > 0 ? "已回填历史：\(count) 条条目补上了标签" : "历史条目都已按当前规则打标，无需补标")
                }
            }
            ForEach(FunnelLayer.allCases) { layer in
                let items = TagGroupFunnelEngine.ordered(rules.filter { $0.layer == layer })
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel("\(["①", "②", "③", "④"][layer.rawValue - 1]) \(layer.title)").padding(.horizontal, 2)
                    PreferenceGroupCard {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, rule in
                            if index > 0 { RowDivider() }
                            ruleRow(rule, position: index, total: items.count)
                        }
                    }
                }
            }
            if addingRule { addRuleForm } else { CFButton("+ 新增自定义规则", kind: .ghost, height: 26) { addingRule = true } }
        }
    }

    private func ruleRow(_ rule: FunnelRule, position: Int, total: Int) -> some View {
        // 副标题：条件走自然语言渲染器，动作用「加标签 / 标签进组 / 标记敏感」概括。
        var actions: [String] = rule.addTags.isEmpty ? [] : ["加标签 " + rule.addTags.joined(separator: "、")]
        if let groupID = rule.assignGroupID { actions.append("标签进组「\(groupName(groupID))」") }
        if rule.markSensitive { actions.append("标记敏感") }
        return HStack(alignment: .center, spacing: 10) {
            TogglePill(isOn: Binding(get: { rule.enabled }, set: { _ in commit(TagGroupFunnelStore.toggleEnabled(id: rule.id, in: rules)) }))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(rule.name).font(.cfSans(12.5, .medium)).foregroundStyle(rule.enabled ? CFColor.ink : CFColor.ink3).lineLimit(1)
                    if rule.stopOnMatch { StatusPill(text: "命中即停止", fg: CFColor.amber, bg: CFColor.amberSoft) }
                    StatusPill(text: "命中 \(hitCounts[rule.id] ?? 0) 条", fg: CFColor.blueInk, bg: CFColor.blueSoft)
                }
                Text("条件：\(FunnelRuleSpecRenderer.describe(rule.condition)) ｜ 动作：\(actions.isEmpty ? "无" : actions.joined(separator: "；"))")
                    .font(.cfSans(10.5)).foregroundStyle(CFColor.ink2).lineLimit(2)
            }
            Spacer(minLength: 8)
            arrow("chevron.up", help: "上移优先级", disabled: position == 0) { commit(TagGroupMetaStore.moveRule(rule.id, by: -1, in: rules)) }
            arrow("chevron.down", help: "下移优先级", disabled: position == total - 1) { commit(TagGroupMetaStore.moveRule(rule.id, by: 1, in: rules)) }
            if rule.layer == .custom { CFButton("删除", kind: .ghost, height: 24) { commit(TagGroupFunnelStore.remove(id: rule.id, from: rules)) } }
        }
        .padding(.vertical, 7)
        .opacity(rule.enabled ? 1 : 0.6)
    }

    private var addRuleForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                field("规则名称，如：发票报销", text: $draft.name, width: 150)
                field("关键词 / 域名，逗号分隔；含 . 视为域名", text: $draft.match, width: 220)
                field("追加多标签，逗号分隔", text: $draft.tags, width: 140)
                dropdown(draft.groupID.isEmpty ? "不进组" : "进组「\(groupName(draft.groupID))」", help: "命中后建议归入该分组（标签进组）") {
                    Button("不进组") { draft.groupID = "" }
                    ForEach(localGroups) { group in Button(group.name) { draft.groupID = group.id } }
                }
            }
            HStack(spacing: 8) {
                Text("预览：\(FunnelRuleSpecRenderer.describe(draftCondition))").font(.cfSans(10.5)).foregroundStyle(CFColor.ink3).lineLimit(1)
                Spacer(minLength: 0)
                TogglePill(isOn: $draft.stop)
                Text("命中即停止").font(.cfSans(11)).foregroundStyle(CFColor.ink2)
                CFButton("取消", kind: .ghost, height: 26) { addingRule = false }
                CFButton("保存规则", kind: .blue, height: 26, action: addCustomRule)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.well))
    }

    /// 逗号 / 顿号 / 分号 / 空白分隔。ponytail: 「含 . 视为域名」是简化，更复杂的条件走 JSON 协议导入。
    private func splitTokens(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0.isWhitespace || ",，、;；".contains($0) }).map(String.init)
    }

    private var draftCondition: FunnelCondition {
        let tokens = splitTokens(draft.match)
        return FunnelCondition(domains: tokens.filter { $0.contains(".") }, keywords: tokens.filter { !$0.contains(".") })
    }

    /// 新增自定义规则：id 唯一、追加到 L4 末尾、标签统一带 `#` 并去重；名称 / 匹配词 / 标签缺一不可。
    private func addCustomRule() {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = splitTokens(draft.match)
        let tags = TagGroupFunnelEngine.dedupe(splitTokens(draft.tags).map { $0.hasPrefix("#") ? $0 : "#" + $0 })
        guard !name.isEmpty, !tokens.isEmpty, !tags.isEmpty else { show("规则名称、关键词 / 域名和追加标签都不能为空", error: true); return }
        let priority = (rules.filter { $0.layer == .custom }.map(\.priority).max() ?? 0) + 10  // 追加到 L4 末尾
        let rule = FunnelRule(id: "custom.\(UUID().uuidString.prefix(8).lowercased())", name: name, layer: .custom, stopOnMatch: draft.stop, priority: priority, condition: draftCondition, addTags: tags, assignGroupID: draft.groupID.isEmpty ? nil : draft.groupID)
        commit(TagGroupFunnelStore.upsert(rule, into: rules))
        addingRule = false
        draft = Draft()
        show("已新增规则「\(name)」")
    }

    // MARK: - ② AI 协议预览

    private var previewPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                segmentTrack(Self.previewSegments, selection: $previewMode)
                Spacer(minLength: 8)
                CFButton("复制规范给 Agent", height: 26) {
                    // 走宿主注入的剪贴板服务（宿主可先标记自身写回，避免被监听器采集成新条目）。
                    let ok = copyToPasteboard(protocolText)
                    show(ok ? "已复制\(previewMode == "json" ? "JSON 协议" : "自然语言规范")，可直接粘贴给 Agent" : "复制失败：剪贴板写入被拒绝", error: !ok)
                }
                CFButton("粘贴 JSON 导入", height: 26, action: importFromPasteboard)
            }
            ScrollView(.vertical) {
                Text(protocolText)
                    .font(previewMode == "json" ? .cfMono(10.5) : .cfSans(11.5)).foregroundStyle(CFColor.ink).lineSpacing(3)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(12)
            }
            .frame(height: 380)
            .background(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.well))
        }
    }

    private var protocolText: String {
        previewMode == "json" ? (try? FunnelRuleSpecRenderer.renderJSONProtocol(rules: rules)) ?? "JSON 渲染失败" : FunnelRuleSpecRenderer.renderNaturalLanguage(rules: rules)
    }

    /// 读剪贴板 → 协议校验 → 进入二次确认；校验失败只提示，不动现有规则。
    private func importFromPasteboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { show("剪贴板没有可导入的 JSON 文本，请先复制 Agent 生成的规则协议", error: true); return }
        do { pending = .importRules(try TagGroupFunnelStore.importJSON(text)) }
        catch { show(Self.importErrorText(error), error: true) }
    }

    private static func importErrorText(_ error: Error) -> String {
        switch error as? FunnelImportError {
        case .unsupportedSchema(let version)?: return "不支持的协议版本 \(version)（当前 \(FunnelProtocolPayload.currentVersion)）"
        case .invalidRuleIDs?: return "规则 id 不能为空且必须唯一，原规则未被改动"
        case nil: return "剪贴板文本不是有效的规则 JSON：\(error.localizedDescription)"
        }
    }

    // MARK: - ③ 分组管理

    private var groupsPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("主面板常驻最多 4 个分组；自动多标签只用于搜索组合与详情页，不占分组位。")
                    .font(.cfSans(11)).foregroundStyle(CFColor.ink3).lineLimit(2)
                Spacer(minLength: 0)
                field("新分组名称", text: $newGroupName, width: 130).onSubmit(addGroup)
                CFButton("新建分组", height: 26, action: addGroup).disabled(localGroups.count >= 4)
                    .help(localGroups.count >= 4 ? "最多 4 个分组，请先删除现有分组" : "新建后可在漏斗规则里选「标签进组」")
            }
            PreferenceGroupCard {
                if localGroups.isEmpty { Text("暂无分组：新建后可在主面板拖拽条目归组，或在漏斗规则里设置「标签进组」").font(.cfSans(12)).foregroundStyle(CFColor.ink3).padding(.vertical, 14) }
                ForEach(Array(localGroups.enumerated()), id: \.element.id) { index, group in
                    if index > 0 { RowDivider() }
                    groupRow(group, position: index, total: localGroups.count)
                }
            }
        }
    }

    private func groupRow(_ group: ClipGroup, position: Int, total: Int) -> some View {
        HStack(spacing: 10) {
            if renamingGroupID == group.id {
                InlinePillEditor(initialText: group.name, placeholder: "分组名…", width: 120, height: 24, onCommit: { renameGroup(group, to: $0) }, onCancel: { renamingGroupID = nil })
            } else {
                Text(group.name).font(.cfSans(12.5, .medium)).foregroundStyle(CFColor.ink).lineLimit(1)
            }
            Text("\(clips.filter { $0.groupID == group.id }.count) 条条目 · \(group.rule)").font(.cfSans(10.5)).foregroundStyle(CFColor.ink3).lineLimit(1)
            Spacer(minLength: 8)
            arrow("chevron.up", help: "上移分组", disabled: position == 0) { updateGroups { TagGroupMetaStore.moveGroup(group.id, by: -1, in: $0) } }
            arrow("chevron.down", help: "下移分组", disabled: position == total - 1) { updateGroups { TagGroupMetaStore.moveGroup(group.id, by: 1, in: $0) } }
            CFButton("重命名", height: 24) { renamingGroupID = group.id }
            CFButton("删除", kind: .ghost, height: 24) { pending = .deleteGroup(group.id) }
        }
        .padding(.vertical, 7)
    }

    // MARK: - ④ 标签清理

    private var unusedTags: [String] { TagGroupMetaStore.unusedTags(customTags: customTags, clips: clips) }
    /// 条目里实际出现的标签 + 零引用的自建标签（计数 0），供列表统一展示。
    private var tagRows: [TagRow] {
        TagGroupMetaStore.collectTagStats(from: clips).map { TagRow(tag: $0.tag, count: $0.count) } + unusedTags.map { TagRow(tag: $0, count: 0) }
    }

    private var tagsPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(unusedTags.isEmpty ? "没有零引用标签。重命名 / 合并会同步全库条目；删除只摘除标签，不删剪贴板条目。" : "有 \(unusedTags.count) 个零引用标签（已建但没有任何条目使用），可一键清理。")
                    .font(.cfSans(11)).foregroundStyle(CFColor.ink3).lineLimit(2)
                Spacer(minLength: 0)
                if !unusedTags.isEmpty { CFButton("清理零引用标签（\(unusedTags.count)）", height: 26, action: cleanUnusedTags) }
            }
            PreferenceGroupCard {
                if tagRows.isEmpty { Text("暂无标签：复制内容后由漏斗规则自动打标，或在主面板把条目拖到标签上").font(.cfSans(12)).foregroundStyle(CFColor.ink3).padding(.vertical, 14) }
                ForEach(tagRows) { row in
                    if row.id != tagRows.first?.id { RowDivider() }
                    tagRow(row)
                }
            }
        }
    }

    private func tagRow(_ row: TagRow) -> some View {
        let others = tagRows.map(\.tag).filter { $0 != row.tag }
        return HStack(spacing: 10) {
            if renamingTag == row.tag {
                InlinePillEditor(initialText: row.tag, placeholder: "标签名…", width: 110, height: 24, onCommit: { renameTag(row.tag, to: $0) }, onCancel: { renamingTag = nil })
            } else {
                Text(row.tag.hasPrefix("#") ? row.tag : "#" + row.tag).font(.cfMono(11.5, .medium)).foregroundStyle(CFColor.ink).lineLimit(1)
            }
            Text("\(row.count) 条").font(.cfSans(10.5)).foregroundStyle(CFColor.ink3)
            Spacer(minLength: 8)
            CFButton("重命名", height: 24) { renamingTag = row.tag }
            dropdown("合并到…", help: "把该标签并入另一标签，全库同步去重") {
                ForEach(others, id: \.self) { target in Button("#\(target)") { onMergeTag(row.tag, target); show("已把 #\(row.tag) 并入 #\(target)，全库同步去重") } }
            }
            .disabled(others.isEmpty)
            CFButton("删除", kind: .ghost, height: 24) { pending = .deleteTag(row.tag) }
        }
        .padding(.vertical, 7)
    }

    // MARK: - 写入：分组 / 标签 / 二次确认

    /// 分组修改单一出口：更新状态 → 落盘 → 通知宿主同步到剪贴板库。
    private func updateGroups(_ transform: ([ClipGroup]) -> [ClipGroup]) {
        localGroups = transform(localGroups)
        TagGroupMetaStore.saveGroups(localGroups, to: defaults)
        onGroupsChanged(localGroups)
    }
    private func groupName(_ id: String) -> String { localGroups.first(where: { $0.id == id })?.name ?? id }
    private func show(_ text: String, error: Bool = false) { notice = Notice(text: text, isError: error) }
    private func addGroup() {
        let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard localGroups.count < 4 else { show("主面板常驻最多 4 个分组", error: true); return }
        updateGroups { $0 + [ClipGroup(id: "g_\(UUID().uuidString.prefix(8).lowercased())", name: name, rule: "手动归组")] }
        newGroupName = ""
        show("已新建分组「\(name)」")
    }
    private func renameGroup(_ group: ClipGroup, to raw: String) {
        renamingGroupID = nil
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != group.name else { return }
        updateGroups { $0.map { $0.id == group.id ? ClipGroup(id: $0.id, name: name, rule: $0.rule) : $0 } }
    }
    private func renameTag(_ old: String, to raw: String) {
        renamingTag = nil
        let new = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new.caseInsensitiveCompare(old) != .orderedSame else { return }
        onRenameTag(old, new)
        show("已把 #\(old) 重命名为 #\(new)，全库同步")
    }
    /// 一键清理零引用标签：只摘标签，逐个走宿主的删除回调（宿主同步从自建标签表移除）。
    private func cleanUnusedTags() {
        let tags = unusedTags
        tags.forEach(onDeleteTag)
        show("已清理 \(tags.count) 个零引用标签（只摘标签，未删除任何条目）")
    }
    private func run(_ action: Pending) {
        switch action {
        case .importRules(let imported): commit(imported); show("已导入 \(imported.count) 条规则")
        case .deleteGroup(let id): let name = groupName(id); updateGroups { $0.filter { $0.id != id } }; pending = nil; show("已删除分组「\(name)」，条目已回到未分组")
        case .deleteTag(let tag): onDeleteTag(tag); pending = nil; show("已摘除标签 #\(tag)（未删除任何条目）")
        }
    }

    // MARK: - 规则：提交 / 试匹配

    /// 规则修改单一出口：更新状态 → 落盘 → 关闭进行中的确认。
    private func commit(_ updated: [FunnelRule]) {
        rules = updated
        TagGroupFunnelStore.save(updated, to: defaults)
        pending = nil
    }

    /// 后台试匹配：规则与条目快照送入 detached 任务，回主线程写入命中数；规则或条目变化时重算。
    private func refreshHits() async {
        let snapshotRules = rules, snapshotClips = clips
        let counts = await Task.detached(priority: .userInitiated) { TagGroupMetaStore.trialHitCounts(snapshotRules, clips: snapshotClips) }.value
        if !Task.isCancelled { hitCounts = counts }
    }

    // MARK: - 横幅：行内提示 / 二次确认

    private func banner<Action: View>(_ text: String, icon: String, tint: Color, background: Color, @ViewBuilder actions: () -> Action) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
            Text(text).font(.cfSans(11)).foregroundStyle(CFColor.ink).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            actions()
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(background))
    }

    /// 破坏性操作的二次确认：导入整体替换规则；删分组 / 删标签只摘标记、不删条目。
    private func confirmBanner(_ action: Pending) -> some View {
        var message = "", title = "确认"
        switch action {
        case .importRules(let imported): message = "将用剪贴板中的 \(imported.count) 条规则替换现有全部 \(rules.count) 条规则，此操作不可撤销"; title = "确认导入"
        case .deleteGroup(let id): message = "删除分组「\(groupName(id))」不删剪贴板条目，条目将回到未分组"; title = "删除分组"
        case .deleteTag(let tag): message = "删除标签 #\(tag) 只摘除条目上的标记，不删剪贴板条目"; title = "删除标签"
        }
        return banner(message, icon: "exclamationmark.triangle.fill", tint: CFColor.amber, background: CFColor.amberSoft) {
            CFButton("取消", kind: .ghost, height: 24) { pending = nil }
            CFButton(title, kind: .blue, height: 24) { run(action) }
        }
    }

    // MARK: - 共用小控件（与主面板同一视觉语言，无原生边框）

    /// 轻量分段条：well 胶囊槽 + 抬升激活片，同 `SlidingSegmentTrack` 的视觉，不带拖放 / 改名语义。
    private func segmentTrack(_ items: [SegmentItem], selection: Binding<String>) -> some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let active = item.id == selection.wrappedValue
                Button { selection.wrappedValue = item.id } label: {
                    Text(item.title).font(.cfSans(11.5, active ? .semibold : .medium)).foregroundStyle(active ? CFColor.ink : CFColor.ink2).lineLimit(1)
                        .padding(.horizontal, 11).frame(height: 24).background { if active { Capsule(style: .continuous).fill(CFColor.elevated) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(NoChromeButtonStyle())
            }
        }
        .padding(4)
        .background(Capsule(style: .continuous).fill(CFColor.well))
    }
    /// 浅底无边框输入框（同「按应用规则」手工输入框）。
    private func field(_ placeholder: String, text: Binding<String>, width: CGFloat) -> some View {
        TextField("", text: text, prompt: Text(placeholder).foregroundColor(CFColor.ink3))
            .textFieldStyle(.plain).font(.cfSans(11.5)).foregroundStyle(CFColor.ink)
            .padding(.horizontal, 9).frame(width: width, height: 26)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.well))
    }
    /// 下拉菜单：well 圆角标签 + 无边框按钮样式（原生 bordered 控件在无框玻璃窗口里会带黑框，这里不用）。
    private func dropdown<Content: View>(_ title: String, help: String, @ViewBuilder items: () -> Content) -> some View {
        Menu { items() } label: {
            HStack(spacing: 3) {
                Text(title).font(.cfSans(11.5, .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold))
            }
            .foregroundStyle(CFColor.ink).padding(.horizontal, 9).frame(height: 24).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.well))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(help)
    }

    private func arrow(_ symbol: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
                .foregroundStyle(disabled ? CFColor.ink3.opacity(0.45) : CFColor.ink2)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(NoChromeButtonStyle()).disabled(disabled)
        .help(help)
    }
}
