import Foundation
import UserNotifications

/// A reminder's buttons on its notification (Nightdrive #4498, protocol.md › Push › A reminder's buttons): the desktop
/// banner's Done and Later, answered on the computer in the background (through the Hub while the computer is off, #5734),
/// the app never opening. An Apple Watch shows
/// them too: the app has no watch app, so the watch takes the category's actions and the phone runs them.
enum RemindAction: String, CaseIterable, Sendable {
    case done = "remind.done"
    case later15 = "remind.later.15"
    case later60 = "remind.later.60"
    case tomorrow = "remind.later.tomorrow"

    /// The category the extension gives a reminder that has its id (PushMessage.category)
    static let category = "remind"

    /// As the desktop banner's (Nightdrive's quickshell/RemindOpen.qml): Done, and Later's three, which have no menu here
    var title: String {
        switch self {
        case .done: "Done"
        case .later15: "Later: 15 min"
        case .later60: "Later: 1 h"
        case .tomorrow: "Tomorrow 9:00"
        }
    }

    /// Later's choice as `remind later ID CHOICE` takes it; nil for Done
    var choice: String? {
        switch self {
        case .done: nil
        case .later15: "15"
        case .later60: "60"
        case .tomorrow: "tomorrow"
        }
    }

    /// The category with its buttons. None has .foreground: a press is answered in the background.
    static var notificationCategory: UNNotificationCategory {
        UNNotificationCategory(identifier: category,
                               actions: allCases.map { UNNotificationAction(identifier: $0.rawValue, title: $0.title, options: []) },
                               intentIdentifiers: [], options: [])
    }

    /// A reminder's id as the computer makes them (remind_open.ID): letters, digits, - and _, at most 64, so it is a
    /// path part as it is
    static func isID(_ s: String) -> Bool {
        (1...64).contains(s.count) && s.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
    }

    /// The press as the computer's request: POST /api/remind/ID/done, or /later with its choice. nil for an id that
    /// isn't one. `X-Companion` is the app's own, as for its subscription (HTTPComputer).
    func request(_ machine: URL, id: String) -> URLRequest? {
        guard Self.isID(id) else { return nil }
        var req = URLRequest(url: machine.appending(path: "api/remind/\(id)/\(choice == nil ? "done" : "later")"),
                             timeoutInterval: HTTPComputer.timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "X-Companion")
        if let choice { req.httpBody = try? JSONEncoder().encode(["choice": choice]) }
        return req
    }

    /// Later's new time as `remind later` counts it (Nightdrive's remind_open.later_at), for an answer through the Hub:
    /// 15 or 60 minutes on, or tomorrow at 9:00 by this device's clock. nil for Done.
    func later(from now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .done: nil
        case .later15: now.addingTimeInterval(15 * 60)
        case .later60: now.addingTimeInterval(60 * 60)
        case .tomorrow:
            calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
                .flatMap { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }
        }
    }

    /// What became of a press sent to the computer
    enum Reply: Equatable, Sendable {
        /// Taken, or answered already (404 "No open reminder": done on the desktop, or the watch's press after the
        /// phone's)
        case taken
        /// The computer's no, in its own words: it is on, so the Hub isn't asked
        case refused(String)
        /// Nothing, or only tailscale serve's word that Companion isn't running behind it
        case noAnswer
    }

    /// A proxy's answers while what is behind it is down (HubClient.gatewayDown)
    private static let gatewayDown: Set<Int> = [502, 503, 504]

    static func send(_ req: URLRequest, session: URLSession = .shared) async -> Reply {
        do {
            _ = try await PushHTTP.load(req, session: session)
            return .taken
        } catch PushError.refused(let status, let body) {
            struct Answer: Decodable { let error: String? }
            let why = (try? JSONDecoder().decode(Answer.self, from: Data(body.utf8)))?.error ?? ""
            if status == 404, why.hasPrefix("No open reminder") { return .taken }
            if why.isEmpty, gatewayDown.contains(status) { return .noAnswer }
            return .refused(why.isEmpty ? "The computer answered \(status)" : why)
        } catch {
            return .noAnswer
        }
    }

    /// The press answered: on the computer, or through the Hub when that doesn't answer (Nightdrive #5734). hub: writes
    /// it there → whether the Hub took it; nil when the reminder has no way through one. A press that did reach the
    /// computer though its answer got lost does no harm there twice: the computer leaves an answer to a reminder it
    /// has done or put off already. → nil when it is on its way, else what to tell the user.
    static func answer(_ req: URLRequest, session: URLSession = .shared,
                       hub: (@Sendable () async -> Bool)?) async -> String? {
        switch await send(req, session: session) {
        case .taken: return nil
        case .refused(let why): return why
        case .noAnswer:
            guard let hub else { return "The computer didn't answer" }
            return await hub() ? nil : "The computer didn't answer, and the Hub didn't take it either"
        }
    }
}
