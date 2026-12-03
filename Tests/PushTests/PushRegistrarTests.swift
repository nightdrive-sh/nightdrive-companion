import Foundation
import XCTest

@testable import Push

/// A relay in memory. `down` fails every call as unreachable.
final class FakeRelay: PushRelay, @unchecked Sendable {
    let base = URL(string: "https://notify.example/")!
    var addresses: [RelayAddress: String] = [:]   // → vapid
    var down = false
    var made = 0
    var deleted: [RelayAddress] = []

    func register(token: String, env: APNsEnvironment, vapid: String) async throws -> RelayAddress {
        if down { throw PushError.unreachable }
        made += 1
        let a = RelayAddress(endpoint: base.appending(path: "v1/p/addr\(made)"), secret: "s\(made)")
        addresses[a] = vapid
        return a
    }

    func exists(_ address: RelayAddress) async throws -> Bool {
        if down { throw PushError.unreachable }
        return addresses[address] != nil
    }

    func delete(_ address: RelayAddress) async throws {
        if down { throw PushError.unreachable }
        addresses[address] = nil
        deleted.append(address)
    }
}

/// Computers in memory: a key each (nil: no push), unreachable unless listed
final class FakeComputers: PushComputer, @unchecked Sendable {
    var keys: [URL: String?] = [:]
    var subscriptions: [URL: PushSubscription] = [:]
    var unsubscribed: [URL] = []

    func vapid(_ machine: URL) async throws -> String? {
        guard let key = keys[machine] else { throw PushError.unreachable }
        return key
    }

    func subscribe(_ machine: URL, _ subscription: PushSubscription) async throws {
        guard keys[machine] != nil else { throw PushError.unreachable }
        subscriptions[machine] = subscription
    }

    func unsubscribe(_ machine: URL, device: String) async throws {
        guard keys[machine] != nil else { throw PushError.unreachable }
        subscriptions[machine] = nil
        unsubscribed.append(machine)
    }
}

final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }

@MainActor
final class PushRegistrarTests: XCTestCase {
    let laptop = URL(string: "https://laptop.tailnet.ts.net:8443/")!
    let desktop = URL(string: "https://desktop.tailnet.ts.net:8443/")!
    var relay: FakeRelay!
    var computers: FakeComputers!
    var defaults: UserDefaults!
    let clock = Clock()
    let keys = PushKeys.generate()

    override func setUp() async throws {
        relay = FakeRelay()
        computers = FakeComputers()
        defaults = UserDefaults(suiteName: "push-tests-\(UUID().uuidString)")!
    }

    func registrar() -> PushRegistrar {
        let keys = keys, clock = clock
        return PushRegistrar(relay: relay, computer: computers, store: PushStore(defaults: defaults), name: "iPhone",
                             keys: { keys }, now: { clock.now })
    }

    func on() async -> PushRegistrar {
        let r = registrar()
        r.setEnabled(true)
        await r.setToken("ab", env: .sandbox)
        return r
    }

    func testEachComputerWithPushIsSubscribed() async {
        computers.keys = [laptop: "KEY1", desktop: String?.none]   // the desktop's Nightdrive has no push yet
        let r = await on()
        await r.sync(computers: [laptop, desktop])
        XCTAssertEqual(r.state.records.count, 1)
        let sub = computers.subscriptions[laptop]
        XCTAssertEqual(sub?.endpoint, r.state.records[0].address.endpoint.absoluteString)
        XCTAssertEqual(sub?.p256dh, keys.p256dh)
        XCTAssertEqual(sub?.auth, keys.authString)
        XCTAssertEqual(sub?.device, r.state.device)
        XCTAssertEqual(sub?.name, "iPhone")
        XCTAssertNil(computers.subscriptions[desktop])
        XCTAssertEqual(relay.addresses[r.state.records[0].address], "KEY1")
        XCTAssertEqual(r.machine(forAddress: r.state.records[0].address.id), laptop)
        // Again: the same address, subscribed again (it heals one the computer dropped)
        computers.subscriptions = [:]
        await r.sync(computers: [laptop, desktop])
        XCTAssertEqual(relay.made, 1)
        XCTAssertNotNil(computers.subscriptions[laptop])
    }

    func testNothingWithoutTheSwitchOrAToken() async {
        computers.keys = [laptop: "KEY1"]
        let r = registrar()
        await r.sync(computers: [laptop])
        r.setEnabled(true)
        await r.sync(computers: [laptop])   // no token yet
        XCTAssertEqual(relay.made, 0)
        XCTAssertTrue(computers.subscriptions.isEmpty)
    }

    func testAComputerOffWaitsAndTheOthersDont() async {
        computers.keys = [desktop: "KEY2"]
        let r = await on()
        await r.sync(computers: [laptop, desktop])
        XCTAssertEqual(r.state.records.map(\.machine), [desktop])
        computers.keys[laptop] = "KEY1"   // on again
        await r.sync(computers: [laptop, desktop])
        XCTAssertEqual(Set(r.state.records.map(\.machine)), [laptop, desktop])
    }

    func testANewKeyGetsANewAddressAndTheOldIsDeleted() async {
        computers.keys = [laptop: "KEY1"]
        let r = await on()
        await r.sync(computers: [laptop])
        let old = r.state.records[0].address
        computers.keys[laptop] = "KEY9"
        await r.sync(computers: [laptop])
        XCTAssertEqual(r.state.records.count, 1)
        XCTAssertEqual(r.state.records[0].vapid, "KEY9")
        XCTAssertNotEqual(r.state.records[0].address, old)
        XCTAssertEqual(relay.deleted, [old])
        XCTAssertEqual(computers.subscriptions[laptop]?.endpoint, r.state.records[0].address.endpoint.absoluteString)
    }

    func testRemovedComputerIsDroppedAndUnsubscribed() async {
        computers.keys = [laptop: "KEY1", desktop: "KEY2"]
        let r = await on()
        await r.sync(computers: [laptop, desktop])
        await r.sync(computers: [laptop])
        XCTAssertEqual(r.state.records.map(\.machine), [laptop])
        XCTAssertEqual(computers.unsubscribed, [desktop])
        XCTAssertEqual(relay.addresses.count, 1)
    }

    func testOffDropsEverythingAndARelayDownIsTriedAgain() async {
        computers.keys = [laptop: "KEY1"]
        let r = await on()
        await r.sync(computers: [laptop])
        relay.down = true
        r.setEnabled(false)
        await r.sync(computers: [laptop])
        XCTAssertTrue(r.state.records.isEmpty)
        XCTAssertEqual(computers.unsubscribed, [laptop])
        XCTAssertEqual(r.state.pendingDeletes.count, 1)
        relay.down = false
        await r.sync(computers: [laptop])
        XCTAssertTrue(r.state.pendingDeletes.isEmpty)
        XCTAssertTrue(relay.addresses.isEmpty)
    }

    func testARelayDownIsLeftAloneForAWhile() async {
        computers.keys = [laptop: "KEY1"]
        let r = await on()
        relay.down = true
        await r.sync(computers: [laptop])
        relay.down = false
        await r.sync(computers: [laptop])   // within the backoff: not asked
        XCTAssertEqual(relay.made, 0)
        clock.now += PushRegistrar.relayBackoff + 1
        await r.sync(computers: [laptop])
        XCTAssertEqual(relay.made, 1)
    }

    func testADayLaterTheRelayIsAskedAndALostAddressReplaced() async {
        computers.keys = [laptop: "KEY1"]
        let r = await on()
        await r.sync(computers: [laptop])
        relay.addresses = [:]   // the relay lost it (a dead token, a new install)
        clock.now += PushPlanner.recheck + 1
        await r.sync(computers: [laptop])
        XCTAssertEqual(relay.made, 2)
        XCTAssertEqual(relay.addresses.count, 1)
        XCTAssertEqual(r.state.records.first?.checked, clock.now)
    }

    func testANewTokenStartsOver() async {
        computers.keys = [laptop: "KEY1"]
        let r = await on()
        await r.sync(computers: [laptop])
        let old = r.state.records[0].address
        await r.setToken("cd", env: .sandbox)
        XCTAssertTrue(r.state.records.isEmpty)
        XCTAssertEqual(relay.deleted, [old])
        await r.sync(computers: [laptop])
        XCTAssertEqual(r.state.records.count, 1)
    }

    func testTheStateIsKept() async {
        computers.keys = [laptop: "KEY1"]
        let r = await on()
        await r.sync(computers: [laptop])
        let again = registrar()
        XCTAssertEqual(again.state, r.state)
    }

    func testPlannerSteps() {
        let a = RelayAddress(endpoint: relay.base.appending(path: "v1/p/x"), secret: "s")
        let r = PushRecord(machine: laptop, vapid: "K", address: a, checked: clock.now)
        let step = { (rec: PushRecord?, key: String?, base: URL) in
            PushPlanner.step(machine: self.laptop, record: rec, key: key, relay: base, now: self.clock.now)
        }
        XCTAssertEqual(step(nil, nil, relay.base), .nothing)
        XCTAssertEqual(step(r, nil, relay.base), .drop(r))
        XCTAssertEqual(step(nil, "K", relay.base), .register(machine: laptop, vapid: "K", replacing: nil))
        XCTAssertEqual(step(r, "K", relay.base), .subscribe(r))
        XCTAssertEqual(step(r, "L", relay.base), .register(machine: laptop, vapid: "L", replacing: r))
        XCTAssertEqual(step(r, "K", URL(string: "https://other.example/")!), .register(machine: laptop, vapid: "K", replacing: r))
    }
}
