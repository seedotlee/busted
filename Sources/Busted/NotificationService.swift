import AppKit
import BustedCore
import UserNotifications

@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    enum Action: String { case view = "VIEW", finder = "FINDER", mute = "MUTE" }
    private let center = UNUserNotificationCenter.current()
    var onResponse: ((Action, UUID, UUID?) -> Void)?
    var onPermission: ((UNAuthorizationStatus) -> Void)?
    var onError: ((String) -> Void)?

    func start() {
        center.delegate = self
        let view = UNNotificationAction(identifier: Action.view.rawValue, title: "查看变更", options: [.foreground])
        let reveal = UNNotificationAction(identifier: Action.finder.rawValue, title: "在 Finder 中显示", options: [.foreground])
        let mute = UNNotificationAction(identifier: Action.mute.rawValue, title: "静音此 Skill 1 小时")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "single", actions: [view, reveal, mute], intentIdentifiers: []),
            UNNotificationCategory(identifier: "batch", actions: [view], intentIdentifiers: [])
        ])
        refresh(promptIfNeeded: true)
    }

    func refresh(promptIfNeeded: Bool = false) {
        Task {
            var settings = await center.notificationSettings()
            if promptIfNeeded, settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                settings = await center.notificationSettings()
            }
            onPermission?(settings.authorizationStatus)
        }
    }

    func post(_ summary: NotificationSummary) {
        Task {
            let auth = await center.notificationSettings().authorizationStatus
            onPermission?(auth)
            guard auth == .authorized || auth == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = summary.title; content.subtitle = summary.subtitle; content.body = summary.body
            content.sound = summary.sound ? .default : nil
            content.categoryIdentifier = summary.single ? "single" : "batch"
            content.threadIdentifier = "busted-changes"
            content.userInfo = ["batch": summary.batchID.uuidString, "primary": summary.primaryID.uuidString]
            do { try await center.add(.init(identifier: summary.batchID.uuidString, content: content, trigger: nil)) }
            catch { onError?("系统通知未送达：\(error.localizedDescription)") }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        defer { completionHandler() }
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier,
              let batch = (info["batch"] as? String).flatMap(UUID.init(uuidString:)) else { return }
        let primary = (info["primary"] as? String).flatMap(UUID.init(uuidString:))
        let action = Action(rawValue: response.actionIdentifier) ?? .view
        Task { @MainActor [weak self] in self?.onResponse?(action, batch, primary) }
    }
}
