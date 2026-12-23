import os
import UserNotifications

/// Opens what a computer sent before iOS shows it (Nightdrive #2894's contract): the relay delivers only encrypted
/// bytes and a fallback line ("A notification from your computer"), and this puts the title and body in their place,
/// and what a tap opens (the task or session, the address that names the computer) in `notice` for the app.
/// Anything that fails leaves the fallback as it is. Its code is the app's Push/ folder, compiled here too.
// @unchecked: iOS calls it on queues of its own; `deliver` is taken under the lock, `content` is set before that
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private static let log = Logger(subsystem: "sh.nightdrive.app", category: "push")
    private var content: UNMutableNotificationContent?
    private let lock = NSLock()
    private var deliver: ((UNNotificationContent) -> Void)?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler handler: @escaping (UNNotificationContent) -> Void) {
        deliver = handler
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            return handler(request.content)
        }
        // Only what this opens may say what a tap does: a `notice` that came with the push as it is, unencrypted, goes
        content.userInfo["notice"] = nil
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
        guard notice.message.category != nil else { return handler(content) }
        replaceEarlier(notice) { self.finish() }
    }

    /// The same reminder's earlier notification taken away (Nightdrive #5734): told by both the computer and the Hub, or
    /// again after a Later, it is one on the screen, not two. The relay's push has no collapse id, and an extension
    /// can't give its notification an identifier, so the old one is removed instead.
    private func replaceEarlier(_ notice: PushNotice, then done: @escaping @Sendable () -> Void) {
        UNUserNotificationCenter.current().getDeliveredNotifications { shown in
            let old = shown.filter { notice.replaces($0.request.content.userInfo) }.map(\.request.identifier)
            guard !old.isEmpty else { return done() }
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: old)
            // The removal has no answer of its own, and iOS may stop the extension once it has delivered: another
            // question, answered after it, says that it went
            center.getDeliveredNotifications { _ in done() }
        }
    }

    /// Delivered once, by whichever comes first: the look at the shown ones, or the time running out
    private func finish() {
        lock.lock()
        let deliver = self.deliver
        self.deliver = nil
        lock.unlock()
        if let deliver, let content { deliver(content) }
    }

    override func serviceExtensionTimeWillExpire() {
        finish()
    }
}
