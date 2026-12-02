import Foundation
import XCTest

@testable import HubSync

/// Companion's sessions' snapshot (Nightdrive #4073): a computer's `companion/<host>/sessions.json` comes into the
/// app's copy with the sync, a newer one over it, and nothing else of the collection; the app sends nothing back.
final class SnapshotSyncTests: XCTestCase {
    func sync(_ folder: HubFolder, _ hub: TestHub) async throws -> HubReport {
        var client = hub.client
        let info = try await client.info()
        client.server = info.server
        let newest = try await client.collections()
        return try await HubSync(hub: client, rule: SnapshotRule(), folder: folder)
            .run(server: info.server!, newest: newest[SnapshotRule.collection])
    }

    func testTheComputersSnapshotReachesTheCopy() async throws {
        let hub = try TestHub()
        defer { hub.stop() }
        let folder = tempFolder("iPhone")
        let first = #"{"format":1,"host":"desk","at":1,"sessions":[]}"#
        let v = try await hub.put("desk/sessions.json", first, base: 0, collection: "companion")
        _ = try await hub.put("desk/other.txt", "not a snapshot", base: 0, collection: "companion")
        _ = try await sync(folder, hub)
        XCTAssertEqual(folder.text("desk/sessions.json", "companion"), first)
        XCTAssertNil(folder.text("desk/other.txt", "companion"))

        let second = #"{"format":1,"host":"desk","at":2,"sessions":[{"id":"0xa1","state":"waiting"}]}"#
        _ = try await hub.put("desk/sessions.json", second, base: v, collection: "companion")
        let report = try await sync(folder, hub)
        XCTAssertEqual(folder.text("desk/sessions.json", "companion"), second)
        XCTAssertEqual(report.sent, 0)
    }

    func testHostNames() {
        XCTAssertEqual(SnapshotRule.path(host: "desk"), "desk/sessions.json")
        XCTAssertEqual(SnapshotRule.path(host: "jari-mbp.local"), "jari-mbp.local/sessions.json")
        for bad in ["", "..", "../tasks", "a/b", ".hidden", String(repeating: "x", count: 65)] {
            XCTAssertNil(SnapshotRule.path(host: bad), bad)
        }
    }
}
