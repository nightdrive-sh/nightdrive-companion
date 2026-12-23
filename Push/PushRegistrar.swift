import Foundation

/// Keeps every computer of the app subscribed through the relay (Nightdrive #2894's contract): the planner's steps
/// carried out against the relay and the computers, the state kept on disk. Quiet: a failure leaves the state as it
/// was, to be tried at the next sync (the app syncs when it comes to the front, gets its token, or the computers or
/// the switch change).
@MainActor final class PushRegistrar {
    /// A relay that doesn't answer isn't asked again for this long
    static let relayBackoff: TimeInterval = 60

    private(set) var state: PushState

    private let relay: any PushRelay
    private let computer: any PushComputer
    private let store: PushStore
    private let keys: @Sendable () throws -> PushKeys
    private let name: String
    private let now: @Sendable () -> Date
    private var syncing = false
    private var relayRetry: Date?

    init(relay: any PushRelay, computer: any PushComputer, store: PushStore, name: String,
         keys: @escaping @Sendable () throws -> PushKeys, now: @escaping @Sendable () -> Date = Date.init) {
        self.relay = relay
        self.computer = computer
        self.store = store
        self.name = name
        self.keys = keys
        self.now = now
        state = store.load()
    }

    /// The computer a notification came from, by the relay address id in its payload
    func machine(forAddress id: String) -> URL? {
        state.records.first { $0.address.id == id }?.machine
    }

    /// This install's id, kept from now on: with notifications never turned on it would be a new one at each start
    func keptDevice() -> String {
        save()
        return state.device
    }

    /// Off: the next sync deletes every address and unsubscribes on every computer that answers.
    func setEnabled(_ on: Bool) {
        state.enabled = on
        save()
    }

    /// iOS gives the token on every launch; only a different one starts over (the addresses are bound to the old one).
    func setToken(_ token: String, env: APNsEnvironment) async {
        guard token != state.token || env != state.env else { return }
        for r in state.records { await drop(r, unsubscribe: false) }   // subscribing with the new address replaces it
        state.token = token
        state.env = env
        save()
    }

    /// One at a time: a call while a sync runs returns at once.
    func sync(computers: [URL]) async {
        guard !syncing else { return }
        if let retry = relayRetry, now() < retry { return }
        syncing = true
        defer { syncing = false }
        do {
            try await run(computers)
            relayRetry = nil
        } catch {
            relayRetry = now().addingTimeInterval(Self.relayBackoff)
        }
    }

    /// Throws only when the relay fails (then the rest waits for it)
    private func run(_ computers: [URL]) async throws {
        for address in state.pendingDeletes {
            if address.isAt(relay.base) { try await deleteAtRelay(address) } else { try? await relay.delete(address) }
            state.pendingDeletes.removeAll { $0 == address }
            save()
        }
        let gone = state.records.filter { !state.enabled || !computers.contains($0.machine) }
        for r in gone { await drop(r, unsubscribe: true) }
        guard state.enabled, state.token != nil, let keys = try? keys() else { return }
        // Every computer at once: one that is off takes its timeout without holding up the others
        let answers = await withTaskGroup(of: (URL, Result<String?, Error>).self) { group in
            for machine in computers {
                group.addTask { [computer] in
                    do { return (machine, .success(try await computer.vapid(machine))) } catch { return (machine, .failure(error)) }
                }
            }
            var out: [URL: Result<String?, Error>] = [:]
            for await (m, r) in group { out[m] = r }
            return out
        }
        for machine in computers {
            guard case .success(let key) = answers[machine] else { continue }   // off or refusing: the next sync
            let record = state.records.first { $0.machine == machine }
            try await perform(PushPlanner.step(machine: machine, record: record, key: key, relay: relay.base, now: now()),
                              keys: keys)
        }
    }

    private func perform(_ step: PushStep, keys: PushKeys) async throws {
        switch step {
        case .subscribe(let r):
            await subscribe(r, keys: keys)
        case .check(let r):
            if try await relay.exists(r.address) {
                update(r) { $0.checked = now() }
                await subscribe(r, keys: keys)
            } else {
                remove(r)
                try await register(r.machine, vapid: r.vapid, keys: keys)
            }
        case .register(let machine, let vapid, let old):
            try await register(machine, vapid: vapid, keys: keys)   // the new one first: the old works until then
            if let old { await drop(old, unsubscribe: false) }
        case .drop(let r):
            await drop(r, unsubscribe: false)
        case .nothing:
            break
        }
    }

    private func register(_ machine: URL, vapid: String, keys: PushKeys) async throws {
        guard let token = state.token else { return }
        let address: RelayAddress
        do {
            address = try await relay.register(token: token, env: state.env, vapid: vapid)
        } catch PushError.refused(let status, _) where status < 500 && status != 429 {
            return   // the relay won't take this key: the other computers still get theirs
        }
        let r = PushRecord(machine: machine, vapid: vapid, address: address, checked: now())
        state.records.append(r)
        save()
        await subscribe(r, keys: keys)
    }

    private func subscribe(_ r: PushRecord, keys: PushKeys) async {
        let sub = PushSubscription(endpoint: r.address.endpoint.absoluteString, p256dh: keys.p256dh,
                                   auth: keys.authString, device: state.device, name: name)
        try? await computer.subscribe(r.machine, sub)   // a computer that refuses is tried at the next sync
    }

    /// The address deleted at the relay (kept to try again if that fails), and the computer told, best effort: the
    /// deleted address is enough, as the computer drops a subscription the relay answers 404 for.
    private func drop(_ r: PushRecord, unsubscribe: Bool) async {
        remove(r)
        // An address at a relay the app used before is tried once and not kept: a relay that no longer answers
        // would hold up every sync
        let keep = r.address.isAt(relay.base)
        if keep {
            state.pendingDeletes.append(r.address)
            save()
        }
        if (try? await deleteAtRelay(r.address)) != nil, keep {
            state.pendingDeletes.removeAll { $0 == r.address }
            save()
        }
        if unsubscribe { try? await computer.unsubscribe(r.machine, device: state.device) }
    }

    /// Gone already (404) counts as deleted; HTTPRelay allows it
    private func deleteAtRelay(_ address: RelayAddress) async throws {
        do {
            try await relay.delete(address)
        } catch PushError.refused(let status, _) where status < 500 && status != 429 {
            return   // refused for good (a secret it no longer knows): nothing left to delete
        }
    }

    private func update(_ r: PushRecord, _ change: (inout PushRecord) -> Void) {
        guard let i = state.records.firstIndex(where: { $0.address == r.address }) else { return }
        change(&state.records[i])
        save()
    }

    private func remove(_ r: PushRecord) {
        state.records.removeAll { $0.address == r.address }
        save()
    }

    private func save() { store.save(state) }
}
