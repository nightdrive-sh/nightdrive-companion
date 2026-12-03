import Foundation

/// One computer's subscription: the relay address made for it, bound to its VAPID key.
struct PushRecord: Codable, Equatable, Sendable {
    var machine: URL
    var vapid: String
    var address: RelayAddress
    /// When the relay last said the address exists. A computer drops a subscription quietly when the relay answers
    /// 404 or 410, so after a day the app asks the relay, and makes a new address if it is gone.
    var checked: Date
}

struct PushState: Codable, Equatable, Sendable {
    var enabled = false
    var token: String?
    var env: APNsEnvironment = .production
    /// This install's id on the computers (PushSubscription.device): made once, kept
    var device = UUID().uuidString
    var records: [PushRecord] = []
    /// Relay addresses still to delete. Deleting the address is what stops the notifications for good (the computer
    /// then gets 404 and drops the subscription), so a delete that failed is tried again until it succeeds.
    var pendingDeletes: [RelayAddress] = []
}

/// The state in the app's defaults. The extension doesn't need it: the relay address in a notification names the
/// computer only for the tap, which the app answers.
struct PushStore: @unchecked Sendable {   // UserDefaults is thread-safe
    static let key = "push"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> PushState {
        guard let data = defaults.data(forKey: Self.key),
              let s = try? JSONDecoder().decode(PushState.self, from: data) else { return PushState() }
        return s
    }

    func save(_ s: PushState) {
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: Self.key) }
    }
}

/// What to do for one computer that answered. Pure, so the rules are tested apart from the network.
enum PushStep: Equatable {
    /// The address is good: post the subscription again (it heals one the computer dropped; the same device replaces)
    case subscribe(PushRecord)
    /// A day since the relay was asked: is the address still there? Then subscribe, else a new one
    case check(PushRecord)
    /// A new address for the computer's key, then subscribe; the old address (another key, another relay) deleted
    case register(machine: URL, vapid: String, replacing: PushRecord?)
    /// The computer sends no notifications (any more): its address deleted
    case drop(PushRecord)
    case nothing
}

enum PushPlanner {
    static let recheck: TimeInterval = 86400

    /// `key`: the computer's VAPID key as it gave it just now, nil when it has none (a Nightdrive without push)
    static func step(machine: URL, record: PushRecord?, key: String?, relay: URL, now: Date) -> PushStep {
        guard let key else { return record.map(PushStep.drop) ?? .nothing }
        guard let record else { return .register(machine: machine, vapid: key, replacing: nil) }
        // A new key on the computer (the old address can't verify it), or an address at a relay the app used before
        if record.vapid != key || !record.address.isAt(relay) {
            return .register(machine: machine, vapid: key, replacing: record)
        }
        return now.timeIntervalSince(record.checked) > recheck ? .check(record) : .subscribe(record)
    }
}
