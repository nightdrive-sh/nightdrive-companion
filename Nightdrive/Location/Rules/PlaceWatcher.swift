import Foundation
import Observation

/// Keeps the computers told of this device's comings and goings (Nightdrive #5791): PlaceWatchState's rules carried out
/// against the computers and the Hub, the state kept on disk after each step, as iOS may end the app at any point.
/// LocationCenter brings it iOS's word on the circles.
@MainActor @Observable final class PlaceWatcher {
    /// Whose Hub a crossing is left on, and how: the Hub's id, the computer's name there and the key it is signed with
    struct HubMailbox: Equatable, Sendable { let id, host, key: String }
    /// Leaves this device's crossings there, by place → whether that Hub took them
    typealias HubSend = @Sendable (_ to: HubMailbox, _ device: String, [String: PlaceCrossing]) async -> Bool

    private(set) var state = PlaceWatchState()
    /// A computer said a place is gone and gave its list again: the regions are to follow (LocationCenter)
    @ObservationIgnored var circlesChanged: () -> Void = {}

    private let computer: any PlaceComputer
    private let name: String
    private let hub: HubSend
    private let load: () -> Data?
    private let store: (Data) -> Void
    private let now: () -> Date
    /// Between the tries while nobody takes a crossing. Leaving home the Wi-Fi goes just then, and Tailscale needs a
    /// moment on the mobile network; all of it within the half minute iOS gives in the background.
    private let pauses: [Duration]

    private var sending: Task<Void, Never>?
    private var sendAgain = false
    private var telling: Task<Void, Never>?
    private var tellAgain = false
    private var stale: Set<URL> = []
    /// The app's computers as last said; nil before that (started in the background), when the state's are all there are
    private var kept: Set<URL>?

    init(computer: any PlaceComputer, name: String, load: @escaping () -> Data?, store: @escaping (Data) -> Void,
         hub: @escaping HubSend, now: @escaping () -> Date = Date.init, pauses: [Duration] = [.seconds(4), .seconds(8)]) {
        self.computer = computer
        self.name = name
        self.load = load
        self.store = store
        self.hub = hub
        self.now = now
        self.pauses = pauses
        reload()
    }

    /// The state from the disk while there is none here: started by iOS before the first unlock, the app can't read it
    /// yet
    func reload() {
        guard !state.enabled, state.told.isEmpty, let data = load(),
              let s = try? JSONDecoder().decode(PlaceWatchState.self, from: data) else { return }
        state = s
    }

    private func change(_ what: (inout PlaceWatchState) -> Void) {
        let before = state
        what(&state)
        if state != before, let data = try? JSONEncoder().encode(state) { store(data) }
    }

    /// device: this install's id
    func enable(device: String) {
        change {
            $0.enabled = true
            $0.device = device
        }
    }

    func disable() {
        change {
            $0.enabled = false
            $0.stop()
        }
    }

    /// iOS doesn't let the device watch: nothing is, though the switch stays for the day it does
    func pause() { change { $0.stop() } }

    /// Each computer's places as it has them now; one that doesn't answer keeps its last ones
    func fetch(_ machines: [URL]) async {
        await withTaskGroup(of: (URL, PlacesAnswer?).self) { group in
            for m in machines { group.addTask { [computer] in (m, await computer.places(m)) } }
            for await (m, answer) in group {
                // Turned off, or the computer taken out of the app, while it answered: nothing more is kept
                if let answer, state.enabled, kept?.contains(m) ?? true { change { $0.answered(m, answer) } }
            }
        }
    }

    func keep(_ machines: [URL]) {
        kept = Set(machines)
        change { $0.keep(machines) }
    }

    /// iOS's word on a circle (PlaceWatchState.saw)
    func saw(_ circle: String, inside: Bool) -> PlaceWatchState.Look {
        reload()
        var look = PlaceWatchState.Look.same
        let at = Int(now().timeIntervalSince1970)
        change { look = $0.saw(circle, inside: inside, at: at) }
        return look
    }

    /// A place's circle set around where the device is
    func centre(_ machine: URL, place: String, lat: Double, lon: Double) async throws {
        let circle = try await computer.centre(machine, place: place, lat: lat, lon: lon)
        change { $0.centred(machine, place, circle) }
    }

    // MARK: Crossings

    /// Sends the crossings that wait: to the computer, or to the Hub when that doesn't answer. What neither takes stays
    /// for the next time (a crossing, the app opened, the background's refresh).
    func flush() async {
        if let sending {
            sendAgain = true
            return await sending.value
        }
        reload()
        guard !state.waiting.isEmpty else { return }
        let task = Task {
            var pauses = pauses[...]
            while true {
                sendAgain = false
                await sendAll()
                if state.waiting.isEmpty { break }
                if sendAgain { continue }
                guard let pause = pauses.popFirst() else { break }
                try? await Task.sleep(for: pause)
            }
            sending = nil
        }
        sending = task
        await task.value
        if !stale.isEmpty {
            let machines = Array(stale)
            stale = []
            await fetch(machines)
            circlesChanged()
        }
    }

    /// Each computer by itself: one that is off takes its timeout without holding up the others
    private func sendAll() async {
        await withTaskGroup(of: Void.self) { group in
            for m in Set(state.waiting.map(\.machine)) { group.addTask { await self.send(to: m) } }
        }
    }

    private func send(to machine: URL) async {
        while let w = state.waiting.filter({ $0.machine == machine }).min(by: { $0.crossing.made < $1.crossing.made }) {
            switch await computer.event(machine, device: state.device, place: w.place, w.crossing) {
            case .taken, .refused: done([w])
            case .gone:
                done([w])
                stale.insert(machine)
            case .noAnswer: return await leaveOnHub(machine)
            }
        }
    }

    private func leaveOnHub(_ machine: URL) async {
        // Unsigned, the computer would throw it away: it waits here for the computer instead
        guard let answer = state.answer(of: machine), let id = answer.hub, !answer.host.isEmpty, let key = answer.key else { return }
        let all = state.waiting.filter { $0.machine == machine }
        guard !all.isEmpty else { return }
        let crossings = Dictionary(all.map { ($0.place, $0.crossing) }, uniquingKeysWith: { $1 })
        if await hub(HubMailbox(id: id, host: answer.host, key: key), state.device, crossings) { done(all) }
    }

    /// Taken away, unless a newer crossing of the same place has come in its stead meanwhile
    private func done(_ taken: [PlaceWatchState.Waiting]) {
        change { $0.waiting.removeAll { taken.contains($0) } }
    }

    // MARK: What is watched

    /// Tells each computer what this device watches there and whether it is there; one where it no longer watches
    /// anything is told so until it has heard.
    func tell() async {
        if let telling {
            tellAgain = true
            return await telling.value
        }
        let task = Task {
            repeat {
                tellAgain = false
                await tellAll()
            } while tellAgain
            telling = nil
        }
        telling = task
        await task.value
    }

    private func tellAll() async {
        let machines = Set(state.computers.map(\.machine)).union(state.told)
        await withTaskGroup(of: Void.self) { group in
            for m in machines { group.addTask { await self.tell(m) } }
        }
    }

    private func tell(_ machine: URL) async {
        guard let list = state.list(for: machine), !list.isEmpty || state.told.contains(machine) else { return }
        // Before it is sent: the computer may take it and its answer be lost
        if !list.isEmpty, !state.told.contains(machine) { change { $0.told.append(machine) } }
        if await computer.watch(machine, device: state.device, name: name, list), list.isEmpty {
            change { $0.told.removeAll { $0 == machine } }
        }
    }
}
