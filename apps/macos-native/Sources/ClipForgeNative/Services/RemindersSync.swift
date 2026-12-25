import Foundation
import EventKit

/// Apple 提醒事项同步：真实调用 EventKit，把 Todo 写入专属列表 `ClipForge`（macOS 14+ 完整访问权限）。
final class RemindersSync: ObservableObject {
    static let listName = "ClipForge"

    @Published private(set) var authorizationStatus: EKAuthorizationStatus
    @Published private(set) var lastError: String?

    private let store = EKEventStore()

    init() {
        authorizationStatus = EKEventStore.authorizationStatus(for: .reminder)
    }

    func refreshStatus() {
        authorizationStatus = EKEventStore.authorizationStatus(for: .reminder)
    }

    var isAuthorized: Bool {
        authorizationStatus == .fullAccess
    }

    var isDeniedOrRestricted: Bool {
        authorizationStatus == .denied || authorizationStatus == .restricted
    }

    var canRequest: Bool {
        authorizationStatus == .notDetermined
    }

    /// 真实授权状态的中文描述（设置中心直接展示）。
    var statusText: String {
        switch authorizationStatus {
        case .fullAccess: return "已授权（完全访问）"
        case .writeOnly: return "仅写入"
        case .denied: return "已拒绝"
        case .restricted: return "受系统限制"
        case .notDetermined: return "未请求"
        case .authorized: return "已授权"
        @unknown default: return "未知"
        }
    }

    /// 申请 macOS 14+ 提醒事项完整访问权限。
    @discardableResult
    func requestAccess() async -> Bool {
        do {
            let granted = try await store.requestFullAccessToReminders()
            await MainActor.run {
                self.refreshStatus()
                self.lastError = granted ? nil : "用户未授权提醒事项访问"
            }
            return granted
        } catch {
            await MainActor.run {
                self.lastError = error.localizedDescription
                self.refreshStatus()
            }
            return false
        }
    }

    /// 幂等同步单条 Todo：优先按 `clipforge-todo-<uuid>` 标记匹配，其次按标题匹配；随后写入完成状态。
    func sync(todo: TodoItem) async -> Bool {
        guard isAuthorized else { return false }
        do {
            let calendar = try ensureList()
            let marker = "clipforge-todo-\(todo.id.uuidString)"
            let existing = await fetchReminders(in: calendar)
            if let reminder = existing.first(where: { $0.notes?.contains(marker) == true || $0.title == todo.text }) {
                reminder.title = todo.text
                reminder.isCompleted = todo.done
                if reminder.notes?.contains(marker) != true {
                    reminder.notes = mergeNotes(reminder.notes, marker: marker)
                }
                try store.save(reminder, commit: true)
            } else {
                let reminder = EKReminder(eventStore: store)
                reminder.calendar = calendar
                reminder.title = todo.text
                reminder.isCompleted = todo.done
                reminder.notes = marker
                try store.save(reminder, commit: true)
            }
            await MainActor.run { self.lastError = nil }
            return true
        } catch {
            return false
        }
    }

    /// 确保专属列表 `ClipForge` 存在，不存在则创建。
    private func ensureList() throws -> EKCalendar {
        if let existing = store.calendars(for: .reminder).first(where: { $0.title == Self.listName }) {
            return existing
        }
        let calendar = EKCalendar(for: .reminder, eventStore: store)
        calendar.title = Self.listName
        let source = store.defaultCalendarForNewReminders()?.source
            ?? store.sources.first(where: { $0.sourceType == .local })
            ?? store.sources.first
        guard let source else {
            throw NSError(
                domain: "dev.clipforge.reminders",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "找不到可用的提醒事项账户（请先在系统提醒事项中登录 iCloud 或创建本地列表）"]
            )
        }
        calendar.source = source
        try store.saveCalendar(calendar, commit: true)
        return calendar
    }

    private func fetchReminders(in calendar: EKCalendar) async -> [EKReminder] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[EKReminder], Never>) in
            let predicate = store.predicateForReminders(in: [calendar])
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: reminders ?? [])
            }
        }
    }

    private func mergeNotes(_ notes: String?, marker: String) -> String {
        guard let notes, !notes.isEmpty else { return marker }
        return notes.contains(marker) ? notes : "\(notes)\n\(marker)"
    }
}
