import Foundation
import UserNotifications

/// A weekly window is mentioned once while its reset is inside the next two days.
/// The same reset is not mentioned again. Several windows due together share one notice.
enum NoticeSupport {
    /// `UNUserNotificationCenter` crashes when the process has no app bundle.
    static var available: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }
}

enum WeeklyReminder {
    static let lead: TimeInterval = 2 * 24 * 3_600
    static let enabledKey = "QuotaBoard.weeklyReminder"

    static var enabled: Bool {
        if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    struct Item: Equatable, Sendable {
        var key: String
        var account: String
        var label: String
        var remainingPercent: Double
        var resetsAt: Date
    }

    struct Plan: Equatable {
        var send: [Item]
        var seen: Set<String>
    }

    static func isWeekly(_ label: String) -> Bool {
        label.contains("每周")
    }

    static func due(_ snapshots: [ProviderSnapshot], now: Date = .now) -> [Item] {
        snapshots.flatMap { snapshot in
            snapshot.windows.compactMap { window -> Item? in
                guard isWeekly(window.label), let resetsAt = window.resetsAt else { return nil }
                let remaining = resetsAt.timeIntervalSince(now)
                guard remaining > 0, remaining <= lead else { return nil }
                let stamp = Int(resetsAt.timeIntervalSince1970)
                return Item(
                    key: "\(snapshot.billingIdentity)|\(window.id)|\(stamp)",
                    account: snapshot.name,
                    label: window.label,
                    remainingPercent: window.remainingPercent,
                    resetsAt: resetsAt
                )
            }
        }
        .sorted { $0.resetsAt < $1.resetsAt }
    }

    static func plan(due: [Item], seen: Set<String>) -> Plan {
        Plan(send: due.filter { !seen.contains($0.key) }, seen: Set(due.map(\.key)))
    }

    static func message(_ items: [Item], now: Date = .now) -> (title: String, body: String) {
        if items.count == 1, let item = items.first {
            return (headline(item), "剩余 \(Int(item.remainingPercent.rounded()))%，\(when(item.resetsAt, now: now))")
        }
        let body = items.map { item in
            "\(headline(item)) 剩余 \(Int(item.remainingPercent.rounded()))%，\(when(item.resetsAt, now: now))"
        }.joined(separator: "\n")
        return ("\(items.count) 个每周额度即将重置", body)
    }

    private static func headline(_ item: Item) -> String {
        "\(item.account) · \(item.label)"
    }

    private static func when(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        if days > 0, hours == 0 { return "\(days) 天后重置" }
        return Format.reset(date, now: now)
    }
}

enum ReminderMemory {
    struct Document: Codable {
        var seen: [String]
    }

    static func fileURL(home: URL = CredentialPaths.home) -> URL {
        home.appendingPathComponent(".quota-board/reminders.json")
    }

    static func load(from url: URL = fileURL()) -> (primed: Bool, seen: Set<String>) {
        guard
            let data = try? Data(contentsOf: url),
            let document = try? JSONDecoder().decode(Document.self, from: data)
        else { return (false, []) }
        return (true, Set(document.seen))
    }

    static func save(_ seen: Set<String>, to url: URL = fileURL()) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Document(seen: seen.sorted()))
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Log.app.notice("saving weekly reminders failed: \(Log.describe(error))")
        }
    }
}

@MainActor
final class ReminderCoordinator {
    private let notifier = ResetNotifier()
    private var delivering = false
    private var pending: [ProviderSnapshot]?

    func consider(_ snapshots: [ProviderSnapshot], now: Date = .now) {
        guard NoticeSupport.available, WeeklyReminder.enabled else { return }
        if delivering {
            pending = snapshots
            return
        }
        let memory = ReminderMemory.load()
        let due = WeeklyReminder.due(snapshots, now: now)
        let plan = WeeklyReminder.plan(due: due, seen: memory.seen)
        if plan.send.isEmpty {
            if !memory.primed || plan.seen != memory.seen {
                ReminderMemory.save(plan.seen)
            }
            return
        }
        delivering = true
        let seen = plan.seen
        let send = plan.send
        Task {
            let posted = await notifier.deliver(send, now: now)
            delivering = false
            if posted { ReminderMemory.save(seen) }
            if let waiting = pending {
                pending = nil
                consider(waiting, now: now)
            }
        }
    }
}

final class NoticePresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    var onOpen: @MainActor () -> Void = {}

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let open = onOpen
        await MainActor.run { open() }
    }
}

@MainActor
final class ResetNotifier {
    private var reportedDenial = false

    func deliver(_ items: [WeeklyReminder.Item], now: Date = .now) async -> Bool {
        guard !items.isEmpty else { return true }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let allowed: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            allowed = true
        case .notDetermined:
            allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
        case .denied:
            allowed = false
        @unknown default:
            allowed = false
        }
        guard allowed else {
            if !reportedDenial {
                reportedDenial = true
                Log.app.notice("weekly reminder skipped: notifications are off")
            }
            return false
        }
        let message = WeeklyReminder.message(items, now: now)
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        content.sound = .default
        content.threadIdentifier = "quota-board.weekly"
        let request = UNNotificationRequest(identifier: "quota-board.weekly", content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
            Log.app.notice("weekly reminder failed: \(Log.describe(error))")
            return false
        }
    }
}
