#if !os(tvOS) // tvOS has no notification actions or attachments
import Foundation
import UserNotifications

/// macOS notifications for ConsoleWatch events, with a "Jogar" button that connects.
@MainActor
final class ConsoleNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ConsoleNotifier()
    nonisolated static let category = "console"
    nonisolated static let playAction = "play"
    private var asked = false

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let play = UNNotificationAction(identifier: Self.playAction, title: "Jogar", options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [play], intentIdentifiers: [])])
    }

    func post(_ event: ConsoleWatch.Event, cover: Data?) {
        let center = UNUserNotificationCenter.current()
        if !asked {
            asked = true
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = Self.category
        let console: String
        switch event {
        case .turnedOn(let name):
            console = name
            content.title = "\(name) ligou"
            content.body = "O console saiu do repouso."
        case .startedGame(let name, let game, _):
            console = name
            content.title = game
            content.body = "Aberto no \(name)."
            // The system moves an attached file away, so it gets a copy of the cached cover.
            if let cover {
                let png = cover.starts(with: [0x89, 0x50, 0x4E, 0x47])
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + (png ? ".png" : ".jpg"))
                if (try? cover.write(to: file)) != nil,
                   let attachment = try? UNNotificationAttachment(identifier: "cover", url: file) {
                    content.attachments = [attachment]
                }
            }
        }
        content.userInfo = ["console": console]
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let console = response.notification.request.content.userInfo["console"] as? String
        let play = response.actionIdentifier == Self.playAction
        await MainActor.run {
            var c = URLComponents()
            c.scheme = "lanplay"
            c.host = play ? "conectar" : "abrir"
            if let console { c.queryItems = [URLQueryItem(name: "console", value: console)] }
            if let url = c.url { IntentRouter.deliver(url) }
        }
    }
}
#endif
