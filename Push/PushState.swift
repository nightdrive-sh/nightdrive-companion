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

extension PushState {
    /// The state kept in the defaults before #4780, which a backup carries to another phone: there it would have had
    /// this phone's device id and relay addresses, replacing this phone's subscriptions on the computers and deleting
    /// its addresses, the two phones taking turns. The keys stay on their device (the Keychain, this device only), so
    /// with them here the state is this phone's; without them it is another's, and only the switch is kept.
    static func moved(_ old: PushState, keysHere: Bool) -> PushState {
        keysHere ? old : PushState(enabled: old.enabled)
    }
}

/// Where the state is kept: in the Keychain, this device only, as the relay addresses' secrets are in it and the device
/// id is this install's (#4780). The switch is in the defaults too, so that a phone set up from a backup has
/// notifications on as they were, with subscriptions of its own. The tests keep it all in a defaults suite (`keychain`
/// nil). The extension doesn't need it: the relay address in a notification names the computer only for the tap, which
/// the app answers.
/// Where PushStore keeps the state: PushStateKeychain, or a stand-in in the tests
protocol PushStateVault: Sendable {
    func load() -> Data?
    /// Whether it was kept
    func save(_ data: Data?) -> Bool
}

struct PushStore: @unchecked Sendable {   // UserDefaults is thread-safe
    static let key = "push"
    static let enabledKey = "push.enabled"
    let defaults: UserDefaults
    let keychain: (any PushStateVault)?
    /// Whether this device has its notification keys (PushKeychain): the state from the defaults is then its own
    let hasKeys: @Sendable () -> Bool

    init(defaults: UserDefaults = .standard, keychain: (any PushStateVault)? = nil,
         hasKeys: @escaping @Sendable () -> Bool = { false }) {
        self.defaults = defaults
        self.keychain = keychain
        self.hasKeys = hasKeys
    }

    func load() -> PushState {
        guard let keychain else { return Self.decode(defaults.data(forKey: Self.key)) ?? PushState() }
        if let s = Self.decode(keychain.load()) { return s }
        if let old = Self.decode(defaults.data(forKey: Self.key)) {
            let s = PushState.moved(old, keysHere: hasKeys())
            if keychain.save(try? JSONEncoder().encode(s)) { defaults.removeObject(forKey: Self.key) }
            defaults.set(s.enabled, forKey: Self.enabledKey)
            return s
        }
        return PushState(enabled: defaults.bool(forKey: Self.enabledKey))
    }

    func save(_ s: PushState) {
        let data = try? JSONEncoder().encode(s)
        guard let keychain else { return defaults.set(data, forKey: Self.key) }
        _ = keychain.save(data)
        defaults.set(s.enabled, forKey: Self.enabledKey)
    }

    private static func decode(_ data: Data?) -> PushState? {
        data.flatMap { try? JSONDecoder().decode(PushState.self, from: $0) }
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
