import Foundation
import XCTest

@testable import Push

/// The notifications' state kept on this device only (#4780): moved once from the defaults, where a backup took it to
/// another phone, into the Keychain (a stand-in here), and a phone set up from a backup gets an id of its own
final class PushStoreTests: XCTestCase {
    final class Vault: PushStateVault, @unchecked Sendable {
        var data: Data?
        func load() -> Data? { data }
        func save(_ data: Data?) -> Bool {
            self.data = data
            return data != nil
        }
    }

    let laptop = URL(string: "https://laptop.tailnet.ts.net:8443/")!

    func old() -> PushState {
        let address = RelayAddress(endpoint: URL(string: "https://relay.example/a/abc")!, secret: "s3cret")
        return PushState(enabled: true, token: "ab", env: .production, device: "OLD-DEVICE",
                         records: [PushRecord(machine: laptop, vapid: "KEY", address: address, checked: Date(timeIntervalSince1970: 1_800_000_000))],
                         pendingDeletes: [address])
    }

    func defaults(with state: PushState?) throws -> UserDefaults {
        let d = try XCTUnwrap(UserDefaults(suiteName: "push-store-\(UUID().uuidString)"))
        if let state { d.set(try JSONEncoder().encode(state), forKey: PushStore.key) }
        return d
    }

    func testTheSamePhonesStateMovesWhole() throws {
        let d = try defaults(with: old()), vault = Vault()
        let s = PushStore(defaults: d, keychain: vault, hasKeys: { true }).load()
        XCTAssertEqual(s, old())
        XCTAssertNil(d.data(forKey: PushStore.key), "the secrets stayed in the defaults")
        XCTAssertNotNil(vault.data)
        XCTAssertEqual(PushStore(defaults: d, keychain: vault).load().device, "OLD-DEVICE")
    }

    func testAPhoneFromABackupStartsOverWithTheSwitchOn() throws {
        let d = try defaults(with: old()), vault = Vault()
        let s = PushStore(defaults: d, keychain: vault, hasKeys: { false }).load()
        XCTAssertTrue(s.enabled)
        XCTAssertNotEqual(s.device, "OLD-DEVICE", "it would take the other phone's subscriptions")
        XCTAssertEqual(s.records, [])
        XCTAssertEqual(s.pendingDeletes, [], "it would delete the other phone's addresses")
        XCTAssertNil(s.token)
        XCTAssertNil(d.data(forKey: PushStore.key))
    }

    func testTheKeychainsStateIsThisPhonesAndTheSwitchSurvivesABackup() throws {
        let d = try defaults(with: nil), vault = Vault()
        let store = PushStore(defaults: d, keychain: vault)
        var s = store.load()
        XCTAssertFalse(s.enabled)
        s.enabled = true
        s.records = old().records
        store.save(s)
        XCTAssertEqual(store.load(), s)
        XCTAssertNil(d.data(forKey: PushStore.key))
        // Another phone from this one's backup: the defaults came, the Keychain's item (this device only) didn't
        let other = PushStore(defaults: d, keychain: Vault()).load()
        XCTAssertTrue(other.enabled)
        XCTAssertNotEqual(other.device, s.device)
        XCTAssertEqual(other.records, [])
    }

    func testTheTeamIsTheGroupsPrefix() {
        XCTAssertEqual(KeychainTeam.prefix(ofGroup: "ABCDE12345.sh.nightdrive.app"), "ABCDE12345.")
        XCTAssertNil(KeychainTeam.prefix(ofGroup: "nodot"))
        XCTAssertNil(KeychainTeam.prefix(ofGroup: ".sh.nightdrive.app"))
    }
}

