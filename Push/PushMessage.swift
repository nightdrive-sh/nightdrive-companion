import Foundation

/// What a computer's notification says once decrypted (Nightdrive #2894's contract):
/// `{title, body, app, task?, open?, remind?, host?}`.
/// Only Nightdrive's own notifications are sent: a Tasks run's question, Allow/Deny or report, Claude, Remind.
struct PushMessage: Decodable, Equatable, Sendable {
    let title: String
    let body: String
    /// tasks | claude | remind; any other word is kept as it came (a newer computer's)
    let app: String?
    /// The task's number, opened in the page's Tasks
    let task: Int?
    /// A session's id, opened in the page's session view (it wins over `task`: a run's question is answered there)
    let open: String?
    /// A reminder's id (Nightdrive #4498): its notification has the desktop banner's Done and Later (RemindAction)
    let remind: String?
    /// The reminder's computer by its name on the Hub, there only when the Hub takes its answers (Nightdrive #5733):
    /// Done and Later go there when the computer doesn't answer
    let host: String?

    private enum CodingKeys: String, CodingKey { case title, body, app, task, open, remind, host }

    init(title: String, body: String, app: String? = nil, task: Int? = nil, open: String? = nil, remind: String? = nil,
         host: String? = nil) {
        self.title = title
        self.body = body
        self.app = app
        self.task = task
        self.open = open
        self.remind = remind
        self.host = host
    }

    /// Lenient where a sender might differ: a task's number as "4360" or "#4360", an empty `open` as none
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        body = (try? c.decodeIfPresent(String.self, forKey: .body)) ?? ""
        app = try? c.decodeIfPresent(String.self, forKey: .app)
        if let n = try? c.decodeIfPresent(Int.self, forKey: .task) {
            task = n
        } else if let s = try? c.decodeIfPresent(String.self, forKey: .task) {
            task = Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
        } else {
            task = nil
        }
        let session = (try? c.decodeIfPresent(String.self, forKey: .open)) ?? nil
        open = session?.isEmpty == false ? session : nil
        let id = (try? c.decodeIfPresent(String.self, forKey: .remind)) ?? nil
        remind = id.flatMap { RemindAction.isID($0) ? $0 : nil }
        // The same letters as an id (Nightdrive's phones.HOST): a part of the answer's path on the Hub
        let of = (try? c.decodeIfPresent(String.self, forKey: .host)) ?? nil
        host = of.flatMap { RemindAction.isID($0) ? $0 : nil }
    }

    /// The notification's category: a reminder with its id gets the buttons (RemindAction.category), the rest none
    var category: String? { app == "remind" && remind != nil ? RemindAction.category : nil }
}

/// A notification as APNs delivers it from the relay, opened: the relay address it came through (which tells the
/// computer, as the relay can't) and the message.
struct PushNotice: Equatable, Sendable {
    let address: String
    let message: PushMessage

    /// `userInfo` from APNs: `a` the address id, `m` the encrypted body in standard base64. nil when anything is
    /// missing or doesn't open, so the caller keeps the relay's fallback text.
    static func open(_ userInfo: [AnyHashable: Any], keys: PushKeys) -> PushNotice? {
        guard let address = userInfo["a"] as? String, let m = userInfo["m"] as? String,
              let body = Data(base64Encoded: m),
              let plain = try? PushCrypto.decrypt(body, with: keys),
              let message = try? JSONDecoder().decode(PushMessage.self, from: plain) else { return nil }
        return PushNotice(address: address, message: message)
    }

    /// What the extension leaves in the shown notification's userInfo for the tap (`notice`): plist values only
    var info: [String: Any] {
        var out: [String: Any] = ["address": address]
        if let task = message.task { out["task"] = task }
        if let open = message.open { out["open"] = open }
        if let app = message.app { out["app"] = app }
        if let remind = message.remind {
            out["remind"] = remind
            out["body"] = message.body      // what an answer through the Hub says of it (RemindAnswer.message)
        }
        if let host = message.host { out["host"] = host }
        return out
    }

    /// Whether a notification on the screen (its userInfo) is this one's reminder told earlier: by the computer and by
    /// the Hub, or before a Later. The new one takes its place (NotificationService).
    func replaces(_ shown: [AnyHashable: Any]) -> Bool {
        guard message.category != nil, let old = PushTarget(userInfo: shown, keys: { nil }) else { return false }
        return old.remind == message.remind && old.address == address
    }
}

/// Where a tapped notification leads: the computer (by its relay address) and the task or session on its page
struct PushTarget: Equatable, Sendable {
    let address: String
    let task: Int?
    let session: String?
    /// A reminder's id: what its Done and Later answer (RemindAction)
    let remind: String?
    /// The reminder's computer on the Hub, when its answers may go there, and its text
    let host: String?
    let body: String?

    init(address: String, task: Int?, session: String?, remind: String? = nil, host: String? = nil, body: String? = nil) {
        self.address = address
        self.task = task
        self.session = session
        self.remind = remind
        self.host = host
        self.body = body
    }

    /// From a tapped notification's userInfo: the encrypted payload, opened here again. What the extension left of it
    /// (`notice`) is only for when there are no keys to open it with: a push may come with a `notice` of its own and
    /// without the word that starts the extension, and that one would say what a tap or Done does (Nightdrive #5772).
    init?(userInfo: [AnyHashable: Any], keys: () -> PushKeys?) {
        if let k = keys() {
            guard let notice = PushNotice.open(userInfo, keys: k) else { return nil }
            self.init(address: notice.address, task: notice.message.task, session: notice.message.open,
                      remind: notice.message.remind, host: notice.message.host, body: notice.message.body)
            return
        }
        if let n = userInfo["notice"] as? [String: Any], let address = n["address"] as? String {
            self.init(address: address, task: n["task"] as? Int, session: n["open"] as? String,
                      remind: (n["remind"] as? String).flatMap { RemindAction.isID($0) ? $0 : nil },
                      host: (n["host"] as? String).flatMap { RemindAction.isID($0) ? $0 : nil }, body: n["body"] as? String)
            return
        }
        return nil
    }

    /// The page's event for it (Nightdrive's web/tasks.js and sessions.js listen), as a script for the web view; nil
    /// when the notification names neither (the page is shown as it is)
    var script: String? {
        if let session, let id = try? JSONSerialization.data(withJSONObject: [session]) {
            let arg = String(decoding: id, as: UTF8.self).dropFirst().dropLast()   // the id as a JS string literal
            return "dispatchEvent(new CustomEvent('nightdrive:open-session', { detail: { id: \(arg) }, cancelable: true }))"
        }
        if let task {
            return "dispatchEvent(new CustomEvent('nightdrive:open-task', { detail: { number: \(task) }, cancelable: true }))"
        }
        return nil
    }
}
