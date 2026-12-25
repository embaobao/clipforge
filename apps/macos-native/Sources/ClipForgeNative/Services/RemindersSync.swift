import Foundation
import AppKit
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

    /// 是否处于 `.app` Bundle 中运行（裸二进制在 macOS 14–27 会被 TCC 拒绝或卡住权限弹窗）。
    static var isBundledApp: Bool {
        let path = Bundle.main.bundlePath
        return path.hasSuffix(".app") && !path.contains("/.build/")
    }

    /// 打开系统设置 → 隐私与安全性 → 提醒事项。
    static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") else { return }
        NSWorkspace.shared.open(url)
    }

    /// 申请 macOS 14+ 提醒事项完整访问权限（带 5s 超时与裸二进制防护，绝不卡死主线程）。
    @discardableResult
    func requestAccess() async -> Bool {
        guard Self.isBundledApp else {
            await MainActor.run {
                self.refreshStatus()
                self.lastError = "当前为未打包开发二进制，请从 ClipForgeNative.app 启动后再授权提醒事项"
            }
            return false
        }
        let store = self.store
        let result: Result<Bool, Error> = await withCheckedContinuation { continuation in
            let lock = NSLock()
            var finished = false
            let finish: (Result<Bool, Error>) -> Void = { value in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                continuation.resume(returning: value)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 5) {
                finish(.failure(NSError(
                    domain: "dev.clipforge.reminders",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "授权弹窗响应超时，请前往「系统设置 → 隐私与安全性 → 提醒事项」手动开启"]
                )))
            }
            Task.detached(priority: .userInitiated) {
                do {
                    let granted = try await store.requestFullAccessToReminders()
                    finish(.success(granted))
                } catch {
                    finish(.failure(error))
                }
            }
        }
        switch result {
        case .success(let granted):
            await MainActor.run {
                self.refreshStatus()
                self.lastError = granted ? nil : "未获得提醒事项权限，请在系统设置中手动开启"
            }
            return granted
        case .failure(let error):
            await MainActor.run {
                self.refreshStatus()
                self.lastError = error.localizedDescription
            }
            return false
        }
    }

    /// 幂等同步单条 Todo（优先本地列表，不强制走 iCloud；带超时保护绝不卡主）。
    func sync(todo: TodoItem) async -> Bool {
        guard isAuthorized else { return false }
        let store = self.store
        let ok = await Task.detached(priority: .userInitiated) { [weak self] () -> Bool in
            guard let self else { return false }
            do {
                let calendar = try self.ensureList()
                let marker = "clipforge-todo-\(todo.id.uuidString)"
                let existing = await self.fetchRemindersWithTimeout(in: calendar, timeoutSeconds: 4)
                if let reminder = existing.first(where: { $0.notes?.contains(marker) == true || $0.title == todo.text }) {
                    reminder.title = todo.text
                    reminder.isCompleted = todo.done
                    if reminder.notes?.contains(marker) != true {
                        reminder.notes = self.mergeNotes(reminder.notes, marker: marker)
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
                await MainActor.run { self.lastError = error.localizedDescription }
                return false
            }
        }.value
        return ok
    }

    /// 确保专属本地列表 `ClipForge` 存在：**严格优先 `.local` 本地源**，避免卡在 iCloud CalDAV。
    /// 若用户自行在系统「提醒事项」中开启 iCloud，macOS 会按系统机制自动同步。
    private func ensureList() throws -> EKCalendar {
        if let localExisting = store.calendars(for: .reminder).first(where: {
            $0.title == Self.listName && $0.source.sourceType == .local
        }) {
            return localExisting
        }
        if let anyExisting = store.calendars(for: .reminder).first(where: { $0.title == Self.listName }) {
            return anyExisting
        }
        let calendar = EKCalendar(for: .reminder, eventStore: store)
        calendar.title = Self.listName
        let source = store.sources.first(where: { $0.sourceType == .local })
            ?? store.defaultCalendarForNewReminders()?.source
            ?? store.sources.first
        guard let source else {
            throw NSError(
                domain: "dev.clipforge.reminders",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "找不到可用的本地提醒事项列表，请先打开系统「提醒事项」应用初始化"]
            )
        }
        calendar.source = source
        try store.saveCalendar(calendar, commit: true)
        return calendar
    }

    private func fetchRemindersWithTimeout(in calendar: EKCalendar, timeoutSeconds: TimeInterval) async -> [EKReminder] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[EKReminder], Never>) in
            let lock = NSLock()
            var finished = false
            let finish: ([EKReminder]) -> Void = { items in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                continuation.resume(returning: items)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) {
                finish([])
            }
            let predicate = store.predicateForReminders(in: [calendar])
            store.fetchReminders(matching: predicate) { reminders in
                finish(reminders ?? [])
            }
        }
    }

    private func mergeNotes(_ notes: String?, marker: String) -> String {
        guard let notes, !notes.isEmpty else { return marker }
        return notes.contains(marker) ? notes : "\(notes)\n\(marker)"
    }
}
