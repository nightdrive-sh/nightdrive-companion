import os
import UserNotifications

/// Opens what a computer sent before iOS shows it (Nightdrive #2894's contract): the relay delivers only encrypted
/// bytes and a fallback line ("A notification from your computer"), and this puts the title and body in their place,
/// and what a tap opens (the task or session, the address that names the computer) in `notice` for the app.
/// Anything that fails leaves the fallback as it is. Its code is the app's Push/ folder, compiled here too.
final class NotificationService: UNNotificationServiceExtension {
    private static let log = Logger(subsystem: "sh.nightdrive.app", category: "push")
    private var content: UNMutableNotificationContent?
    private var deliver: ((UNNotificationContent) -> Void)?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler handler: @escaping (UNNotificationContent) -> Void) {
        deliver = handler
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            return handler(request.content)
        }
        self.content = content
        guard let keys = PushKeychain().load() else {
            Self.log.error("push: no keys in the shared keychain: the fallback shown")
            return handler(content)
        }
        guard let notice = PushNotice.open(request.content.userInfo, keys: keys) else {
            Self.log.error("push: didn't open: the fallback shown")
            return handler(content)
        }
        content.title = notice.message.title
        content.body = notice.message.body
        content.threadIdentifier = notice.address   // one computer's notifications together
        // a reminder's Done and Later (Nightdrive #4498): the category the app registered, RemindAction's buttons
        if let category = notice.message.category { content.categoryIdentifier = category }
        content.userInfo["notice"] = notice.info
        Self.log.info("push: opened, from \(notice.address, privacy: .public)")
        handler(content)
    }

    override func serviceExtensionTimeWillExpire() {
        if let deliver, let content { deliver(content) }
    }
}
