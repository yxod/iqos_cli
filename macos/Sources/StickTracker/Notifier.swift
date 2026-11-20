import StickCore
import Foundation
import UserNotifications

/// Системные уведомления: лимит и заряд.
enum Notifier {
    /// Без собранного .app (например, `swift run`) центра уведомлений нет — тогда молчим.
    private static var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        // Показываем баннер, даже если панель приложения открыта.
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .sound])
        }
    }
    private static let delegate = Delegate()

    static func requestAccess() {
        guard available else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = delegate
        c.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// `id` — одно уведомление каждого типа: новое заменяет старое в Центре уведомлений.
    static func post(id: String, title: String, body: String) {
        guard available else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = delegate
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        c.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    static func authorizationStatus(_ done: @escaping (UNAuthorizationStatus) -> Void) {
        guard available else { done(.denied); return }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            DispatchQueue.main.async { done(s.authorizationStatus) }
        }
    }
}
