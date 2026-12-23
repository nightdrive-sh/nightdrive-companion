import Observation
import os
import UIKit
import UserNotifications

/// A tapped notification waiting for its page: the computer to show and the page's event (PushTarget.script). Its own
/// id, so the same task tapped twice opens twice.
struct PushOpening: Equatable {
    let id = UUID()
    let machine: URL
    let script: String?
}

/// The app's notifications from its computers (Nightdrive #2894, #4360): the permission and the switch, the APNs
/// token, keeping every computer subscribed through the relay (PushRegistrar), taps, and a reminder's buttons (#4498).
@MainActor @Observable final class PushCenter: NSObject {
    static let shared = PushCenter()
    nonisolated private static let log = Logger(subsystem: "sh.nightdrive.app", category: "push")

    /// Companion's relay: Ferry's relay code installed for sh.nightdrive.app (Nightdrive #4359)
    static let relay: URL = {
        #if DEBUG
        // -push.relay URL: the local relay tools/push-sim.sh starts, handing pushes to the simulator with simctl
        if let s = UserDefaults.standard.string(forKey: "push.relay"), let url = URL(string: s) { return url }
        #endif
        return URL(string: "https://notify.nightdrive.sh/")!
    }()

    /// Which APNs host the token belongs to, from how the build was signed: a development profile says
    /// `aps-environment development`; TestFlight and the App Store carry no profile in the app and use production.
    /// Not Debug vs Release: a Release build installed from Xcode is signed for development too. (Ferry's PushCenter.)
    static let environment: APNsEnvironment = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return .production }
        let text = String(decoding: data, as: UTF8.self)   // a signed plist: the XML is readable in the middle
        guard let key = text.range(of: "<key>aps-environment</key>"),
              let value = text[key.upperBound...].range(of: "<string>development</string>"),
              text[key.upperBound..<value.lowerBound].allSatisfy(\.isWhitespace) else { return .production }
        return .sandbox
    }()

    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private(set) var enabled: Bool
    /// Set by a tap; the app shows the computer and its page takes the script, then clears it
    var opening: PushOpening?
    /// The app's computers (Places), read at each sync
    var computers: () -> [URL] = { [] }

    let registrar: PushRegistrar

    override init() {
        let name = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        // The state in the Keychain, this device's own (#4780); the defaults' from before moved there once
        let store = PushStore(keychain: PushStateKeychain(), hasKeys: { PushKeychain().load() != nil })
        registrar = PushRegistrar(relay: HTTPRelay(base: Self.relay), computer: HTTPComputer(), store: store,
                                  name: name, keys: { try PushKeychain().loadOrCreate() })
        enabled = registrar.state.enabled
        super.init()
    }

    /// From the app's init: the delegate has to be in place before launching ends, or the tap that launched the app is
    /// never delivered. Registering again on every launch is Apple's advice (the token can change).
    func start() {
        UNUserNotificationCenter.current().delegate = self
        // A reminder's Done and Later: the extension gives its notification this category (RemindAction)
        UNUserNotificationCenter.current().setNotificationCategories([RemindAction.notificationCategory])
        #if DEBUG
        // -push.on YES: tools/push-sim.sh's UI test turns notifications on as the switch would (iOS still asks)
        if UserDefaults.standard.bool(forKey: "push.on"), !enabled { Task { await setEnabled(true) }; return }
        #endif
        Task { await refreshAuthorization() }
    }

    /// On launch and whenever the app comes back to the front: the permission may have changed in iOS Settings, and the
    /// switch and the registration follow it. Then the computers are synced (cheap: a GET and a POST each).
    func refreshAuthorization() async {
        let before = authorization
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        // Allowed in iOS Settings after a no: that was the way to turn them on, so the switch needn't be flipped too
        if before == .denied, authorization == .authorized, !enabled { return await setEnabled(true) }
        if enabled, authorization == .authorized { register() }
        await sync()
    }

    /// The Notifications switch (PlacesView). Off deletes the relay addresses and unsubscribes on every computer.
    func setEnabled(_ on: Bool) async {
        if on, authorization != .authorized {
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard granted else { return }
        }
        enabled = on
        registrar.setEnabled(on)
        if on { register() }
        await sync()
    }

    func didRegister(deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task {
            await registrar.setToken(hex, env: Self.environment)
            await sync()
        }
    }

    func sync() async { await registrar.sync(computers: computers()) }

    private func register() {
        #if DEBUG
        // -push.fakeToken YES: the local relay hands pushes over with simctl, which needs no real token
        if UserDefaults.standard.bool(forKey: "push.fakeToken") {
            return didRegister(deviceToken: Data(repeating: 0xab, count: 32))
        }
        #endif
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// A tapped notification: its computer shown, and the task or session opened on its page
    fileprivate func tapped(_ info: [AnyHashable: Any]) {
        guard let target = PushTarget(userInfo: info, keys: { PushKeychain().load() }),
              let machine = registrar.machine(forAddress: target.address) else {
            return Self.log.error("push: a tap that leads nowhere: not opened, or not one of the computers")
        }
        Self.log.notice("push: a tap: \(target.task.map { "task \($0)" } ?? "no task", privacy: .public)")
        opening = PushOpening(machine: machine, script: target.script)
    }

    /// A reminder's Done or Later pressed (on the watch too): answered on its computer, or through the Hub while that is
    /// off (#5734), the app staying in the background. iOS takes the notification away; a press that reached neither
    /// says so in one of its own.
    fileprivate func pressed(_ action: RemindAction, _ info: [AnyHashable: Any]) async {
        let now = Date()        // the press's own time: the computer may take its 8 s not to answer
        guard let target = PushTarget(userInfo: info, keys: { PushKeychain().load() }), let id = target.remind else {
            return Self.log.error("push: \(action.rawValue, privacy: .public) on a notification without a reminder")
        }
        guard let machine = registrar.machine(forAddress: target.address), let req = action.request(machine, id: id) else {
            return await failed("This device no longer has that computer", thread: target.address)
        }
        guard let why = await RemindAction.answer(req, hub: throughHub(action, id: id, target, now: now)) else {
            return Self.log.info("push: \(action.rawValue, privacy: .public) \(id, privacy: .public): taken")
        }
        Self.log.error("push: \(action.rawValue, privacy: .public) \(id, privacy: .public): \(why, privacy: .public)")
        await failed(why, thread: target.address)
    }

    /// The press's way to the Hub, for RemindAction.answer; nil when the reminder came without its computer's name there
    /// (no reminders on the Hub) or this device has no Hub
    private func throughHub(_ action: RemindAction, id: String, _ target: PushTarget, now: Date) -> (@Sendable () async -> Bool)? {
        guard let host = target.host, let hub = Places.savedHub else { return nil }
        let answer = RemindAnswer(id: id, later: action.later(from: now), message: target.body ?? "", made: now)
        return {
            let session = HubClient.makeSession()
            defer { session.finishTasksAndInvalidate() }
            do {
                try await answer.send(to: HubClient(base: hub, session: session, timeout: RemindAnswer.timeout), host: host)
                Self.log.info("push: \(answer.action, privacy: .public) \(id, privacy: .public): left on the Hub")
                return true
            } catch {
                Self.log.error("push: \(id, privacy: .public) to the Hub: \(String(describing: error), privacy: .public)")
                return false
            }
        }
    }

    /// "Reminder not changed", with why: the reminder is still open on the computer, and its desktop banner still up
    private func failed(_ why: String, thread: String) async {
        let content = UNMutableNotificationContent()
        content.title = "Reminder not changed"
        content.body = why
        content.threadIdentifier = thread
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString,
                                                                               content: content, trigger: nil))
    }
}

extension PushCenter: UNUserNotificationCenterDelegate {
    // The completion-handler forms, called back on the main actor: the async forms hand UIKit its completion off the
    // main thread, and UIKit's snapshot update after a tap asserts on that (Ferry's crash on every tap).

    /// Shown while the app is open too: the page may be on another computer, or on Home, when a question comes
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        nonisolated(unsafe) let info = response.notification.request.content.userInfo   // plist values, read on the main actor
        nonisolated(unsafe) let done = done
        let action = RemindAction(rawValue: response.actionIdentifier)
        Task { @MainActor in
            // done() only once the computer answered: until then iOS keeps the app running in the background
            if let action { await pressed(action, info) } else { tapped(info) }
            done()
        }
    }
}

/// Hands APNs' answers to PushCenter; SwiftUI has no other way to receive them.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated { PushCenter.shared.didRegister(deviceToken: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        // Quiet: without a token there is nothing to register, and the next launch asks again
    }

    /// The podcasts' downloads came while the app was closed (PodcastDownloads): taken in, then iOS is told
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == PodcastDownloads.session else { return completionHandler() }
        PodcastDownloads.shared.finished = completionHandler
    }
}
